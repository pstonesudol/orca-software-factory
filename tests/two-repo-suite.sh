#!/bin/bash
# Exercise installed scripts with two projects, overlapping ticket keys and stub CLIs.
set -e
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-two.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin" CALLS="$T/calls"
export FACTORY_REPORTS_SWEEP=0
unset FACTORY_PROJECT FACTORY_POLICY FACTORY_REPO_GH FACTORY_CHECKS_RE
mkdir -p "$HOME" "$T/stub" "$T/one" "$T/two"
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$CALLS"
case "$*" in
  "auth status") exit 0;;
  "pr list --repo acme/one "*) echo '[]';;
  "pr list --repo acme/two "*) echo '[{"number":1,"headBranch":"factory/OPS-1","labels":[],"mergeable":"clean"}]';;
  "pr view 7 -R acme/two --json state "*) echo '{"state":"merged"}';;
  "pr view 7 -R acme/one --json state "*) echo '{"state":"closed"}';;
  "pr view 7 -R acme/two --json headRefName,labels,title "*) echo '{"headBranch":"factory/OPS-1","labels":[],"title":"Work"}';;
  "pr view 8 -R acme/two --json state "*) echo '{"state":"open"}';;
  "pr view 8 -R acme/one --json state "*) echo '{"state":"open"}';;
  "pr view 8 -R acme/one --json labels "*) echo '{"labels":[]}';;
  "api user "*) echo factory-bot;;
  "api repos/acme/one/issues/8/comments "*) exit 0;;
  *) exit 99;;
esac
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$CALLS"
case "$*" in
  "linear list-issues --team ENG --project App One "*) echo '{"result":{"issues":[]}}';;
  "linear list-issues --team OPS --project App Two "*) echo '{"result":{"issues":[{"identifier":"OPS-1","labels":[],"title":"Work"}]}}';;
  "linear issue "*) echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}},"issue":{"identifier":"OPS-1","labels":[],"title":"Second project","description":"Test repository settings in the worker spec."}}}';;
  *) exit 99;;
esac
EOF
chmod +x "$T/stub/"*
export LINEAR_WORKSPACE=acme
PROJECT_NAME="App One" TEAM=ENG GITHUB_REPO=acme/one CHECKOUT_PATH="$T/one" CHECKS_RE=build "$D/setup/init.sh" </dev/null >/dev/null
SF="$HOME/.orca/software-factory"; B="$SF/bin"; P="$SF/intake-policy.json"
"$B/claimctl.sh" claim ENG-2
mv "$SF/state/claims/one/ENG-2" "$SF/state/claims/"
jq 'del(.repo)' "$SF/state/claims/ENG-2/state.json" > "$T/old"
mv "$T/old" "$SF/state/claims/ENG-2/state.json"
"$B/claimctl.sh" release ENG-2 released
PROJECT_NAME="App Two" TEAM=OPS PROJECT_SLUG=custom GITHUB_REPO=acme/two CHECKOUT_PATH="$T/two" CHECKS_RE=test "$D/setup/init.sh" add-repo </dev/null >/dev/null
jq '.enabled=true | .limits.maxConcurrentImplementations=2 |
  .repositories["App Two"] += {baseBranch:"next", checksRe:"^unit", requiredCheckCount:3,
    mergeMode:"auto",testCommands:["make verify"],prTitleRule:"Use OPS prefix"}' "$P" > "$T/pol"
mv "$T/pol" "$P"
"$SF/precheck-health.sh"
"$SF/precheck-intake.sh"
grep -q 'pr list --repo acme/one' "$CALLS"
grep -q 'team ENG --project App One' "$CALLS"
echo "PASS  both prechecks wake for work only in the second project"

mkdir -p "$HOME/orca/workspaces/"{one,two}/ops-1-test
(
  export FACTORY_PROJECT="App Two"
  . "$B/lib.sh"
  [ "$REPO_GH:$CHECKS_RE:$REQUIRED_COUNT:$BASE_BRANCH:$CHECKOUT" = "acme/two:^unit:3:next:$T/two" ]
  [ "$(worktree_of OPS-1)" = "$HOME/orca/workspaces/two/ops-1-test" ]
  [ "$(effective_mode OPS-1)" = auto ]
  spec=$("$B/stage.sh" OPS-1 review)
  grep -q 'origin/next' "$spec"
  grep -q 'make verify' "$spec"
  grep -q 'Use OPS prefix' "$spec"
  spec=$("$B/stage.sh" OPS-1 triage)
  grep -q "can be met and verified with the factory's tools" "$spec"
  grep -q 'one message' "$spec"
  grep -q 'together' "$spec"
  printf 'Address the failing CI check from the event.\n' > "$T/fix-extra"
  spec=$("$B/stage.sh" OPS-1 fix "$T/fix-extra")
  grep -q 'never force push' "$spec"
  grep -q 'do not wait for or watch remote checks' "$spec"
  grep -q 'report the new head' "$spec"
  grep -q 'Never request a review from an app' "$spec"
  grep -q 'review-stage.sh start' "$spec"
  grep -q 'unless the PR conflicts with its base' "$spec"
)
echo "PASS  runtime CI settings, checkout, base, worktree and merge override"
FACTORY_PROJECT="App One" "$B/lock.sh" acquire pr-7 first
FACTORY_PROJECT="App Two" "$B/event-guard.sh" pr 7
FACTORY_PROJECT="App Two" "$B/lock.sh" acquire pr-7 second
FACTORY_PROJECT="App One" "$B/lock.sh" release pr-7
rc=0; FACTORY_PROJECT="App Two" "$B/event-guard.sh" pr 7 > "$T/guard" || rc=$?
[ "$rc" = 10 ] && grep -q 'held by second' "$T/guard" || exit 1
FACTORY_PROJECT="App Two" "$B/lock.sh" release pr-7
FACTORY_PROJECT="App Two" "$B/event-guard.sh" pr 7
FACTORY_PROJECT="App One" "$B/lock.sh" acquire e2e first
if FACTORY_PROJECT="App Two" "$B/lock.sh" acquire e2e second; then exit 1; fi
"$B/lock.sh" release e2e
FACTORY_PROJECT="App One" "$B/lock.sh" acquire merge-queue first
FACTORY_PROJECT="App Two" "$B/lock.sh" acquire merge-queue second
if FACTORY_PROJECT="App One" "$B/lock.sh" acquire merge-queue third; then exit 1; fi
[ -d "$SF/state/locks/merge-queue-one" ] && [ -d "$SF/state/locks/merge-queue-custom" ]
FACTORY_PROJECT="App One" "$B/lock.sh" release merge-queue first
[ ! -d "$SF/state/locks/merge-queue-one" ] && [ -d "$SF/state/locks/merge-queue-custom" ]
FACTORY_PROJECT="App Two" "$B/lock.sh" release merge-queue second
[ ! -d "$SF/state/locks/merge-queue-custom" ]
echo "PASS  PR locks and event guards are isolated, e2e remains global and each repository has its own merge lock"
C="$B/claimctl.sh"
if "$C" claim ENG-1 2>/dev/null; then exit 1; fi
for project in "App One" "App Two"; do
  FACTORY_PROJECT="$project" "$C" claim ENG-1
  FACTORY_PROJECT="$project" "$C" set-field ENG-1 prNumber 7
done
[ -f "$SF/state/claims/custom/ENG-1/state.json" ]
[ -f "$SF/state/claims/one/ENG-1/state.json" ]
[ "$("$C" active | grep -c '^ENG-1$')" = 2 ]
rc=0; "$SF/precheck-intake.sh" || rc=$?
[ "$rc" = 1 ]
echo "PASS  claims isolated and global concurrency enforced"
for project in "App One" "App Two"; do
  FACTORY_PROJECT="$project" "$C" set-stage ENG-1 awaiting-approval
done
jq '.merge.allowBotMerge=true | .repositories["App Two"].allowBotMerge=false' "$P" > "$T/pol" && mv "$T/pol" "$P"
"$SF/precheck-intake.sh"
"$B/approvals.sh" --dry > "$T/approvals"
grep -q 'WOULD release ENG-1' "$T/approvals"
grep -q 'WOULD finish ENG-1' "$T/approvals"
[ "$("$B/watchdog.sh" --dry | grep -c 'ok ENG-1')" = 2 ]
[ "$("$B/recover.sh" --dry | grep -c 'skip ENG-1')" = 2 ]
echo "PASS  waiting approvals wake at capacity and all sweeps cover both repos"
for project in "App One" "App Two"; do
  FACTORY_PROJECT="$project" "$C" claim ENG-4
  FACTORY_PROJECT="$project" "$C" set-field ENG-4 prNumber 8
  FACTORY_PROJECT="$project" "$C" set-stage ENG-4 awaiting-approval
done
"$B/approvals.sh" --dry > "$T/approvals-manual"
[ "$(grep -c 'waiting for manual merge ENG-4' "$T/approvals-manual")" = 1 ]
grep -q '^waiting ENG-4 PR 8' "$T/approvals-manual"
echo "PASS  per-repository allowBotMerge false reports manual only for the forbidden repo"
echo "PASS  a PR merged by hand in a forbidden repo still finishes its ticket"
FACTORY_PROJECT="App One" "$C" set-stage ENG-2 claimed
[ "$("$C" active | grep -c ENG-2)" = 1 ]
FACTORY_PROJECT="App One" "$C" release ENG-2 released
jq -e '.stage=="released"' "$SF/state/claims/ENG-2/state.json" >/dev/null
echo "PASS  legacy claim handled once and released in place"
jq '.repositories["App One"].stages.skip=["triage"]' "$P" > "$T/pol" && mv "$T/pol" "$P"
[ "$(FACTORY_PROJECT="App One" "$B/skip.sh")" = triage ]
[ -z "$(FACTORY_PROJECT="App Two" "$B/skip.sh")" ]
echo "PASS  per-project skip override applies only to that project"
