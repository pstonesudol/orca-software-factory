#!/bin/bash
# tests/precheck-health-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-health.sh: a quiet factory starts no session; dry-run WOULD lines,
# factory/* pull requests with a conflict, a failing check or an unresolved thread, and approval signals wake it;
# broken reads and dry runs exit 2.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-precheck-health.XXXXXX") || exit 2
T=$(cd "$T" && pwd); export T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = list ]; then
  if [ "${STUB_LIST_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request list failure" >&2; exit 1; fi
  limit=30; prev=""
  for a in "$@"; do [ "$prev" = "--limit" ] && limit=$a; prev=$a; done
  jq -c --argjson n "$limit" '.[:$n]' "$T/open.json"; exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  num=$3
  case " $* " in
    *" --json headRefOid "*)
      if [ "${STUB_HEAD_FAIL:-0}" = 1 ]; then echo "gh: simulated head read failure" >&2; exit 1; fi
      printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-abc123}"; exit 0;;
    *" --json statusCheckRollup "*)
      if [ "${STUB_CHECKS_FAIL:-0}" = 1 ] || [ -e "$T/checks-$num.fail" ]; then echo "gh: simulated checks read failure" >&2; exit 1; fi
      if [ -f "$T/checks-$num.json" ]; then cat "$T/checks-$num.json"; else echo '[{"name":"ci","state":"pass"}]'; fi; exit 0;;
    *" --json labels "*)
      if [ "${STUB_LABELS_FAIL:-0}" = 1 ]; then echo "gh: simulated labels read failure" >&2; exit 1; fi
      printf '{"labels":%s}\n' "${STUB_LABELS_JSON:-[]}"; exit 0;;
    *" --json state "*)
      if [ "${STUB_STATE_FAIL:-0}" = 1 ]; then echo "gh: simulated state read failure" >&2; exit 1; fi
      printf '{"state":"%s"}\n' "${STUB_STATE:-open}"; exit 0;;
  esac
fi
if [ "$1" = api ]; then
  case "$2" in
    repos/*/activity*)
      if [ "${STUB_PUSHED_FAIL:-0}" = 1 ]; then echo "gh: simulated activity read failure" >&2; exit 1; fi
      printf '%s\n' "${STUB_PUSHED_AT:-}"; exit 0;;
    user)
      if [ "${STUB_WHOAMI_FAIL:-0}" = 1 ]; then echo "gh: simulated user read failure" >&2; exit 1; fi
      printf '%s\n' "${STUB_WHOAMI:-owner}"; exit 0;;
    repos/*/issues/*/comments)
      if [ "${STUB_COMMENTS_FAIL:-0}" = 1 ]; then echo "gh: simulated comments read failure" >&2; exit 1; fi
      printf '%s' "${STUB_COMMENTS_JSON:-[]}" | jq -c '.[]'
      exit 0;;
    graphql)
      if [ "${STUB_THREADS_FAIL:-0}" = 1 ]; then echo "gh: simulated threads read failure" >&2; exit 1; fi
      printf '%s\n' "${STUB_THREADS:-0}"; exit 0;;
  esac
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "orchestration worker-show")
    if [ "${STUB_WORKER_DOWN:-0}" = 1 ]; then echo '{"ok":true,"result":{"stage":"settled"}}';
    else echo '{"ok":true,"result":{"stage":"running"}}'; fi
    exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true' "$P" > "$T/policy.base" && cp "$T/policy.base" "$P"
defaults() {
  cp "$T/policy.base" "$P"
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app"
  printf '[]\n' > "$T/open.json"
  rm -f "$T"/checks-*.json "$T"/checks-*.fail
  unset STUB_LIST_FAIL STUB_CHECKS_FAIL STUB_LABELS_FAIL STUB_WHOAMI_FAIL STUB_COMMENTS_FAIL STUB_THREADS_FAIL STUB_STATE_FAIL STUB_LABELS_JSON STUB_THREADS STUB_WORKER_DOWN STUB_PUSHED_AT STUB_PUSHED_FAIL STUB_HEAD_SHA STUB_HEAD_FAIL
  export STUB_STATE=open STUB_LABELS_JSON='[]' STUB_WHOAMI=owner STUB_COMMENTS_JSON='[]' STUB_THREADS=0
}
set_policy() { jq "$1" "$P" > "$T/p" && mv "$T/p" "$P"; }
open_prs() { printf '%s\n' "$1" > "$T/open.json"; }
claim() { # KEY JSON
  mkdir -p "$SF/state/claims/test-app/$1"
  printf '%s\n' "$2" > "$SF/state/claims/test-app/$1/state.json"
}
now() { date -u +%FT%TZ; }
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-health.sh" > "$T/out" 2> "$T/err" || rc=$?; }

defaults
run
ok "quiet factory with nothing to do exits 1 silently" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults
open_prs '[{"number":3,"headBranch":"feature/human","mergeable":"conflict"}]'
run
ok "only a non-factory open pull request exits 1 and makes no cr_checks call" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-4.json"
run
ok "green conflict-free factory pull request with no unresolved thread exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'statusCheckRollup' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-4.json"
run
ok "a failing check on a factory pull request exits 0" "[ $rc = 0 ] && ! grep -q 'graphql' '$STUB_LOG'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"conflict"}]'
run
ok "a conflicting factory pull request exits 0 without reading checks" "[ $rc = 0 ] && grep -q 'pr list' '$STUB_LOG' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
run STUB_THREADS=1
ok "an unresolved thread on a factory pull request exits 0" "[ $rc = 0 ] && grep -q 'graphql' '$STUB_LOG'"

# A stale claim makes the real watchdog --dry print WOULD release.
defaults
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run
ok "a stale claim that makes watchdog --dry print WOULD release exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A fresh claim with a live worker is healthy work in flight.
defaults
claim ENG-2 '{"issue":"ENG-2","repo":"acme/test-app","stage":"dev","dispatchId":"disp-live","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
run
ok "a fresh claim with a live worker exits 1 and worker-show was asked" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-live' '$STUB_LOG'"

# A held claim is parked on an owner decision and never wakes the sweep.
defaults
claim ENG-3 '{"issue":"ENG-3","repo":"acme/test-app","stage":"dev","onHold":true,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run
ok "an onHold claim exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

# awaiting-approval with no signal is quiet; the merge-approved label wakes approvals.
awaiting_claim() {
  local n; n=$(now)
  claim ENG-5 '{"issue":"ENG-5","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z","stageStartedAt":"'"$n"'","updatedAt":"'"$n"'"}'
}
defaults; set_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run
ok "awaiting-approval with no signal exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; set_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run STUB_LABELS_JSON='["merge-approved"]'
ok "awaiting-approval with the merge-approved label exits 0" "[ $rc = 0 ] && grep -q 'labels' '$STUB_LOG'"

defaults; set_policy '.enabled=false'
run
ok "enabled false exits 1" "[ $rc = 1 ] && ! grep -q 'gh ' '$STUB_LOG'"

defaults
"$SF/bin/lock.sh" acquire install suite-owner 90 || exit 2
run
rc_lock=$rc
"$SF/bin/lock.sh" release install suite-owner
ok "install lock held exits 1 with a note" "[ $rc_lock = 1 ] && grep -q 'install-fix is running' '$T/err'"

defaults
cp "$SF/bin/watchdog.sh" "$T/watchdog.real"
printf '#!/bin/bash\necho "WOULD release ENG-9: fixed dry line"\nexit 0\n' > "$SF/bin/watchdog.sh"; chmod +x "$SF/bin/watchdog.sh"
run
mv "$T/watchdog.real" "$SF/bin/watchdog.sh"
ok "a fixed WOULD line from a replaced dry run exits 0" "[ $rc = 0 ]"

defaults
cp "$SF/bin/approvals.sh" "$T/approvals.real"
printf '#!/bin/bash\necho "simulated approvals failure" >&2\nexit 1\n' > "$SF/bin/approvals.sh"; chmod +x "$SF/bin/approvals.sh"
run
mv "$T/approvals.real" "$SF/bin/approvals.sh"
ok "a dry run exiting nonzero exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated approvals failure' '$T/err'"

defaults
run STUB_LIST_FAIL=1
ok "a failed pull request list exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated pull request list failure' '$T/err'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
run STUB_CHECKS_FAIL=1
ok "a failed checks read exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated checks read failure' '$T/err'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
run STUB_THREADS_FAIL=1
ok "a failed unresolved threads read exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated threads read failure' '$T/err'"

defaults
printf '{ not json\n' > "$P"
run
ok "invalid policy JSON exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'not valid JSON' '$T/err'"

defaults
open_prs '[{"number":4,"headBranch":"factory/ENG-4","mergeable":"clean"}]'
run STUB_THREADS=not-a-number
ok "a non-numeric unresolved thread count exits 2 with the value, not a filename error" "[ $rc = 2 ] && grep -q 'cannot parse unresolved thread count for acme/test-app#4: not-a-number' '$T/err' && ! grep -q 'cannot open' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run STUB_LABELS_FAIL=1
ok "unreadable approval labels exit 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated labels read failure' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run STUB_WHOAMI_FAIL=1
ok "unreadable approval identity exits 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated user read failure' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run STUB_COMMENTS_FAIL=1
ok "unreadable approval comments exit 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated comments read failure' '$T/err'"

defaults
jq -n '[range(1;31) | {number:.,headBranch:"feature/human",mergeable:"conflict"}] + [{number:31,headBranch:"factory/ENG-31",mergeable:"conflict"}]' > "$T/open.json"
run
ok "a conflicting factory pull request beyond the default 30 is still found" "[ $rc = 0 ] && grep -q -- '--limit' '$STUB_LOG'"

defaults
jq -n '[range(1;1001) | {number:.,headBranch:"feature/human",mergeable:"clean"}]' > "$T/open.json"
run
ok "a pull request list reaching the result cap fails closed with exit 2" "[ $rc = 2 ] && grep -q 'reached its 1000 result cap' '$T/err'"

defaults
claim ENG-6 '{"issue":"ENG-6","repo":"acme/test-app","stage":"qa","prNumber":5,"dispatchId":"disp-live","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
printf '[{"name":"build","state":"pending"}]\n' > "$T/checks-5.json"
run GH_TRY_FAST=1
ok "pending checks with no readable push time and no recorded timer wake health" "[ $rc = 0 ] && jq -e '(has(\"ciWaitStartedAt\") | not)' '$SF/state/claims/test-app/ENG-6/state.json' >/dev/null"
env GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd" 2>&1
ok "the real watchdog records the fallback CI timer" "jq -e '.ciWaitStartedAt != null' '$SF/state/claims/test-app/ENG-6/state.json' >/dev/null"
run GH_TRY_FAST=1
ok "once the timer is recorded pending checks are quiet again" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults
claim ENG-7 '{"issue":"ENG-7","repo":"acme/test-app","stage":"qa","prNumber":5,"dispatchId":"disp-live","ciWaitStartedAt":"2020-01-01T00:00:00Z","ciWaitHead":"deadbeef","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
printf '[{"name":"build","state":"pending"}]\n' > "$T/checks-5.json"
run GH_TRY_FAST=1 STUB_HEAD_SHA=abc123
ok "pending checks with a timer from an older head wake health" "[ $rc = 0 ] && jq -e '.ciWaitHead==\"deadbeef\"' '$SF/state/claims/test-app/ENG-7/state.json' >/dev/null"
env GH_TRY_FAST=1 STUB_HEAD_SHA=abc123 "$SF/bin/watchdog.sh" > "$T/wd2" 2>&1
ok "the real watchdog resets the timer for the current head" "jq -e '.ciWaitHead==\"abc123\"' '$SF/state/claims/test-app/ENG-7/state.json' >/dev/null"
run GH_TRY_FAST=1 STUB_HEAD_SHA=abc123
ok "once the timer is tied to the current head pending checks are quiet again" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
