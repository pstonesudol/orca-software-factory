#!/bin/bash
# tests/mergeability-suite.sh [REPO_DIR]
# Stub tests for the local mergeability gate in bin/pr.sh: clean, conflict, behind and unknown against a real
# local bare origin and real worktrees. Fake HOME, stub gh and orca; never touches real GitHub or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-mergeability-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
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
    one) echo '[{"url":"https://github.com/acme/test-app/pull/7"}]';;
    two) echo '[{"url":"https://github.com/acme/test-app/pull/7"},{"url":"https://github.com/acme/test-app/pull/8"}]';;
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
exit 0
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
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_PR_BODY="$T/log/pr-body"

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

echo "--- create-exists: a failed create recovers the single open PR for the branch"
W7=$(make_wt ENG-7 main)
printf 'create exists\n' > "$W7/exists.txt"
git -C "$W7" add exists.txt && git -C "$W7" commit -q -m "feat: existing pr create"
"$B/claimctl.sh" claim ENG-7 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=one "$B/pr.sh" ENG-7 "feat: create exists (ENG-7)" "$T/body" > "$T/log/pr-exists.out" 2> "$T/log/pr-exists.err" || rc=$?
ok "create-exists: pr.sh exits 0" "[ $rc = 0 ]"
ok "create-exists: stdout last line is the existing PR URL" "[ \"\$(tail -n 1 '$T/log/pr-exists.out')\" = 'https://github.com/acme/test-app/pull/7' ]"
ok "create-exists: looks up the open PR for the branch" "grep -q '^gh pr list .*--head factory/ENG-7.*--state open' '$STUB_LOG'"
ok "create-exists: claim advances to ci-wait" "[ \"\$(state_field ENG-7 stage)\" = ci-wait ]"
ok "create-exists: log records the existing PR URL" "grep -q 'PR opened https://github.com/acme/test-app/pull/7' '$SFT/logs/factory.jsonl'"
ok "create-exists: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-7' ]"

echo "--- create-many: a failed create does not advance when several open PRs match the branch"
W8=$(make_wt ENG-8 main)
printf 'create many\n' > "$W8/many.txt"
git -C "$W8" add many.txt && git -C "$W8" commit -q -m "feat: multiple pr create"
"$B/claimctl.sh" claim ENG-8 || exit 1
: > "$STUB_LOG"
rc=0; STUB_PR_CREATE_FAIL=1 STUB_PR_LIST_MODE=two "$B/pr.sh" ENG-8 "feat: create many (ENG-8)" "$T/body" > "$T/log/pr-many.out" 2> "$T/log/pr-many.err" || rc=$?
ok "create-many: pr.sh exits 1" "[ $rc = 1 ]"
ok "create-many: stderr reports the create error" "grep -q 'could not open PR for ENG-8' '$T/log/pr-many.err'"
ok "create-many: stdout has no PR URL" "! grep -q 'https://github.com/acme/test-app/pull/' '$T/log/pr-many.out'"
ok "create-many: claim does not advance to ci-wait" "[ \"\$(state_field ENG-8 stage)\" != ci-wait ]"
ok "create-many: claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-8' ]"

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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
