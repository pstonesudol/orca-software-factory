#!/bin/bash
# tests/mergeability-suite.sh [REPO_DIR]
# Stub tests for the local mergeability gate in bin/pr.sh: clean, conflict, behind and unknown against a real
# local bare origin and real worktrees. Fake HOME, stub gh and orca; never touches real GitHub or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-mergeability-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log" "$T/shots"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export GIT_AUTHOR_NAME="Software Factory" GIT_AUTHOR_EMAIL="factory@example.com"
export GIT_COMMITTER_NAME="Software Factory" GIT_COMMITTER_EMAIL="factory@example.com"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
export STUB_LOG="$T/log/calls"

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
esac
if [ "$1" = pr ] && [ "$2" = list ]; then
  case "${STUB_PR_LIST_MODE:-none}" in
    one) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":false}]';;
    two) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":false},{"number":8,"url":"https://github.com/acme/test-app/pull/8","baseBranch":"main","isFork":false}]';;
    fork) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":true}]';;
    missingfork) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main"}]';;
    nullfork) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":null}]';;
    wrongbase) echo '[{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"develop","isFork":false}]';;
    missingurl) echo '[{"number":7,"baseBranch":"main","isFork":false}]';;
    badnumber) echo '[{"number":7.5,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":false}]';;
    nonarray) echo '{"number":7,"url":"https://github.com/acme/test-app/pull/7","baseBranch":"main","isFork":false}';;
    lookupfail) echo "gh: HTTP 503 could not list pull requests" >&2; exit 1;;
    *) echo '[]';;
  esac
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = create ]; then
  prev=""
  for a in "$@"; do
    [ "$prev" = --body-file ] && [ -n "${STUB_PR_BODY:-}" ] && cp "$a" "$STUB_PR_BODY"
    prev=$a
  done
  if [ "${STUB_PR_CREATE_FAIL:-0}" = 1 ]; then
    echo "gh: HTTP 500 could not create pull request" >&2
    exit 1
  fi
  echo "https://github.com/acme/test-app/pull/1"
  [ "${STUB_PR_CREATE_NOISE:-0}" = 1 ] && echo "hint: gh detected an AI agent" >&2
fi
if [ "$1" = pr ] && [ "$2" = edit ]; then
  prev=""
  for a in "$@"; do
    [ "$prev" = --body-file ] && [ -n "${STUB_PR_EDIT_BODY:-}" ] && cp "$a" "$STUB_PR_EDIT_BODY"
    prev=$a
  done
  if [ "${STUB_PR_EDIT_FAIL:-0}" = 1 ]; then
    echo "gh: HTTP 500 could not edit pull request" >&2
    exit 1
  fi
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = ready ]; then
  if [ "${STUB_PR_READY_FAIL:-0}" = 1 ]; then
    echo "gh: HTTP 500 could not mark pull request ready" >&2
    exit 1
  fi
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case "$*" in
    *"--json isDraft"*)
      [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
      printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
    *"--json headRefOid"*) printf '{"headSha":"%s"}\n' "${STUB_PR_HEAD:-1111111111111111111111111111111111111111}"; exit 0;;
  esac
fi
exit 0
EOF
cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
METHOD=""; INPUTFILE=""; prev=""
for a in "$@"; do
  case "$prev" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prev=$a
done
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/acme%2Ftest-app/merge_requests POST")
      if [ "${STUB_GL_CREATE_FAIL:-0}" = 1 ]; then
        echo "glab: HTTP 500 could not create merge request" >&2
        exit 1
      fi
      echo '{"iid":9,"web_url":"https://gitlab.example.com/acme/test-app/-/merge_requests/9"}'
      exit 0;;
    "projects/acme%2Ftest-app/merge_requests/9 PUT")
      [ -n "${STUB_GL_BODY:-}" ] && [ -f "$INPUTFILE" ] && cp "$INPUTFILE" "$STUB_GL_BODY"
      echo '{"iid":9}'
      exit 0;;
  esac
fi
case "$*" in
  "api projects/acme%2Ftest-app/merge_requests?per_page=2&source_branch=factory/ENG-19&state=opened --hostname gitlab.example.com")
    echo '[{"iid":9,"web_url":"https://gitlab.example.com/acme/test-app/-/merge_requests/9","target_branch":"main","source_project_id":42,"target_project_id":42}]'
    exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1" in
  linear)
    case "$*" in
      *"--relations --json"*)
        echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
    esac; exit 0;;
  tab)
    case "$2" in
      create) echo '{"ok":true,"result":{"browserPageId":"page-1"}}';;
      close) echo '{"ok":true,"result":{"closed":true}}';;
    esac; exit 0;;
  viewport|eval|reload|wait) echo '{"ok":true}'; exit 0;;
  full-screenshot)
    p=$(mktemp "${STUB_SHOTS}/shot.XXXXXX") || exit 1
    printf 'PNG\n' > "$p"
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$p"; exit 0;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_PR_BODY="$T/log/pr-body" STUB_SHOTS="$T/shots"

git init -q -b main "$T/co"
printf 'line one\nline two\n' > "$T/co/a.txt"
git -C "$T/co" add a.txt && git -C "$T/co" commit -q -m init
I0=$(git -C "$T/co" rev-parse HEAD)
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q -u origin main

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"

printf 'Summary\n\nAuthored by AI\n' > "$T/body"
state_field() { jq -r --arg f "$2" '.[$f] // ""' "$SFT/state/claims/test-app/$1/state.json"; }
origin_has() { git --git-dir="$T/origin.git" rev-parse --verify -q "refs/heads/$1" >/dev/null; }
make_wt() { # KEY BASE_REF
  local k=$1 base=$2 w
  git -C "$T/co" branch "factory/$k" "$base"
  w="$HOME/orca/workspaces/test-app/$(echo "$k" | tr A-Z a-z)-test"
  mkdir -p "$(dirname "$w")"
  git -C "$T/co" worktree add -q "$w" "factory/$k"
  printf '%s\n' "$w"
}

echo "--- clean: one commit ahead of origin/main opens the PR"
W1=$(make_wt ENG-1 main)
printf 'clean\n' > "$W1/clean.txt"
git -C "$W1" add clean.txt && git -C "$W1" commit -q -m "feat: clean change"
"$B/claimctl.sh" claim ENG-1 || exit 1
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: clean (ENG-1)" "$T/body" > "$T/log/pr-clean.out" 2>&1 || rc=$?
ok "clean: pr.sh exits 0" "[ $rc = 0 ]"
ok "clean: gh pr create is called" "grep -q '^gh pr create ' '$STUB_LOG'"
ok "clean: branch is pushed to the origin" "origin_has factory/ENG-1"
ok "clean: claim advances to ci-wait" "[ \"\$(state_field ENG-1 stage)\" = ci-wait ]"

echo "--- noise: hint text on gh pr create stderr still records the stdout URL"
W5=$(make_wt ENG-5 main)
printf 'noise\n' > "$W5/noise.txt"
git -C "$W5" add noise.txt && git -C "$W5" commit -q -m "feat: noisy pr create"
"$B/claimctl.sh" claim ENG-5 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_NOISE=1 "$B/pr.sh" ENG-5 "feat: noisy (ENG-5)" "$T/body" > "$T/log/pr-noise.out" 2> "$T/log/pr-noise.err" || rc=$?
ok "noise: pr.sh exits 0" "[ $rc = 0 ]"
ok "noise: the last stdout line is the PR URL" "[ \"\$(tail -n 1 '$T/log/pr-noise.out')\" = 'https://github.com/acme/test-app/pull/1' ]"
ok "noise: stdout has no hint text" "! grep -q 'hint:' '$T/log/pr-noise.out'"
ok "noise: the hint text is forwarded on stderr" "grep -q 'hint: gh detected an AI agent' '$T/log/pr-noise.err'"
ok "noise: the log records the stdout URL, not the hint" "grep -q 'PR opened https://github.com/acme/test-app/pull/1' '$SFT/logs/factory.jsonl' && ! grep -q 'PR opened hint:' '$SFT/logs/factory.jsonl'"
ok "noise: claim advances to ci-wait" "[ \"\$(state_field ENG-5 stage)\" = ci-wait ]"

echo "--- create-fail: a failed gh pr create exits nonzero and does not advance to ci-wait"
W6=$(make_wt ENG-6 main)
printf 'create fail\n' > "$W6/fail.txt"
git -C "$W6" add fail.txt && git -C "$W6" commit -q -m "feat: failed pr create"
"$B/claimctl.sh" claim ENG-6 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 "$B/pr.sh" ENG-6 "feat: create fail (ENG-6)" "$T/body" > "$T/log/pr-fail.out" 2> "$T/log/pr-fail.err" || rc=$?
ok "create-fail: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-fail: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/1' '$T/log/pr-fail.out'"
ok "create-fail: stderr reports the error" "grep -q 'could not open PR for ENG-6' '$T/log/pr-fail.err' && grep -q 'HTTP 500 could not create pull request' '$T/log/pr-fail.err'"
ok "create-fail: no PR opened log line" "! grep -q '\"issue\":\"ENG-6\".*PR opened' '$SFT/logs/factory.jsonl'"
ok "create-fail: claim does not advance to ci-wait" "[ \"\$(state_field ENG-6 stage)\" != ci-wait ]"
ok "create-fail: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-6' ]"
ok "create-fail: open PR lookup uses the branch head" "grep -q '^gh pr list .*--head factory/ENG-6' '$STUB_LOG'"

echo "--- create-exists: a failed create recovers the single open PR for the branch and applies the new title and body"
W7=$(make_wt ENG-7 main)
printf 'create exists\n' > "$W7/exists.txt"
git -C "$W7" add exists.txt && git -C "$W7" commit -q -m "feat: existing pr create"
"$B/claimctl.sh" claim ENG-7 || exit 1
: > "$STUB_LOG"; rm -f "$T/log/edit-body"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_PR_EDIT_BODY="$T/log/edit-body" "$B/pr.sh" ENG-7 "feat: create exists (ENG-7)" "$T/body" > "$T/log/pr-exists.out" 2> "$T/log/pr-exists.err" || rc=$?
ok "create-exists: pr.sh exits 0" "[ $rc = 0 ]"
ok "create-exists: stdout last line is the existing PR URL" "[ \"\$(tail -n 1 '$T/log/pr-exists.out')\" = 'https://github.com/acme/test-app/pull/7' ]"
ok "create-exists: looks up the open PR for the branch with the normalised fields and limit 2" "grep -q '^gh pr list .*--head factory/ENG-7.*--state open' '$STUB_LOG' && grep -q '^gh pr list .*--limit 2' '$STUB_LOG' && grep -q '^gh pr list .*--json number,url,baseRefName,isCrossRepository' '$STUB_LOG'"
ok "create-exists: applies the new title and body to the recovered PR with gh pr edit" "grep -q '^gh pr edit 7 -R acme/test-app --title feat: create exists (ENG-7) --body-file ' '$STUB_LOG'"
ok "create-exists: the body file sent to gh pr edit carries the body" "grep -q '^Summary' '$T/log/edit-body' && grep -q '^Authored by AI' '$T/log/edit-body'"
ok "create-exists: claim advances to ci-wait" "[ \"\$(state_field ENG-7 stage)\" = ci-wait ]"
ok "create-exists: log records the existing PR URL" "grep -q 'PR opened https://github.com/acme/test-app/pull/7' '$SFT/logs/factory.jsonl'"
ok "create-exists: log records that the title and body were applied" "grep -q 'recovered PR https://github.com/acme/test-app/pull/7: applied the new title and body' '$SFT/logs/factory.jsonl'"
ok "create-exists: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-7' ]"

echo "--- create-exists-shots: a recovered PR gets the screenshot block when prScreenshots is on"
jq '.prScreenshots="always"' "$P" > "$T/pol" && mv "$T/pol" "$P"
W9=$(make_wt ENG-9 main)
mkdir -p "$W9/docs/assets"
printf '<svg>hero light</svg>\n' > "$W9/docs/assets/hero.light.svg"
git -C "$W9" add docs/assets/hero.light.svg && git -C "$W9" commit -q -m "feat: existing pr create with screenshots"
printf '{"targets":[{"name":"hero","target":"docs/assets/hero.light.svg","variant":"light"}]}\n' > "$SFT/tmp/ENG-9-shots.json"
"$B/claimctl.sh" claim ENG-9 || exit 1
: > "$STUB_LOG"; rm -f "$T/log/edit-body-shots"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_PR_EDIT_BODY="$T/log/edit-body-shots" "$B/pr.sh" ENG-9 "feat: create exists shots (ENG-9)" "$T/body" > "$T/log/pr-exists-shots.out" 2> "$T/log/pr-exists-shots.err" || rc=$?
ok "create-exists-shots: pr.sh exits 0" "[ $rc = 0 ]"
ok "create-exists-shots: applies the title to the recovered PR" "grep -q '^gh pr edit 7 -R acme/test-app --title feat: create exists shots (ENG-9) --body-file ' '$STUB_LOG'"
ok "create-exists-shots: the edited body carries the Screenshots block above Authored by AI" "grep -q '^## Screenshots\$' '$T/log/edit-body-shots' && grep -q '^!\\[hero-light\\]' '$T/log/edit-body-shots' && awk 'BEGIN{s=0;a=0} /^## Screenshots\$/{s=NR} /^Authored by AI\$/{a=NR} END{exit !(s>0 && a>0 && s<a)}' '$T/log/edit-body-shots'"
ok "create-exists-shots: the original body file is unchanged" "! grep -q 'Screenshots' '$T/body'"
jq '.prScreenshots="off"' "$P" > "$T/pol" && mv "$T/pol" "$P"

echo "--- create-many: a failed create does not advance when several open PRs match the branch"
W8=$(make_wt ENG-8 main)
printf 'create many\n' > "$W8/many.txt"
git -C "$W8" add many.txt && git -C "$W8" commit -q -m "feat: multiple pr create"
"$B/claimctl.sh" claim ENG-8 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=two "$B/pr.sh" ENG-8 "feat: create many (ENG-8)" "$T/body" > "$T/log/pr-many.out" 2> "$T/log/pr-many.err" || rc=$?
ok "create-many: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-many: stderr reports the create error" "grep -q 'could not open PR for ENG-8' '$T/log/pr-many.err'"
ok "create-many: stderr names the several-matches refusal" "grep -q 'several open pull requests match' '$T/log/pr-many.err'"
ok "create-many: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-many.out'"
ok "create-many: claim does not advance to ci-wait" "[ \"\$(state_field ENG-8 stage)\" != ci-wait ]"
ok "create-many: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-8' ]"

echo "--- create-exists-fork: a fork match is refused and does not advance"
W10=$(make_wt ENG-10 main)
printf 'fork\n' > "$W10/fork.txt"
git -C "$W10" add fork.txt && git -C "$W10" commit -q -m "feat: fork match"
"$B/claimctl.sh" claim ENG-10 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=fork "$B/pr.sh" ENG-10 "feat: fork (ENG-10)" "$T/body" > "$T/log/pr-fork.out" 2> "$T/log/pr-fork.err" || rc=$?
ok "create-exists-fork: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-exists-fork: stderr names the fork refusal next to the create error" "grep -q 'could not open PR for ENG-10:.*HTTP 500 could not create pull request.*not reused: a fork pull request' '$T/log/pr-fork.err'"
ok "create-exists-fork: no gh pr edit call is made" "! grep -q '^gh pr edit ' '$STUB_LOG'"
ok "create-exists-fork: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-fork.out'"
ok "create-exists-fork: claim does not advance to ci-wait" "[ \"\$(state_field ENG-10 stage)\" != ci-wait ]"
ok "create-exists-fork: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-10' ]"

echo "--- create-exists-missing-fork: a match with no isFork field is refused and does not advance"
W14=$(make_wt ENG-14 main)
printf 'missing fork\n' > "$W14/missingfork.txt"
git -C "$W14" add missingfork.txt && git -C "$W14" commit -q -m "feat: missing fork field"
"$B/claimctl.sh" claim ENG-14 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=missingfork "$B/pr.sh" ENG-14 "feat: missing fork (ENG-14)" "$T/body" > "$T/log/pr-missingfork.out" 2> "$T/log/pr-missingfork.err" || rc=$?
ok "create-exists-missing-fork: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-exists-missing-fork: stderr names the unusable-entry refusal next to the create error" "grep -q 'could not open PR for ENG-14:.*HTTP 500 could not create pull request.*not reused: unusable entry' '$T/log/pr-missingfork.err'"
ok "create-exists-missing-fork: no gh pr edit call is made" "! grep -q '^gh pr edit ' '$STUB_LOG'"
ok "create-exists-missing-fork: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-missingfork.out'"
ok "create-exists-missing-fork: claim does not advance to ci-wait" "[ \"\$(state_field ENG-14 stage)\" != ci-wait ]"
ok "create-exists-missing-fork: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-14' ]"

echo "--- create-exists-null-fork: a match with null isFork is refused and does not advance"
W15=$(make_wt ENG-15 main)
printf 'null fork\n' > "$W15/nullfork.txt"
git -C "$W15" add nullfork.txt && git -C "$W15" commit -q -m "feat: null fork field"
"$B/claimctl.sh" claim ENG-15 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=nullfork "$B/pr.sh" ENG-15 "feat: null fork (ENG-15)" "$T/body" > "$T/log/pr-nullfork.out" 2> "$T/log/pr-nullfork.err" || rc=$?
ok "create-exists-null-fork: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-exists-null-fork: stderr names the unusable-entry refusal next to the create error" "grep -q 'could not open PR for ENG-15:.*HTTP 500 could not create pull request.*not reused: unusable entry' '$T/log/pr-nullfork.err'"
ok "create-exists-null-fork: no gh pr edit call is made" "! grep -q '^gh pr edit ' '$STUB_LOG'"
ok "create-exists-null-fork: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-nullfork.out'"
ok "create-exists-null-fork: claim does not advance to ci-wait" "[ \"\$(state_field ENG-15 stage)\" != ci-wait ]"
ok "create-exists-null-fork: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-15' ]"

echo "--- create-exists-wrong-base: a match on another base branch is refused and does not advance"
W11=$(make_wt ENG-11 main)
printf 'wrong base\n' > "$W11/wrongbase.txt"
git -C "$W11" add wrongbase.txt && git -C "$W11" commit -q -m "feat: wrong base match"
"$B/claimctl.sh" claim ENG-11 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=wrongbase "$B/pr.sh" ENG-11 "feat: wrong base (ENG-11)" "$T/body" > "$T/log/pr-wrongbase.out" 2> "$T/log/pr-wrongbase.err" || rc=$?
ok "create-exists-wrong-base: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-exists-wrong-base: stderr names the wrong-base refusal next to the create error" "grep -q 'could not open PR for ENG-11:.*HTTP 500 could not create pull request.*not reused: wrong base branch (develop)' '$T/log/pr-wrongbase.err'"
ok "create-exists-wrong-base: no gh pr edit call is made" "! grep -q '^gh pr edit ' '$STUB_LOG'"
ok "create-exists-wrong-base: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-wrongbase.out'"
ok "create-exists-wrong-base: claim does not advance to ci-wait" "[ \"\$(state_field ENG-11 stage)\" != ci-wait ]"
ok "create-exists-wrong-base: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-11' ]"

echo "--- create-exists-unusable: unusable lookup entries are refused and do not advance"
for spec in "ENG-16 missingurl" "ENG-17 badnumber" "ENG-18 nonarray"; do
  set -- $spec; key=$1; mode=$2
  W=$(make_wt "$key" main)
  printf '%s\n' "$mode" > "$W/$mode.txt"
  git -C "$W" add "$mode.txt" && git -C "$W" commit -q -m "feat: unusable entry $mode"
  "$B/claimctl.sh" claim "$key" || exit 1
  : > "$STUB_LOG"
  rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE="$mode" "$B/pr.sh" "$key" "feat: unusable $mode ($key)" "$T/body" > "$T/log/pr-$mode.out" 2> "$T/log/pr-$mode.err" || rc=$?
  ok "create-exists-unusable-$mode: pr.sh exits 1" "[ $rc = 1 ]"
  ok "create-exists-unusable-$mode: stderr names the unusable-entry refusal next to the create error" "grep -q 'could not open PR for $key:.*HTTP 500 could not create pull request.*not reused: unusable entry' '$T/log/pr-$mode.err'"
  ok "create-exists-unusable-$mode: no gh pr edit call is made" "! grep -q '^gh pr edit ' '$STUB_LOG'"
  ok "create-exists-unusable-$mode: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-$mode.out'"
  ok "create-exists-unusable-$mode: claim does not advance to ci-wait" "[ \"\$(state_field $key stage)\" != ci-wait ]"
  ok "create-exists-unusable-$mode: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-$key' ]"
done

echo "--- create-exists-lookup-fail: a failed lookup reports both the create and lookup errors"
W12=$(make_wt ENG-12 main)
printf 'lookup fail\n' > "$W12/lookupfail.txt"
git -C "$W12" add lookupfail.txt && git -C "$W12" commit -q -m "feat: lookup failure"
"$B/claimctl.sh" claim ENG-12 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=lookupfail "$B/pr.sh" ENG-12 "feat: lookup fail (ENG-12)" "$T/body" > "$T/log/pr-lookupfail.out" 2> "$T/log/pr-lookupfail.err" || rc=$?
ok "create-exists-lookup-fail: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-exists-lookup-fail: stderr carries both the create error and the lookup error in one line" "grep -q 'could not open PR for ENG-12: gh: HTTP 500 could not create pull request; the open pull request lookup also failed: gh: HTTP 503 could not list pull requests' '$T/log/pr-lookupfail.err' && [ \$(wc -l < '$T/log/pr-lookupfail.err' | tr -d ' ') = 1 ]"
ok "create-exists-lookup-fail: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-lookupfail.out'"
ok "create-exists-lookup-fail: claim does not advance to ci-wait" "[ \"\$(state_field ENG-12 stage)\" != ci-wait ]"
ok "create-exists-lookup-fail: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-12' ]"

echo "--- create-exists-edit-fail: a failed title and body update is reported but still advances the recovered PR"
W13=$(make_wt ENG-13 main)
printf 'edit fail\n' > "$W13/editfail.txt"
git -C "$W13" add editfail.txt && git -C "$W13" commit -q -m "feat: edit failure after recovery"
"$B/claimctl.sh" claim ENG-13 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_PR_EDIT_FAIL=1 "$B/pr.sh" ENG-13 "feat: edit fail (ENG-13)" "$T/body" > "$T/log/pr-editfail.out" 2> "$T/log/pr-editfail.err" || rc=$?
ok "create-exists-edit-fail: pr.sh still exits 0" "[ $rc = 0 ]"
ok "create-exists-edit-fail: prints the existing PR URL" "[ \"\$(tail -n 1 '$T/log/pr-editfail.out')\" = 'https://github.com/acme/test-app/pull/7' ]"
ok "create-exists-edit-fail: stderr and the log report that the title and body could not be applied" "grep -q 'recovered PR https://github.com/acme/test-app/pull/7: could not apply the new title and body: gh: HTTP 500 could not edit pull request' '$T/log/pr-editfail.err' && grep -q 'recovered PR https://github.com/acme/test-app/pull/7: could not apply the new title and body' '$SFT/logs/factory.jsonl'"
ok "create-exists-edit-fail: claim still advances to ci-wait" "[ \"\$(state_field ENG-13 stage)\" = ci-wait ]"
ok "create-exists-edit-fail: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-13' ]"

echo "--- conflict: same line changed on main and the branch refuses and pushes nothing"
W2=$(make_wt ENG-2 main)
printf 'line one branch\nline two\n' > "$W2/a.txt"
git -C "$W2" add a.txt && git -C "$W2" commit -q -m "feat: conflicting change"
printf 'line one main\nline two\n' > "$T/co/a.txt"
git -C "$T/co" add a.txt && git -C "$T/co" commit -q -m "chore: advancing main"
git -C "$T/co" push -q origin main
"$B/claimctl.sh" claim ENG-2 || exit 1
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 "$B/pr.sh" ENG-2 "feat: conflict (ENG-2)" "$T/body" > "$T/log/pr-conflict.out" 2>&1 || rc=$?
ok "conflict: pr.sh exits 2" "[ $rc = 2 ]"
ok "conflict: message names the conflict step" "grep -q '^refusing to open the PR for ENG-2: factory/ENG-2 conflicts with origin/main (state: conflict). Nothing was pushed.' '$T/log/pr-conflict.out' && grep -q 'Nothing was pushed' '$T/log/pr-conflict.out' && grep -q 'Run the conflict step first (bin/run.sh ENG-2 fix <model>, the pr-maintenance stage, which merges or rebases origin/main and resolves the conflict)' '$T/log/pr-conflict.out' && grep -q 'then run bin/pr.sh again' '$T/log/pr-conflict.out'"
ok "conflict: gh pr create is not called" "! grep -q '^gh pr create ' '$STUB_LOG'"
ok "conflict: origin has no factory/ENG-2 ref" "! origin_has factory/ENG-2"
ok "conflict: claim stage is not ci-wait" "[ \"\$(state_field ENG-2 stage)\" != ci-wait ]"
ok "conflict: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-2' ]"

echo "--- behind: origin/main moved ahead with a clean merge opens the PR anyway and pushes nothing else"
W3=$(make_wt ENG-3 "$I0")
printf 'behind\n' > "$W3/behind.txt"
git -C "$W3" add behind.txt && git -C "$W3" commit -q -m "feat: non-overlapping change"
"$B/claimctl.sh" claim ENG-3 || exit 1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 "$B/pr.sh" ENG-3 "feat: behind (ENG-3)" "$T/body" > "$T/log/pr-behind.out" 2>&1 || rc=$?
ok "behind: pr.sh exits 0" "[ $rc = 0 ]"
ok "behind: message says it merges cleanly and opens the PR anyway" "grep -q '^factory/ENG-3 is behind origin/main (state: behind) but merges cleanly; opening the PR anyway. The branch is updated from the base once, at merge time.$' '$T/log/pr-behind.out' && ! grep -q 'refusing' '$T/log/pr-behind.out'"
ok "behind: gh pr create is called" "grep -q '^gh pr create ' '$STUB_LOG'"
ok "behind: branch is pushed to the origin" "origin_has factory/ENG-3"
ok "behind: claim advances to ci-wait" "[ \"\$(state_field ENG-3 stage)\" = ci-wait ]"
ok "behind: logs one mergeability line naming behind" "[ \$(grep -c '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl') = 1 ] && grep -q 'behind the base but merges cleanly; proceeding to open the PR' '$SFT/logs/factory.jsonl'"
ok "behind: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-3' ]"

echo "--- unknown: an unreadable base prints the unknown line and still opens the PR"
W4=$(make_wt ENG-4 main)
printf 'unknown\n' > "$W4/unknown.txt"
git -C "$W4" add unknown.txt && git -C "$W4" commit -q -m "feat: unknown base change"
jq '.repositories["Test App"].baseBranch="missing-base"' "$P" > "$T/pol" && mv "$T/pol" "$P"
"$B/claimctl.sh" claim ENG-4 || exit 1
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 "$B/pr.sh" ENG-4 "feat: unknown (ENG-4)" "$T/body" > "$T/log/pr-unknown.out" 2>&1 || rc=$?
ok "unknown: pr.sh exits 0" "[ $rc = 0 ]"
ok "unknown: prints the unknown line" "grep -q 'mergeability of factory/ENG-4 against origin/missing-base could not be read (state: unknown); opening the PR anyway' '$T/log/pr-unknown.out'"
ok "unknown: gh pr create is called" "grep -q '^gh pr create ' '$STUB_LOG'"
ok "unknown: claim advances to ci-wait" "[ \"\$(state_field ENG-4 stage)\" = ci-wait ]"

echo "--- draft-open: draftDuringQa opens a draft pull request, sets stage qa and draftOpen true"
jq '.repositories["Test App"].baseBranch="main"' "$P" > "$T/pol" && mv "$T/pol" "$P"
jq '.repositories["Test App"].draftDuringQa=false' "$P" > "$T/pol" && mv "$T/pol" "$P"
W20=$(make_wt ENG-20 main)
printf 'draft off\n' > "$W20/draftoff.txt"
git -C "$W20" add draftoff.txt && git -C "$W20" commit -q -m "feat: draft off"
"$B/claimctl.sh" claim ENG-20 || exit 1
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-20 "feat: draft off (ENG-20)" "$T/body" --draft > "$T/log/pr-draft-off.out" 2> "$T/log/pr-draft-off.err" || rc=$?
ok "draft-off: pr.sh --draft refuses with exit 2" "[ $rc = 2 ]"
ok "draft-off: message says draftDuringQa is off or the forge is not GitHub" "grep -q 'draftDuringQa is off or the forge is not GitHub' '$T/log/pr-draft-off.err'"
ok "draft-off: nothing is pushed or opened" "! origin_has factory/ENG-20 && ! grep -q '^gh pr create ' '$STUB_LOG' && [ \"\$(state_field ENG-20 stage)\" = claimed ]"
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-20 "feat: ready off (ENG-20)" "$T/body" --ready > "$T/log/pr-ready-off.out" 2> "$T/log/pr-ready-off.err" || rc=$?
ok "ready-off: pr.sh --ready refuses with exit 2 when draftDuringQa is off" "[ $rc = 2 ] && grep -q 'draftDuringQa is off or the forge is not GitHub' '$T/log/pr-ready-off.err'"
ok "ready-off: no forge call is made and the claim stays claimed" "! grep -q '^gh ' '$STUB_LOG' && [ \"\$(state_field ENG-20 stage)\" = claimed ]"

jq '.repositories["Test App"].draftDuringQa=true' "$P" > "$T/pol" && mv "$T/pol" "$P"
W21=$(make_wt ENG-21 main)
printf 'draft open\n' > "$W21/draft.txt"
git -C "$W21" add draft.txt && git -C "$W21" commit -q -m "feat: draft open"
H21=$(git -C "$W21" rev-parse HEAD)
"$B/claimctl.sh" claim ENG-21 || exit 1
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-21 "feat: draft open (ENG-21)" "$T/body" --draft > "$T/log/pr-draft.out" 2> "$T/log/pr-draft.err" || rc=$?
ok "draft-open: pr.sh --draft exits 0 and pushes the branch" "[ $rc = 0 ] && origin_has factory/ENG-21"
ok "draft-open: gh pr create carries --draft" "grep -q '^gh pr create .* --draft$' '$STUB_LOG'"
ok "draft-open: claim stage is qa, draftOpen is true and prNumber is recorded" "[ \"\$(state_field ENG-21 stage)\" = qa ] && [ \"\$(state_field ENG-21 draftOpen)\" = true ] && [ \"\$(state_field ENG-21 prNumber)\" = 1 ]"
ok "draft-open: log records the draft PR URL" "grep -q 'draft PR opened https://github.com/acme/test-app/pull/1' '$SFT/logs/factory.jsonl'"

echo "--- ready: --ready refuses a local head mismatch and marks ready on a matching head"
git -C "$W21" branch factory/ENG-21-ready-check
H21_NEW=$(git -C "$W21" rev-parse HEAD)
# Make a newer local commit for the mismatch case first.
printf 'newer\n' > "$W21/newer.txt"
git -C "$W21" add newer.txt && git -C "$W21" commit -q -m "feat: newer local commit"
: > "$STUB_LOG"; rm -f "$T/log/ready-edit-body"
rc=0; STUB_PR_HEAD="$H21" STUB_PR_EDIT_BODY="$T/log/ready-edit-body" "$B/pr.sh" ENG-21 "feat: final (ENG-21)" "$T/body" --ready > "$T/log/pr-ready-mismatch.out" 2>&1 || rc=$?
ok "ready-mismatch: pr.sh --ready refuses because local head differs from the draft head" "[ $rc = 2 ] && grep -q 'local branch factory/ENG-21 is' '$T/log/pr-ready-mismatch.out' && grep -q 'but the draft head is' '$T/log/pr-ready-mismatch.out'"
ok "ready-mismatch: no title, body or ready call is made" "! grep -q '^gh pr edit ' '$STUB_LOG' && ! grep -q '^gh pr ready ' '$STUB_LOG' && [ \"\$(state_field ENG-21 draftOpen)\" = true ] && [ \"\$(state_field ENG-21 stage)\" = qa ]"
# Reset the branch to the tested head for the successful ready case.
git -C "$W21" reset -q --hard "$H21_NEW"
: > "$STUB_LOG"; rm -f "$T/log/ready-edit-body"
rc=0; STUB_PR_HEAD="$H21_NEW" STUB_PR_EDIT_BODY="$T/log/ready-edit-body" "$B/pr.sh" ENG-21 "feat: final (ENG-21)" "$T/body" --ready > "$T/log/pr-ready.out" 2>&1 || rc=$?
ok "ready: pr.sh --ready exits 0 when the local head equals the draft head" "[ $rc = 0 ]"
ok "ready: applies the final title and body through gh pr edit" "grep -q '^gh pr edit 1 -R acme/test-app --title feat: final (ENG-21) --body-file ' '$STUB_LOG' && grep -q '^Summary' '$T/log/ready-edit-body'"
ok "ready: marks the draft ready with gh pr ready" "grep -q '^gh pr ready 1 -R acme/test-app$' '$STUB_LOG'"
ok "ready: clears draftOpen and hands the claim to review" "jq -e '.draftOpen==false' '$SFT/state/claims/test-app/ENG-21/state.json' >/dev/null && [ \"\$(state_field ENG-21 stage)\" = review ]"

echo "--- ready-then-draft-retry: a --draft retry refuses before pushing when the existing PR is already ready"
printf 'after ready\n' > "$W21/after-ready.txt"
git -C "$W21" add after-ready.txt && git -C "$W21" commit -q -m "feat: commit after ready"
H21_AFTER=$(git -C "$W21" rev-parse HEAD)
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_IS_DRAFT=false "$B/pr.sh" ENG-21 "feat: retry draft (ENG-21)" "$T/body" --draft > "$T/log/pr-readyretry.out" 2>&1 || rc=$?
ok "ready-then-draft-retry: pr.sh exits 2 refusing the ready pull request before create" "[ $rc = 2 ] && grep -q 'not a draft' '$T/log/pr-readyretry.out' && ! grep -q '^gh pr create ' '$STUB_LOG'"
ok "ready-then-draft-retry: the new commit is not pushed and the remote head is unchanged" "[ \"\$(git --git-dir='$T/origin.git' rev-parse refs/heads/factory/ENG-21)\" = '$H21' ] && [ \"\$(git -C '$W21' rev-parse HEAD)\" = '$H21_AFTER' ]"
ok "ready-then-draft-retry: no title/body edit and the claim stays at review with draftOpen false" "! grep -q '^gh pr edit ' '$STUB_LOG' && jq -e '.stage==\"review\" and .draftOpen==false' '$SFT/state/claims/test-app/ENG-21/state.json' >/dev/null"

echo "--- draft-rework: a second --draft reuses the one open draft, keeps it a draft and pushes the new head"
W22=$(make_wt ENG-22 main)
printf 'rework one\n' > "$W22/rw.txt"
git -C "$W22" add rw.txt && git -C "$W22" commit -q -m "feat: rework one"
"$B/claimctl.sh" claim ENG-22 || exit 1
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-22 "feat: rework (ENG-22)" "$T/body" --draft > "$T/log/pr-rework1.out" 2>&1 || rc=$?
ok "draft-rework: first draft open succeeds" "[ $rc = 0 ] && [ \"\$(state_field ENG-22 prNumber)\" = 1 ] && origin_has factory/ENG-22"
printf 'rework two\n' > "$W22/rw.txt"
git -C "$W22" add rw.txt && git -C "$W22" commit -q -m "feat: rework two"
H22=$(git -C "$W22" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$T/log/rework-edit-body"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_IS_DRAFT=true STUB_PR_EDIT_BODY="$T/log/rework-edit-body" "$B/pr.sh" ENG-22 "feat: rework final (ENG-22)" "$T/body" --draft > "$T/log/pr-rework2.out" 2>&1 || rc=$?
ok "draft-rework: second --draft exits 0 and reuses the one open draft" "[ $rc = 0 ] && [ \"\$(tail -n 1 '$T/log/pr-rework2.out')\" = 'https://github.com/acme/test-app/pull/7' ]"
ok "draft-rework: no second change request is created; the existing one gets the new title and body" "[ \"\$(grep -c '^gh pr create ' '$STUB_LOG')\" = 1 ] && grep -q '^gh pr edit 7 -R acme/test-app --title feat: rework final (ENG-22) --body-file ' '$STUB_LOG'"
ok "draft-rework: it stays draft, draftOpen stays true and stage stays qa" "grep -q '^gh pr create .* --draft$' '$STUB_LOG' && ! grep -q '^gh pr ready ' '$STUB_LOG' && [ \"\$(state_field ENG-22 draftOpen)\" = true ] && [ \"\$(state_field ENG-22 stage)\" = qa ] && [ \"\$(state_field ENG-22 prNumber)\" = 7 ]"
ok "draft-rework: the new head is what was pushed to the branch" "[ \"\$(git --git-dir='$T/origin.git' rev-parse refs/heads/factory/ENG-22)\" = '$H22' ] && grep -q 'recovered PR https://github.com/acme/test-app/pull/7: applied the new title and body' '$SFT/logs/factory.jsonl'"

echo "--- draft-rework push failure: a rejected push exits nonzero and does not touch the claim"
printf 'rework three amended\n' > "$W22/rw.txt"
git -C "$W22" add rw.txt && git -C "$W22" commit -q --amend -m "feat: rework amended"
H22A=$(git -C "$W22" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$T/log/rework-edit-body"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_IS_DRAFT=true STUB_PR_EDIT_BODY="$T/log/rework-edit-body" "$B/pr.sh" ENG-22 "feat: rework final (ENG-22)" "$T/body" --draft > "$T/log/pr-rework-pushfail.out" 2>&1 || rc=$?
ok "draft-rework push failure: pr.sh exits 1 and reports the failed push" "[ $rc = 1 ] && grep -q 'could not push factory/ENG-22' '$T/log/pr-rework-pushfail.out'"
ok "draft-rework push failure: no create, edit or claim update is made" "! grep -q '^gh pr create ' '$STUB_LOG' && ! grep -q '^gh pr edit ' '$STUB_LOG' && [ \"\$(state_field ENG-22 draftOpen)\" = true ] && [ \"\$(state_field ENG-22 stage)\" = qa ] && [ \"\$(state_field ENG-22 prNumber)\" = 7 ]"
ok "draft-rework push failure: the remote branch keeps the older head" "[ \"\$(git --git-dir='$T/origin.git' rev-parse refs/heads/factory/ENG-22)\" = '$H22' ] && [ \"\$(git -C '$W22' rev-parse HEAD)\" = '$H22A' ]"

echo "--- draft recovery refuses an existing pull request that is already ready or its draft status is unreadable"
W25=$(make_wt ENG-25 main)
printf 'ready reuse\n' > "$W25/ready.txt"
git -C "$W25" add ready.txt && git -C "$W25" commit -q -m "feat: ready reuse"
"$B/claimctl.sh" claim ENG-25 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one STUB_IS_DRAFT=false "$B/pr.sh" ENG-25 "feat: ready reuse (ENG-25)" "$T/body" --draft > "$T/log/pr-readyreuse.out" 2>&1 || rc=$?
ok "draft reuse ready PR: pr.sh exits 2 and refuses the ready pull request" "[ $rc = 2 ] && grep -q 'not a draft' '$T/log/pr-readyreuse.out' && grep -q '^gh pr view 7 ' '$STUB_LOG'"
ok "draft reuse ready PR: nothing is pushed, no title/body edit and the claim stays claimed" "! origin_has factory/ENG-25 && ! grep -q '^gh pr create ' '$STUB_LOG' && ! grep -q '^gh pr edit ' '$STUB_LOG' && [ \"\$(state_field ENG-25 stage)\" = claimed ] && [ -z \"\$(state_field ENG-25 draftOpen)\" ] && [ -z \"\$(state_field ENG-25 prNumber)\" ]"
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 STUB_IS_DRAFT_FAIL=1 STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one "$B/pr.sh" ENG-25 "feat: ready reuse (ENG-25)" "$T/body" --draft > "$T/log/pr-readyreuse-fail.out" 2>&1 || rc=$?
ok "draft reuse unreadable draft status: pr.sh exits 1, pushes nothing and changes nothing" "[ $rc = 1 ] && grep -q 'cannot tell whether existing pull request' '$T/log/pr-readyreuse-fail.out' && ! origin_has factory/ENG-25 && ! grep -q '^gh pr create ' '$STUB_LOG' && ! grep -q '^gh pr edit ' '$STUB_LOG' && [ \"\$(state_field ENG-25 stage)\" = claimed ] && [ -z \"\$(state_field ENG-25 draftOpen)\" ]"
: > "$STUB_LOG"
rc=0; STUB_PR_LIST_MODE=lookupfail "$B/pr.sh" ENG-25 "feat: ready reuse (ENG-25)" "$T/body" --draft > "$T/log/pr-readyreuse-lookupfail.out" 2>&1 || rc=$?
ok "draft lookup failure: pr.sh exits 1 before pushing and changes nothing" "[ $rc = 1 ] && grep -q 'could not look up an existing open pull request' '$T/log/pr-readyreuse-lookupfail.out' && ! origin_has factory/ENG-25 && ! grep -q '^gh pr create ' '$STUB_LOG' && [ \"\$(state_field ENG-25 stage)\" = claimed ]"

echo "--- claim record failures in --draft and --ready exit nonzero instead of reporting success"
mv "$B/claimctl.sh" "$B/claimctl.real"
cat > "$B/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "${STUB_CLAIMCTL_SET_STAGE_FAIL:-0}" = 1 ] && [ "$1" = set-stage ]; then
  echo "claimctl.sh: simulated set-stage failure" >&2
  exit 1
fi
exec "$(dirname "$0")/claimctl.real" "$@"
EOS
chmod +x "$B/claimctl.sh"
W26=$(make_wt ENG-26 main)
printf 'claim stage fail\n' > "$W26/claimfail.txt"
git -C "$W26" add claimfail.txt && git -C "$W26" commit -q -m "feat: claim stage fail"
"$B/claimctl.sh" claim ENG-26 || exit 1
: > "$STUB_LOG"
rc=0; STUB_CLAIMCTL_SET_STAGE_FAIL=1 "$B/pr.sh" ENG-26 "feat: claim stage fail (ENG-26)" "$T/body" --draft > "$T/log/pr-claimfail-draft.out" 2>&1 || rc=$?
ok "draft claim stage failure: pr.sh exits 1 and reports the failed stage write" "[ $rc = 1 ] && grep -q 'could not set stage qa on claim ENG-26' '$T/log/pr-claimfail-draft.out'"
ok "draft claim stage failure: create ran but the claim stays claimed with the fields recorded" "grep -q '^gh pr create .* --draft$' '$STUB_LOG' && [ \"\$(state_field ENG-26 stage)\" = claimed ] && [ \"\$(state_field ENG-26 draftOpen)\" = true ] && [ \"\$(state_field ENG-26 prNumber)\" = 1 ]"
W27=$(make_wt ENG-27 main)
printf 'ready stage fail\n' > "$W27/readystage.txt"
git -C "$W27" add readystage.txt && git -C "$W27" commit -q -m "feat: ready stage fail"
H27=$(git -C "$W27" rev-parse HEAD)
"$B/claimctl.sh" claim ENG-27 || exit 1
rc=0; "$B/pr.sh" ENG-27 "feat: ready stage fail (ENG-27)" "$T/body" --draft > "$T/log/pr-27-draft.out" 2>&1 || rc=$?
ok "ready claim stage fixture: initial draft open succeeds" "[ $rc = 0 ] && [ \"\$(state_field ENG-27 stage)\" = qa ] && [ \"\$(state_field ENG-27 draftOpen)\" = true ]"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H27" STUB_CLAIMCTL_SET_STAGE_FAIL=1 "$B/pr.sh" ENG-27 "feat: final (ENG-27)" "$T/body" --ready > "$T/log/pr-claimfail-ready.out" 2>&1 || rc=$?
ok "ready claim stage failure: pr.sh exits 1 after gh pr ready and reports the failed stage write" "[ $rc = 1 ] && grep -q 'could not set stage review on claim ENG-27' '$T/log/pr-claimfail-ready.out' && grep -q '^gh pr ready 1 -R acme/test-app$' '$STUB_LOG'"
ok "ready claim stage failure: draftOpen is cleared but the claim stays qa instead of review" "[ \"\$(state_field ENG-27 stage)\" = qa ] && jq -e '.draftOpen==false' '$SFT/state/claims/test-app/ENG-27/state.json' >/dev/null"
mv "$B/claimctl.real" "$B/claimctl.sh"
chmod +x "$B/claimctl.sh"

echo "--- gitlab-create-exists: FORGE=gitlab recovery runs bin/pr.sh end to end against the glab stub"
jq '.repositories["Test App"] = ((.repositories["Test App"] | del(.github)) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/test-app",baseBranch:"main"})' "$P" > "$T/pol" && mv "$T/pol" "$P"
W23=$(make_wt ENG-23 main)
printf 'gitlab draft refused\n' > "$W23/gl-draft.txt"
git -C "$W23" add gl-draft.txt && git -C "$W23" commit -q -m "feat: gitlab draft refused"
"$B/claimctl.sh" claim ENG-23 || exit 1
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-23 "feat: gitlab draft (ENG-23)" "$T/body" --draft > "$T/log/pr-gitlab-draft.out" 2> "$T/log/pr-gitlab-draft.err" || rc=$?
ok "gitlab draft-off: pr.sh --draft refuses on GitLab without pushing or opening" "[ $rc = 2 ] && grep -q 'draftDuringQa is off or the forge is not GitHub' '$T/log/pr-gitlab-draft.err' && ! origin_has factory/ENG-23 && ! grep -q '^glab ' '$STUB_LOG' && [ \"\$(state_field ENG-23 stage)\" = claimed ]"
: > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-23 "feat: gitlab ready (ENG-23)" "$T/body" --ready > "$T/log/pr-gitlab-ready.out" 2> "$T/log/pr-gitlab-ready.err" || rc=$?
ok "gitlab ready-off: pr.sh --ready refuses on GitLab before changing title or body" "[ $rc = 2 ] && grep -q 'draftDuringQa is off or the forge is not GitHub' '$T/log/pr-gitlab-ready.err' && ! grep -q '^glab ' '$STUB_LOG' && ! grep -q '^gh ' '$STUB_LOG' && [ \"\$(state_field ENG-23 stage)\" = claimed ]"
W19=$(make_wt ENG-19 main)
printf 'gitlab recovery\n' > "$W19/gitlab.txt"
git -C "$W19" add gitlab.txt && git -C "$W19" commit -q -m "feat: gitlab recovery"
"$B/claimctl.sh" claim ENG-19 || exit 1
: > "$STUB_LOG"; rm -f "$T/log/gl-edit-body"
rc=0; STUB_GL_CREATE_FAIL=1 STUB_GL_BODY="$T/log/gl-edit-body" "$B/pr.sh" ENG-19 "feat: gitlab exists (ENG-19)" "$T/body" > "$T/log/pr-gitlab.out" 2> "$T/log/pr-gitlab.err" || rc=$?
ok "gitlab-create-exists: pr.sh exits 0" "[ $rc = 0 ]"
ok "gitlab-create-exists: no gh call is made" "! grep -q '^gh ' '$STUB_LOG'"
ok "gitlab-create-exists: create POST is attempted through glab api" "grep -q '^glab api projects/acme%2Ftest-app/merge_requests -X POST ' '$STUB_LOG'"
ok "gitlab-create-exists: the open merge request lookup uses the branch head and normalised fields" "grep -q '^glab api projects/acme%2Ftest-app/merge_requests?per_page=2&source_branch=factory/ENG-19&state=opened --hostname gitlab.example.com$' '$STUB_LOG'"
ok "gitlab-create-exists: the recovered merge request gets the new title and description through PUT" "grep -q '^glab api projects/acme%2Ftest-app/merge_requests/9 -X PUT ' '$STUB_LOG' && [ \"\$(jq -r .title '$T/log/gl-edit-body')\" = 'feat: gitlab exists (ENG-19)' ] && [ \"\$(jq -r .description '$T/log/gl-edit-body')\" = \"\$(cat '$T/body')\" ]"
ok "gitlab-create-exists: stdout last line is the existing merge request URL" "[ \"\$(tail -n 1 '$T/log/pr-gitlab.out')\" = 'https://gitlab.example.com/acme/test-app/-/merge_requests/9' ]"
ok "gitlab-create-exists: the worktree is linked to merge request 9" "grep -q '^orca worktree set .*--gitlab-mr 9' '$STUB_LOG'"
ok "gitlab-create-exists: claim advances to ci-wait" "[ \"\$(state_field ENG-19 stage)\" = ci-wait ]"
ok "gitlab-create-exists: log records that the title and body were applied" "grep -q 'recovered PR https://gitlab.example.com/acme/test-app/-/merge_requests/9: applied the new title and body' '$SFT/logs/factory.jsonl'"
ok "gitlab-create-exists: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-19' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
