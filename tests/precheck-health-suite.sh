#!/bin/bash
# tests/precheck-health-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-health.sh: a quiet factory starts no session; dry-run WOULD lines,
# factory/* pull requests that need action (orphaned claim, conflict, failing check, unresolved thread or stalled
# head), approval signals and pending cleanup wake it; broken reads and dry runs exit 2.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-precheck-health.XXXXXX") || exit 2
T=$(cd "$T" && pwd); export T; trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls" STUB_LINEAR_LABELS_FILE="$T/linear-labels.json"
export FACTORY_REPORTS_SWEEP=0
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = list ]; then
  if [ "${STUB_LIST_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request list failure" >&2; exit 1; fi
  if [ -n "${STUB_PR_LIST_BY_REPO:-}" ]; then
    repo=""; prev=""
    for arg in "$@"; do
      if [ "$prev" = "--repo" ]; then repo=$arg; break; fi
      prev=$arg
    done
    printf '%s\n' "$STUB_PR_LIST_BY_REPO" | jq -c --arg r "$repo" '.[$r] // []'
    exit 0
  fi
  printf '%s\n' "${STUB_PR_LIST_JSON:-[]}"; exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  num=$3
  case " $* " in
    *" --json headRefOid "*)
      if [ "${STUB_HEAD_FAIL:-0}" = 1 ]; then echo "gh: simulated head read failure" >&2; exit 1; fi
      printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-abc123}"; exit 0;;
    *" --json statusCheckRollup "*)
      if [ "${STUB_CHECKS_FAIL:-0}" = 1 ] || [ -e "$T/checks-$num.fail" ]; then echo "gh: simulated checks read failure" >&2; exit 1; fi
      if [ -f "$T/checks-$num.json" ]; then cat "$T/checks-$num.json"; else checks=${STUB_CHECKS_JSON:-}; [ -n "$checks" ] || checks='[{"name":"build","state":"pass"}]'; printf '%s\n' "$checks"; fi; exit 0;;
    *" --json labels "*)
      if [ "${STUB_LABELS_FAIL:-0}" = 1 ]; then echo "gh: simulated labels read failure" >&2; exit 1; fi
      case "$num" in
        5) printf '{"labels":%s}\n' "${STUB_PR_5_LABELS_JSON:-${STUB_LABELS_JSON:-[]}}";;
        6) printf '{"labels":%s}\n' "${STUB_PR_6_LABELS_JSON:-${STUB_LABELS_JSON:-[]}}";;
        *) printf '{"labels":%s}\n' "${STUB_LABELS_JSON:-[]}";;
      esac
      exit 0;;
    *" --json state "*)
      if [ "${STUB_STATE_FAIL:-0}" = 1 ]; then echo "gh: simulated state read failure" >&2; exit 1; fi
      printf '{"state":"%s"}\n' "${STUB_STATE:-open}"; exit 0;;
  esac
fi
if [ "$1" = api ]; then
  case "$2" in
    repos/*/activity*)
      if [ "${STUB_ACTIVITY_FAIL:-0}" = 1 ] || [ "${STUB_PUSHED_FAIL:-0}" = 1 ]; then echo "gh: simulated activity read failure" >&2; exit 1; fi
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
    repos/*/pulls/*/reviews)
      if [ "${STUB_REVIEWS_FAIL:-0}" = 1 ]; then echo "gh: simulated reviews read failure" >&2; exit 1; fi
      if [ -n "$STUB_LATEST_REVIEWS_JSON" ]; then
        printf '%s' "$STUB_LATEST_REVIEWS_JSON" | jq -c '.[] | {login, state, at: (.at // "2026-01-01T00:00:00Z")}'
      fi
      exit 0;;
  esac
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "orchestration worker-show")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    case " ${STUB_WORKER_SHOW_FAIL_IDS:-} " in *" $d "*) echo "orca: simulated worker-show failure for $d" >&2; exit 1;; esac
    if [ -n "$d" ] && [ -f "$T/worker-$d.json" ]; then cat "$T/worker-$d.json"; [ -z "${STUB_WORKER_RC:-}" ] || exit "$STUB_WORKER_RC"; exit 0; fi
    if [ -n "${STUB_WORKER_JSON:-}" ]; then printf '%s\n' "$STUB_WORKER_JSON"; else
      if [ "${STUB_WORKER_DOWN:-0}" = 1 ]; then echo '{"ok":true,"result":{"stage":"settled"}}';
      else echo '{"ok":true,"result":{"stage":"running"}}'; fi
    fi
    [ -n "${STUB_WORKER_RC:-}" ] && exit "$STUB_WORKER_RC"
    exit 0;;
  "bot chats")
    if [ -n "${STUB_BOT_CHATS_JSON:-}" ]; then printf '%s\n' "$STUB_BOT_CHATS_JSON"; else printf '{"ok":true,"result":{"chats":[]}}\n'; fi
    exit 0;;
  "linear issue")
    if [ "${STUB_LINEAR_FAIL:-0}" = 1 ]; then echo "orca: simulated linear issue failure" >&2; exit 1; fi
    if [ -n "${STUB_LINEAR_RAW:-}" ]; then printf '%s\n' "$STUB_LINEAR_RAW"; exit 0; fi
    labels="${STUB_LINEAR_LABELS_JSON:-[]}"
    if [ -n "${STUB_LINEAR_LABELS_FILE:-}" ] && [ -f "$STUB_LINEAR_LABELS_FILE" ]; then labels=$(cat "$STUB_LINEAR_LABELS_FILE"); fi
    printf '{"ok":true,"result":{"issue":{"identifier":"%s","labels":%s,"state":{"name":"In Progress"}}}}\n' "$3" "$labels" || exit 1
    exit 0;;
esac
exit 99
EOS
cat > "$T/stub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
if [ "$1" = api ] && [ "$2" = graphql ]; then
  echo '{"data":{"project":{"mergeRequest":{"headPipeline":{"failureReason":null}}}}}'; exit 0
fi
case "$*" in
  "api projects/acme%2Fgl-app/merge_requests?per_page=100&state=opened --hostname gitlab.example.com --paginate --output ndjson")
    printf '%s\n' "${STUB_GL_LIST_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fgl-app/merge_requests?per_page=100&state=opened --hostname gitlab.example.com")
    printf '%s\n' "${STUB_GL_LIST_TRUNC_JSON:-[]}"; exit 0;;
  "api projects/acme%2Fgl-app/merge_requests/5 --hostname gitlab.example.com")
    echo '{"sha":"abc123","head_pipeline":{"id":900,"sha":"abc123","status":"'"${STUB_GL_PSTATUS:-success}"'"}}'; exit 0;;
  "api projects/acme%2Fgl-app/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    if [ "${STUB_GL_JOBS_FAIL:-0}" = 1 ]; then echo "glab: simulated jobs read failure" >&2; exit 1; fi
    printf '%s\n' "${STUB_GL_JOBS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fgl-app/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    exit 0;;
  "api projects/acme%2Fgl-app/merge_requests/5/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    disc=${STUB_GL_DISC_JSON:-}; [ -n "$disc" ] || disc='[{"id":"d1","notes":[{"resolvable":true,"resolved":true}]}]'; printf '%s\n' "$disc" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fgl-app --hostname gitlab.example.com")
    echo '{"builds_access_level":"'"${STUB_GL_BUILDS_ACCESS:-enabled}"'"}'; exit 0;;
esac
echo "unexpected glab $*" >&2; exit 99
EOS
chmod +x "$T/stub/"*
git_init_fast "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true' "$P" > "$T/policy.base" && cp "$T/policy.base" "$P"
ago() { jq -nr --argjson s "$1" '((now - $s) | floor | todate)'; }
defaults() {
  cp "$T/policy.base" "$P"
  rm -rf "$SF/state/claims/test-app" "$SF/state/claims/zrepo"; mkdir -p "$SF/state/claims/test-app"
  rm -f "$T"/checks-*.json "$T"/checks-*.fail
  rm -f "$SF/logs/factory.jsonl" "$SF/state/score-failures-reported.json"
  unset STUB_LIST_FAIL STUB_CHECKS_FAIL STUB_LABELS_FAIL STUB_WHOAMI_FAIL STUB_COMMENTS_FAIL STUB_THREADS_FAIL STUB_ACTIVITY_FAIL STUB_PUSHED_FAIL STUB_STATE_FAIL STUB_WORKER_DOWN STUB_WORKER_RC STUB_WORKER_JSON STUB_WORKER_SHOW_FAIL_IDS STUB_PUSHED_AT STUB_HEAD_FAIL STUB_REVIEWS_FAIL STUB_LATEST_REVIEWS_JSON STUB_LINEAR_FAIL STUB_LINEAR_LABELS_JSON STUB_LINEAR_RAW STUB_PR_5_LABELS_JSON STUB_PR_6_LABELS_JSON STUB_PR_LIST_BY_REPO STUB_BOT_CHATS_JSON
  rm -f "$STUB_LINEAR_LABELS_FILE" "$T"/worker-*.json
  export STUB_PR_LIST_JSON='[]' STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_THREADS=0
  STUB_PUSHED_AT="$(ago 600)"; export STUB_HEAD_SHA=abc123 STUB_PUSHED_AT
  export STUB_STATE=open STUB_LABELS_JSON='[]' STUB_WHOAMI=owner STUB_COMMENTS_JSON='[]'
}
set_policy() { jq "$1" "$P" > "$T/p" && mv "$T/p" "$P"; }
open_prs() { export STUB_PR_LIST_JSON="$1"; }
claim() { # KEY JSON
  mkdir -p "$SF/state/claims/test-app/$1"
  printf '%s\n' "$2" > "$SF/state/claims/test-app/$1/state.json"
}
claim_record() { # KEY STAGE
  claim "$1" '{"issue":"'"$1"'","repo":"acme/test-app","stage":"'"$2"'"}'
}
claims_reset() { rm -rf "$SF/state/claims/test-app" "$SF/state/claims/zrepo"; }
factory_pr() { # [LABELS_JSON] [MERGEABLE]
  printf '[{"number":7,"headBranch":"factory/ENG-1","labels":%s,"mergeable":"%s"}]\n' "${1:-[]}" "${2:-clean}"
}
healthy() { # green, clean, thread free, recent head and a claim directory that is not active
  defaults; claims_reset; claim_record ENG-1 "done"
  STUB_PR_LIST_JSON=$(factory_pr '[]' clean)
}
now() { date -u +%FT%TZ; }
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-health.sh" > "$T/out" 2> "$T/err" || rc=$?; wake_shape; }
# DEV-816: an exit 0 must print one wake reason on stdout, and any other exit must print nothing there.
WAKES=0; WAKE_BAD=""
wake_shape() {
  if [ "$rc" = 0 ]; then
    WAKES=$((WAKES+1))
    if [ "$(grep -c . "$T/out")" != 1 ]; then WAKE_BAD="$WAKE_BAD [exit 0 without exactly one reason line, run $WAKES]"; fi
  elif [ -s "$T/out" ]; then WAKE_BAD="$WAKE_BAD [exit $rc printed on stdout: $(head -n 1 "$T/out")]"; fi
}

defaults
run
ok "quiet factory with nothing to do exits 1 silently" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; set_policy '.watch.enabled=true'
run
ok "quiet factory with watching on exits 1 without waking on the watch label setup line" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

echo "--- scoring failures wake the precheck once"
defaults
printf '%s\n' '{"time":"2026-12-21T10:00:00Z","project":"Test App","issue":null,"stage":"score","result":"FAILED: judge vendor/x is not in policy scoring.judgeModels for scope-adherence","event":"score_failed","pr":57,"scorer":"scope-adherence","reason":"judge vendor/x is not in policy scoring.judgeModels for scope-adherence"}' > "$SF/logs/factory.jsonl"
run
ok "an otherwise quiet factory with one new score_failed event exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"
"$SF/bin/score-failures.sh" > "$T/report.out" 2>&1
ok "the reporter records the failure and names the pull request and reason" "grep -q 'PR #57' '$T/report.out' && grep -q 'not in policy scoring.judgeModels' '$T/report.out' && [ -f '$SF/state/score-failures-reported.json' ]"
run
ok "after the report the same quiet factory exits 1 with an empty stderr" "[ $rc = 1 ] && [ ! -s '$T/err' ]"
defaults
mkdir -p "$SF/state/score-failures-reported.json"
run
ok "an unreadable score-failures state file makes the precheck exit 2 with a PRECHECK ERROR line" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'score-failures.sh --pending failed' '$T/err'"
rmdir "$SF/state/score-failures-reported.json"

defaults
open_prs '[{"number":3,"headBranch":"feature/human","mergeable":"conflict"}]'
run
ok "only a non-factory open pull request exits 1 and makes no cr_checks call" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-4.json"
run
ok "green conflict-free factory pull request with no unresolved thread exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'statusCheckRollup' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-4.json"
run
ok "a failing check on a factory pull request exits 0" "[ $rc = 0 ] && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"conflict"}]'
run
ok "a conflicting factory pull request exits 0 without reading checks" "[ $rc = 0 ] && grep -q 'pr list' '$STUB_LOG' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_THREADS=1
ok "an unresolved thread on a factory pull request exits 0" "[ $rc = 0 ] && grep -q 'graphql' '$STUB_LOG'"

defaults; claim_record ENG-4 "fix"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-4.json"
run
ok "DEV-658 (F2b): a failing check on a stage fix pull request still wakes the sweep" "[ $rc = 0 ]"

defaults; claim_record ENG-4 "fix"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-4.json"
run
ok "DEV-658 (F2d): a green stage fix pull request with no other blocker wakes the sweep" "[ $rc = 0 ]"

defaults; claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"fix","dispatchId":"disp-1","dispatchStage":"fix","leadPending":"disp-1","stageStartedAt":"'"$(ago 60)"'","updatedAt":"'"$(ago 60)"'"}'
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"conflict"}]'
run
ok "F20: a script-started worker waiting for its handoff skips its pull request blockers and stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"fix","dispatchId":"disp-live","dispatchStage":"fix","stageStartedAt":"'"$(ago 60)"'","updatedAt":"'"$(ago 60)"'"}'
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_THREADS=1 STUB_WORKER_JSON='{"ok":true,"result":{"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running"}}}}'
ok "F20: a live fix worker skips its pull request blockers and stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-live' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"fix","dispatchId":"disp-done","dispatchStage":"fix","stageStartedAt":"'"$(ago 60)"'","updatedAt":"'"$(ago 60)"'"}'
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_THREADS=1 STUB_WORKER_JSON='{"ok":true,"result":{"worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}}}}'
ok "F20: a settled fix worker still reports the unresolved thread and wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'pr-threads 4 acme/test-app' '$T/out'"

defaults; claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"fix","dispatchId":"disp-old","dispatchStage":"fix","stageStartedAt":"'"$(ago 60)"'","updatedAt":"'"$(ago 60)"'"}'
printf '%s\n' '{"ok":true,"result":{"worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}},"handedOnTo":"disp-new"}}' > "$T/worker-disp-old.json"
printf '%s\n' '{"ok":true,"result":{"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running"}}}}' > "$T/worker-disp-new.json"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_THREADS=1
ok "F20: a settled fix worker whose successor is still live stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-old' '$STUB_LOG' && grep -q 'worker-show --dispatch disp-new' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"

defaults
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"fix","dispatchId":"disp-1","dispatchStage":"fix","leadPending":"disp-1","stageStartedAt":"'"$(ago 60)"'","updatedAt":"'"$(ago 60)"'"}'
claim ENG-2 '{"issue":"ENG-2","repo":"acme/test-app","stage":"done"}'
open_prs '[{"number":5,"headBranch":"factory/ENG-1","labels":[],"mergeable":"clean"},{"number":6,"headBranch":"factory/ENG-2","labels":[],"mergeable":"clean"}]'
run STUB_THREADS=1
ok "F20: an in-flight claim on the first pull request does not hide a later pull request blocker" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'pr-threads 6 acme/test-app' '$T/out' && ! grep -q 'pr-threads 5' '$T/out'"

defaults; claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"fix","ownerAskedAt":"2020-01-01T00:00:00Z"}'
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-4.json"
run
ok "DEV-658 (F9): a green stage fix pull request already with the owner (ownerAskedAt set, ticket still needs-human) stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claim_record ENG-4 "review"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-4.json"
run
ok "a green stage review pull request with no blocker is quiet (the new wake is stage fix only)" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

# A stale claim makes the real watchdog --dry print WOULD release.
defaults
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run
ok "a stale claim that makes watchdog --dry print WOULD release exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A stale claim whose worker chain cannot be read is a normal kept claim until the hard cap: its
# dry run exits 0 and logs its line, and the health precheck does not wake for it before the cap.
defaults
claim ENG-18 '{"issue":"ENG-18","repo":"acme/test-app","stage":"dev","dispatchId":"disp-down","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
cp "$SF/state/claims/test-app/ENG-18/state.json" "$T/eng-18-before.json"
run STUB_WORKER_RC=1
ok "a stale claim whose worker chain cannot be read does not wake the health precheck before the hard cap" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker disp-down chain could not be read (failed read, loop or hop cap), not released' '$SF/logs/factory.jsonl' && cmp -s '$T/eng-18-before.json' '$SF/state/claims/test-app/ENG-18/state.json'"
env STUB_WORKER_RC=1 GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd-unreadable" 2>&1; rc_wd=$?
ok "the real sweep keeps the unreadable chain claim unchanged before the hard cap" "[ $rc_wd = 0 ] && grep -q 'ok ENG-18: stage dev idle [0-9]*m but the worker chain for disp-down could not be read, not released' '$T/wd-unreadable' && jq -e '.stage==\"dev\" and (has(\"workerProbeFails\") | not)' '$SF/state/claims/test-app/ENG-18/state.json' >/dev/null"

# An unreadable chain next to a claim that needs a resume still lets the health precheck wake for
# the second claim, and the unreadable claim stays unchanged.
defaults
claim ENG-18 '{"issue":"ENG-18","repo":"acme/test-app","stage":"dev","dispatchId":"disp-down","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
claim ENG-30 '{"issue":"ENG-30","repo":"acme/test-app","stage":"dev","dispatchId":"disp-resume","stageStartedAt":"'"$(ago 600)"'","updatedAt":"'"$(ago 600)"'"}'
cp "$SF/state/claims/test-app/ENG-18/state.json" "$T/eng-18-before-resume.json"
cp "$SF/state/claims/test-app/ENG-30/state.json" "$T/eng-30-before-resume.json"
run STUB_WORKER_SHOW_FAIL_IDS="disp-down" STUB_WORKER_JSON='{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"},"liveness":{"verdict":"exited"}}}}'
ok "an unreadable chain next to a claim that needs a resume still wakes the health precheck" "[ $rc = 0 ] && [ ! -s '$T/err' ] && cmp -s '$T/eng-18-before-resume.json' '$SF/state/claims/test-app/ENG-18/state.json' && cmp -s '$T/eng-30-before-resume.json' '$SF/state/claims/test-app/ENG-30/state.json'"

# An unreadable chain next to a pull request with failing checks still lets the health precheck wake
# for the pull request.
defaults
claim ENG-18 '{"issue":"ENG-18","repo":"acme/test-app","stage":"dev","dispatchId":"disp-down","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
claim ENG-4 '{"issue":"ENG-4","repo":"acme/test-app","stage":"done"}'
cp "$SF/state/claims/test-app/ENG-18/state.json" "$T/eng-18-before-pr.json"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-4.json"
run STUB_WORKER_SHOW_FAIL_IDS="disp-down"
ok "an unreadable chain next to a pull request with failing checks still wakes the health precheck" "[ $rc = 0 ] && [ ! -s '$T/err' ] && cmp -s '$T/eng-18-before-pr.json' '$SF/state/claims/test-app/ENG-18/state.json'"

# Past the hard cap the unreadable chain claim is released, so the health precheck wakes.
defaults
claim ENG-18 '{"issue":"ENG-18","repo":"acme/test-app","stage":"dev","dispatchId":"disp-down","stageStartedAt":"'"$(ago 11400)"'","updatedAt":"'"$(ago 11400)"'"}'
run STUB_WORKER_RC=1
ok "a stale claim whose worker chain cannot be read wakes the health sweep past the hard cap" "[ $rc = 0 ] && [ ! -s '$T/err' ] && jq -e 'has(\"workerProbeFails\") | not' '$SF/state/claims/test-app/ENG-18/state.json' >/dev/null"
env STUB_WORKER_RC=1 GH_TRY_FAST=1 "$SF/bin/watchdog.sh" --dry > "$T/wd-unreadable-cap-dry" 2>&1
ok "past the hard cap the dry sweep would release the unreadable chain claim with the cap reason" "grep -q 'WOULD release ENG-18: stage dev idle [0-9]*m (limit 45m; stage dev worker chain for disp-down could not be read, ran [0-9]*m, past the 180m hard cap; check for a running worker)' '$T/wd-unreadable-cap-dry'"

# A readable reply whose liveness is unknown keeps the one-sweep retry and still wakes the health
# sweep on both the retry and the release sweep.
defaults
claim ENG-21 '{"issue":"ENG-21","repo":"acme/test-app","stage":"dev","dispatchId":"disp-unknown-json","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
WUNKNOWN=$(jq -nc '{ok:true,result:{stage:"running",dispatch:{status:"dispatched"},worker:{state:"running",stage:"running"},projection:{stage:{detail:"running",activity:"working"},liveness:{verdict:"unknown"}}}}')
run STUB_WORKER_JSON="$WUNKNOWN"
ok "a readable unknown-liveness reply wakes the health sweep on the retry dry run" "[ $rc = 0 ] && [ ! -s '$T/err' ] && jq -e 'has(\"workerProbeFails\") | not' '$SF/state/claims/test-app/ENG-21/state.json' >/dev/null"
env STUB_WORKER_JSON="$WUNKNOWN" GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd-unknown-1" 2>&1; rc_wd=$?
ok "the real sweep records one worker probe failure and keeps the claim" "[ $rc_wd = 0 ] && grep -q 'skip ENG-21: stage dev idle [0-9]*m but worker disp-unknown-json status could not be read, not released' '$T/wd-unknown-1' && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$SF/state/claims/test-app/ENG-21/state.json' >/dev/null"
run STUB_WORKER_JSON="$WUNKNOWN"
ok "the next health sweep wakes again to release the claim" "[ $rc = 0 ] && [ ! -s '$T/err' ]"
env STUB_WORKER_JSON="$WUNKNOWN" GH_TRY_FAST=1 "$SF/bin/watchdog.sh" --dry > "$T/wd-unknown-dry" 2>&1
ok "the next sweep would release the unknown-liveness claim with its probe reason" "grep -q 'WOULD release ENG-21: stage dev idle [0-9]*m (limit 45m; worker disp-unknown-json status could not be read)' '$T/wd-unknown-dry'"
env STUB_WORKER_JSON="$WUNKNOWN" GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd-unknown-2" 2>&1; rc_wd=$?
ok "the real release sweep releases the unknown-liveness claim with needs-human" "[ $rc_wd = 0 ] && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/ENG-21/state.json' >/dev/null && grep -q 'needs-human' '$STUB_LOG'"

# A stale worker probe failure that a healthy dry probe would clear wakes the health sweep, read only.
defaults
claim ENG-19 '{"issue":"ENG-19","repo":"acme/test-app","stage":"dev","dispatchId":"disp-live","workerProbeFails":1,"stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
WJSON=$(jq -nc --argjson o "$(( ($(date -u +%s) - 120) * 1000 ))" \
  '{ok:true,result:{stage:"running",activity:"working",projection:{liveness:{verdict:"live"},stage:{activity:"working"},evidence:{lastObservedAt:$o}}}}')
run STUB_WORKER_JSON="$WJSON"
ok "a stale worker probe failure that a healthy dry probe would clear wakes the health sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$SF/state/claims/test-app/ENG-19/state.json' >/dev/null"

# A stale worker probe failure skipped by a fresh push wakes the health sweep read only, and stops once cleared.
defaults
claim ENG-20 '{"issue":"ENG-20","repo":"acme/test-app","stage":"qa","prNumber":5,"dispatchId":"disp-1","workerProbeFails":1,"stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
run
ok "a stale worker probe failure skipped by a fresh push wakes the health sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && jq -e '.workerProbeFails==1 and .stage==\"qa\"' '$SF/state/claims/test-app/ENG-20/state.json' >/dev/null"
env GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd-skip" 2>&1; rc_wd=$?
ok "the real sweep clears the stale probe failure on the fresh push" "[ $rc_wd = 0 ] && jq -e '(.workerProbeFails // 0) == 0 and .stage==\"qa\"' '$SF/state/claims/test-app/ENG-20/state.json' >/dev/null"
run
ok "once the stale probe failure is cleared the health sweep goes quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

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

defaults; set_policy '.watch.enabled=true | .merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'; awaiting_claim
run STUB_LABELS_JSON='["merge-approved"]'
ok "watching on does not hide a real approval signal from the health precheck" "[ $rc = 0 ] && grep -q 'labels' '$STUB_LOG'"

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

# F33: collect mode keeps every WOULD line one dry run prints, not only the first.
defaults
cp "$SF/bin/watchdog.sh" "$T/watchdog.real"
printf '#!/bin/bash\necho "WOULD keep ENG-1: stage dev is still running"\necho "WOULD release ENG-2: stage dev idle"\nexit 0\n' > "$SF/bin/watchdog.sh"; chmod +x "$SF/bin/watchdog.sh"
# shellcheck disable=SC2034 # read by the eval'd ok() assertion
out=$(PRECHECK_HEALTH_COLLECT=1 "$SF/precheck-health.sh" 2> "$T/err"); rc=$?
mv "$T/watchdog.real" "$SF/bin/watchdog.sh"
ok "F33: collect mode reports every WOULD line from one dry run" "[ $rc = 0 ] && [ ! -s '$T/err' ] && [ \$(printf '%s\n' \"\$out\" | grep -c '^dry-run watchdog WOULD ') = 2 ] && printf '%s\n' \"\$out\" | grep -q 'dry-run watchdog WOULD keep ENG-1' && printf '%s\n' \"\$out\" | grep -q 'dry-run watchdog WOULD release ENG-2'"

defaults
cp "$SF/bin/approvals.sh" "$T/approvals.real"
printf '#!/bin/bash\necho "simulated approvals failure" >&2\nexit 1\n' > "$SF/bin/approvals.sh"; chmod +x "$SF/bin/approvals.sh"
run
mv "$T/approvals.real" "$SF/bin/approvals.sh"
ok "a dry run exiting nonzero exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated approvals failure' '$T/err'"

defaults
cp "$SF/bin/watchdog.sh" "$T/watchdog.real"
printf '#!/bin/bash\necho "first dry run failure line" >&2\necho "second dry run failure line" >&2\nexit 1\n' > "$SF/bin/watchdog.sh"; chmod +x "$SF/bin/watchdog.sh"
run
mv "$T/watchdog.real" "$SF/bin/watchdog.sh"
ok "F35: a dry run failure with several output lines is flattened into one PRECHECK ERROR line" "[ $rc = 2 ] && [ \$(wc -l < '$T/err' | tr -d ' ') = 1 ] && grep -q 'first dry run failure line' '$T/err' && grep -q 'second dry run failure line' '$T/err'"

defaults
cp "$SF/bin/release-holds.sh" "$T/release-holds.real"
printf '#!/bin/bash\necho "WOULD release ENG-9: PR 19 settled (resume stage dev)"\nexit 0\n' > "$SF/bin/release-holds.sh"; chmod +x "$SF/bin/release-holds.sh"
run
mv "$T/release-holds.real" "$SF/bin/release-holds.sh"
ok "a settled hold from release-holds --dry wakes the health precheck" "[ $rc = 0 ]"

defaults
cp "$SF/bin/release-holds.sh" "$T/release-holds.real"
printf '#!/bin/bash\necho "simulated release-holds failure" >&2\nexit 1\n' > "$SF/bin/release-holds.sh"; chmod +x "$SF/bin/release-holds.sh"
run
mv "$T/release-holds.real" "$SF/bin/release-holds.sh"
ok "release-holds --dry exiting nonzero exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated release-holds failure' '$T/err'"

defaults
run STUB_LIST_FAIL=1
ok "a failed pull request list exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated pull request list failure' '$T/err'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_CHECKS_FAIL=1
ok "a failed checks read exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated checks read failure' '$T/err'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
run STUB_THREADS_FAIL=1
ok "a failed unresolved threads read exits 2 with the forge message" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated threads read failure' '$T/err'"

defaults
printf '{ not json\n' > "$P"
run
ok "invalid policy JSON exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'not valid JSON' '$T/err'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"clean"}]'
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

defaults; set_policy '.merge.allowBotMerge=false | .repositories["Test App"].allowBotMerge=false'; awaiting_claim
run GH_TRY_FAST=1 STUB_STATE_FAIL=1
ok "unreadable PR state for an awaiting-approval claim exits 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated state read failure' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=false | .repositories["Test App"].allowBotMerge=false'
n=$(now)
claim ENG-13 '{"issue":"ENG-13","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z","awaitingDiffSha":"deadbeefdeadbeef","awaitingHead":"abc123","stageStartedAt":"'"$n"'","updatedAt":"'"$n"'"}'
run GH_TRY_FAST=1 STUB_LABELS_FAIL=1
ok "unreadable labels in the approval-cleanup dry run of an awaiting claim exit 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated labels read failure' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=false | .repositories["Test App"].allowBotMerge=false'
n=$(now)
claim ENG-14 '{"issue":"ENG-14","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z","awaitingDiffSha":"deadbeefdeadbeef","awaitingHead":"abc123","stageStartedAt":"'"$n"'","updatedAt":"'"$n"'"}'
run GH_TRY_FAST=1 STUB_LABELS_JSON='["merge-approved"]' STUB_HEAD_FAIL=1
ok "unreadable PR head in the approval-cleanup dry run of an awaiting claim exits 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated head read failure' '$T/err'"

defaults; set_policy '.merge.allowBotMerge=false | .repositories["Test App"].allowBotMerge=false'
n=$(now)
claim ENG-15 '{"issue":"ENG-15","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"reviewApproved":true,"awaitingSince":"2025-01-01T00:00:00Z","stageStartedAt":"'"$n"'","updatedAt":"'"$n"'"}'
run GH_TRY_FAST=1 STUB_HEAD_FAIL=1
ok "unreadable PR head in the review-void dry check exits 2 instead of a quiet 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'simulated head read failure' '$T/err'"

defaults
claim ENG-8 '{"issue":"ENG-8","repo":"acme/test-app","stage":"dev","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run GH_TRY_FAST=1 STUB_LIST_FAIL=1
ok "a failed open PR list read while checking a stale claim exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'open PR list for factory/ENG-8 could not be read' '$T/err'"

defaults
claim ENG-9 '{"issue":"ENG-9","repo":"acme/test-app","stage":"qa","prNumber":5,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run GH_TRY_FAST=1 STUB_CHECKS_FAIL=1
ok "a failed checks read while checking a stale claim exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'PR 5 checks could not be read' '$T/err'"

defaults
claim ENG-10 '{"issue":"ENG-10","repo":"acme/test-app","stage":"qa","prNumber":5,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run GH_TRY_FAST=1 STUB_HEAD_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]'
ok "a failed PR head read while waiting on pending checks exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'PR 5 head could not be read' '$T/err'"

defaults
claim ENG-11 '{"issue":"ENG-11","repo":"acme/test-app","stage":"ci-wait","prNumber":5,"stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
run GH_TRY_FAST=1 STUB_LIST_FAIL=1
ok "a failed PR list read in recover for a ci-wait claim exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err' && grep -q 'cannot read pull requests for factory/ENG-11' '$T/err'"

defaults
claim ENG-12 '{"issue":"ENG-12","repo":"acme/test-app","stage":"qa","heartbeatAt":"'"$(now)"'","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
rc_rec=0
env GH_TRY_FAST=1 STUB_LIST_FAIL=1 "$SF/bin/recover.sh" --dry > "$T/rec.out" 2>&1 || rc_rec=$?
ok "a failed open PR list read in recover while checking a stale claim exits 2" "[ $rc_rec = 2 ] && grep -q 'open PR list for factory/ENG-12 could not be read' '$T/rec.out'"

defaults; claim_record ENG-31 "done"
jq -n '[range(1;31) | {number:.,headBranch:"feature/human",labels:[],mergeable:"conflict"}] + [{number:31,headBranch:"factory/ENG-31",labels:[],mergeable:"conflict"}]' > "$T/open.json"
open_prs "$(cat "$T/open.json")"
run
ok "a conflicting factory pull request beyond the default 30 is still found" "[ $rc = 0 ] && grep -q -- '--limit' '$STUB_LOG'"

defaults
open_prs "$(jq -cn '[range(1;101) | {number:.,headBranch:"dependabot/npm_and_yarn/x",labels:[],mergeable:"clean"}]')"
run
ok "a github pull request list that reaches the 100 item cap wakes the sweep conservatively" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults
claim ENG-6 '{"issue":"ENG-6","repo":"acme/test-app","stage":"qa","prNumber":5,"dispatchId":"disp-live","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
printf '[{"name":"build","state":"pending"}]\n' > "$T/checks-5.json"
run GH_TRY_FAST=1 STUB_PUSHED_AT=
ok "pending checks with no readable push time and no recorded timer wake health" "[ $rc = 0 ] && jq -e '(has(\"ciWaitStartedAt\") | not)' '$SF/state/claims/test-app/ENG-6/state.json' >/dev/null"
env GH_TRY_FAST=1 "$SF/bin/watchdog.sh" > "$T/wd" 2>&1
ok "the real watchdog records the fallback CI timer" "jq -e '.ciWaitStartedAt != null' '$SF/state/claims/test-app/ENG-6/state.json' >/dev/null"
run GH_TRY_FAST=1 STUB_PUSHED_AT=
ok "once the timer is recorded pending checks are quiet again" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults
claim ENG-7 '{"issue":"ENG-7","repo":"acme/test-app","stage":"qa","prNumber":5,"dispatchId":"disp-live","ciWaitStartedAt":"2020-01-01T00:00:00Z","ciWaitHead":"deadbeef","stageStartedAt":"'"$(ago 7200)"'","updatedAt":"'"$(ago 7200)"'"}'
printf '[{"name":"build","state":"pending"}]\n' > "$T/checks-5.json"
run GH_TRY_FAST=1 STUB_HEAD_SHA=abc123 STUB_PUSHED_AT=
ok "pending checks with a timer from an older head wake health" "[ $rc = 0 ] && jq -e '.ciWaitHead==\"deadbeef\"' '$SF/state/claims/test-app/ENG-7/state.json' >/dev/null"
env GH_TRY_FAST=1 STUB_HEAD_SHA=abc123 "$SF/bin/watchdog.sh" > "$T/wd2" 2>&1
ok "the real watchdog resets the timer for the current head" "jq -e '.ciWaitHead==\"abc123\"' '$SF/state/claims/test-app/ENG-7/state.json' >/dev/null"
run GH_TRY_FAST=1 STUB_HEAD_SHA=abc123 STUB_PUSHED_AT=
ok "once the timer is tied to the current head pending checks are quiet again" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
run
ok "no open pull request exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
run STUB_PR_LIST_JSON='[{"number":1,"headBranch":"dependabot/npm_and_yarn/x","labels":[],"mergeable":"clean"},{"number":2,"headBranch":"owner/fix","labels":[],"mergeable":"clean"}]'
ok "only non-factory branches exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run
ok "green clean factory pull request with its claim directory exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["needs-human"]')"
ok "factory pull request labelled needs-human exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["security"]')"
ok "factory pull request labelled security exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

# A factory-released claim carrying the factory release marker makes a needs-human pull request label factory-added,
# so a fixable blocker wakes the sweep. The owner hold gates keep precedence, security stays ignored, and a
# needs-human pull request with no claim directory stays skipped rather than orphaned.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "marker with a needs-human label and an unresolved thread exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' conflict)"
run
ok "marker with a needs-human label and a conflict exits 0 without reading checks" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

# A factory-parked needs-human pull request wakes only for blockers bin/remediate.sh acts on: being behind main,
# an unknown merge state or failing CI alone stay quiet, while an unresolved thread behind main still wakes, and a
# pending factory label removal still wakes whatever the blocker state.
for mstate in behind unknown; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
  open_prs "$(factory_pr '["needs-human"]' "$mstate")"
  run
  ok "marker with a needs-human label and mergeable $mstate alone exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"
done

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]'
ok "marker with a needs-human label and failing CI alone exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' behind)"
run STUB_THREADS=1
ok "marker with a needs-human label, behind main and an unresolved thread exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]'
ok "a pending pull request label removal still wakes the sweep on a failing check" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","onHold":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "marker with a needs-human label and onHold exits 1 (owner hold wins)" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "marker with a needs-human label and ownerAskedAt exits 1 (owner hold wins)" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["security"]' clean)"
run STUB_THREADS=1
ok "security with a factory marker still exits 1 and reads no checks" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_PUSHED_AT="$(ago 10800)"
ok "a factory-parked needs-human pull request with no blocker and an old head exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "needs-human pull request with no claim directory exits 1 and is not read as orphaned" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

# A pending factory label removal wakes the sweep even when the pull request is green, clean and thread free, and
# works whatever the claim stage; an owner hold still keeps precedence.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending Linear label removal wakes the sweep on a green pull request" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
  open_prs "$(factory_pr '[]' clean)"
  run STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a $state ticket with a pending label removal stays quiet on an open pull request" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"
done

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7,"stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending pull request label removal wakes the sweep even at a pipeline-owned stage" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released"}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a green release pull request with no pending label removal exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","onHold":true,"factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending label removal does not override an owner hold" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending pull request label removal with a needs-human label wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# bin/remediate.sh keeps retrying a pending pull request label removal after an owner ask, so the precheck wakes for
# it even with ownerAskedAt set, with or without a needs-human label on the pull request. onHold and an unanswered
# owner question still keep precedence, and a pending record for another pull request does not vouch for this one.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskedAt":"2020-01-01T00:00:00Z","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending pull request label removal wakes the sweep after an owner ask" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskedAt":"2020-01-01T00:00:00Z","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending pull request label removal with a needs-human label wakes the sweep after an owner ask" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","onHold":true,"factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending pull request label removal does not override an owner hold" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","heldQuestions":["Which billing plan should apply?"],"factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending pull request label removal with an unanswered owner question does not wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskedAt":"2020-01-01T00:00:00Z","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5}'
open_prs "$(factory_pr '[]' clean)"
run STUB_LINEAR_LABELS_JSON='[{"name":"needs-human"}]'
ok "a pending pull request label removal for another pull request does not wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskedAt":"2020-01-01T00:00:00Z","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending pull request label removal for another pull request does not vouch for a needs-human label" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskedAt":"2020-01-01T00:00:00Z","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '[]' clean)"
run STUB_LINEAR_LABELS_JSON='[{"name":"needs-human"}]'
ok "a pending ticket label removal does not wake after an owner ask" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

# A pending Linear ticket label removal wakes the sweep even when the pull request carries an owner needs-human label
# and no factory release marker, before the pull request label check can skip it.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending ticket label removal wakes the sweep before a needs-human pull request label skip" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"heldQuestions":["Which billing plan should apply?"]}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending label removal with an unanswered owner question does not wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released"}'
mkdir -p "$SF/state/claims/test-app/ENG-1/pending-updates"
printf '%s\n' '{"set":{"factoryLabelRemovalTicketPending":true}}' > "$SF/state/claims/test-app/ENG-1/pending-updates/update-1.json"
open_prs "$(factory_pr '[]' clean)"
run
ok "a journaled pending label removal wakes the sweep when state.json has no record" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released"}'
mkdir -p "$SF/state/claims/test-app/ENG-1/pending-updates"
printf '%s\n' '{"set":{"factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}}' > "$SF/state/claims/test-app/ENG-1/pending-updates/update-1.json"
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a journaled pull request pending label removal is not read as an owner hold" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# An unfinished owner notification keeps the needs-human pull request label gate open so the pending notification
# retry wakes the sweep; owner hold guards still take precedence.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskLabelPending":false,"ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run
ok "a pending owner comment with a needs-human pull request label wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskLabelPending":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run
ok "a pending owner label notification with a needs-human pull request label wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending owner notification wakes without treating the pull request label as factory-added" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"onHold":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run
ok "a pending owner notification with an onHold does not bypass the needs-human pull request label gate" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"heldQuestions":["Which billing plan should apply?"]}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run
ok "a pending owner notification with an unanswered question does not bypass the needs-human pull request label gate" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

# A security-held Linear ticket keeps precedence over a pending factory label removal, matching bin/remediate.sh.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '[]' clean)"
run STUB_LINEAR_LABELS_JSON='[{"name":"security"},{"name":"needs-human"}]'
ok "a security-held Linear ticket does not wake for a pending Linear label removal" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '[]' clean)"
run STUB_LINEAR_LABELS_JSON='[{"name":"security"}]'
ok "a security-held Linear ticket does not wake for a pending pull request label removal" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":7}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_LINEAR_LABELS_JSON='[{"name":"security"}]'
ok "a security-held Linear ticket with a needs-human pull request label stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '[]' clean)"
run STUB_LINEAR_FAIL=1
ok "an unreadable Linear ticket during the pending removal check stays quiet like remediate skipping it" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"

# Factory-parked claims match every hold condition bin/remediate.sh only reports on, while a factory-parked claim
# without a hold still wakes when its pull request has a fixable blocker.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[{"name":"security"},{"name":"needs-human"}]'
ok "a security-held Linear ticket keeps a factory-parked needs-human pull request quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_FAIL=1
ok "an unreadable Linear ticket keeps a factory-parked needs-human pull request quiet instead of exiting 2" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[]'
ok "a factory-parked claim without a hold still wakes for an unresolved thread" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

# A factory-parked claim whose ticket is Done or Canceled stays quiet for a blocker too, like the pending removal path,
# while an open ticket still wakes and an unreadable state keeps the post-PR-108 quiet behaviour.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
  open_prs "$(factory_pr '["needs-human"]' clean)"
  run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a $state ticket keeps a factory-parked needs-human pull request quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"
done
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"In Progress"}}}}'
ok "an In Progress ticket still wakes a factory-parked needs-human pull request on an unresolved thread" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_FAIL=1
ok "an unreadable ticket state keeps a factory-parked needs-human pull request quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

# A factory-parked claim with a stale-review marker also goes through the terminal-state check: a Done or Canceled
# ticket stays quiet even with 0 unresolved threads, while an open ticket still wakes.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","staleReviewPending":true}'
  open_prs "$(factory_pr '["needs-human"]' clean)"
  run STUB_THREADS=0 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a $state ticket keeps a factory-parked needs-human pull request quiet on a stale review" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"
done
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","staleReviewPending":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=0 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"In Progress"}}}}'
ok "an open ticket still wakes a factory-parked needs-human pull request on a stale review" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"

# factory_parked_held's own notify_pending check also needs the terminal-state gate: a Done or Canceled ticket must
# not wake the sweep for a pending owner notification parked behind a real blocker either. A security-held ticket
# still wakes because bin/remediate.sh retries the notification regardless of a security label.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
  open_prs "$(factory_pr '[]' clean)"
  run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a $state ticket keeps a factory-parked claim with a pending owner notification quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"
done
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
open_prs "$(factory_pr '[]' clean)"
run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[{"name":"security"}]'
ok "a security-held ticket still wakes a factory-parked claim for a pending owner notification" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A pending Linear ticket label removal wakes the sweep before a needs-human pull request label check skips the pull
# request, while owner hold gates and a Done ticket keep it quiet.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending ticket label removal wakes the sweep on a needs-human pull request without the factory marker" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && ! grep -q 'graphql' '$STUB_LOG'"
ok "the precheck removes no label and starts no worker for the pending ticket label removal" "! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q 'worker-start' '$STUB_LOG'"
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending ticket label removal with ownerAskedAt stays quiet on a needs-human pull request" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"onHold":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1
ok "a pending ticket label removal with onHold stays quiet on a needs-human pull request" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"Done"}}}}'
ok "a pending ticket label removal with a Done ticket stays quiet on a needs-human pull request" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"

# A pending owner notification still wakes the sweep when a pending ticket label removal record exists too, on a
# needs-human pull request whose ticket is unreadable or security-held, because bin/remediate.sh still retries the
# notification for those. A Done ticket stays quiet instead: bin/remediate.sh's finished-ticket report runs before
# it ever reaches the ask_owner retry, and the pending ticket label removal falls through to the same Done gate the
# removal retry already has.
for tcase in unreadable security; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
  open_prs "$(factory_pr '["needs-human"]' clean)"
  case "$tcase" in
    unreadable) run STUB_THREADS=1 STUB_LINEAR_FAIL=1;;
    security) run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[{"name":"security"}]';;
  esac
  ok "a pending owner notification with a pending ticket label removal still wakes on a needs-human $tcase ticket" "[ $rc = 0 ] && [ ! -s '$T/err' ]"
done
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"ownerAskCommentPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
  open_prs "$(factory_pr '["needs-human"]' clean)"
  run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a pending owner notification with a pending ticket label removal stays quiet on a needs-human $state ticket" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"
done

# bin/remediate.sh's finished-ticket report runs before it ever reaches the ask_owner retry, so a pending owner
# label notification with a pending ticket label removal stays quiet on a Done or Canceled ticket too.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalTicketPending":true,"ownerAskLabelPending":true,"ownerAskBlocker":"1 unresolved review thread(s)"}'
  open_prs "$(factory_pr '["needs-human"]' clean)"
  run STUB_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a pending owner label notification with a pending ticket label removal stays quiet on a $state ticket" "[ $rc = 1 ] && [ ! -s '$T/err' ]"
done

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5,"factoryLabelRemovalPrs":[5,7]}'
open_prs "$(factory_pr '[]' clean)"
run
ok "a pending pull request label removal set naming this pull request wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A pending pull request removal checks every target in its pending set, not only the primary: a held second
# target keeps the sweep quiet like bin/remediate.sh, while a set whose targets are all clean still wakes.
defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5,"factoryLabelRemovalPrs":[5,6]}'
open_prs '[{"number":5,"headBranch":"factory/ENG-1","labels":[],"mergeable":"clean"}]'
run STUB_PR_5_LABELS_JSON='[]' STUB_PR_6_LABELS_JSON='["security"]'
ok "a security-held second pending removal target keeps the sweep quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 5 -R acme/test-app --json labels' '$STUB_LOG' && grep -q 'pr view 6 -R acme/test-app --json labels' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5,"factoryLabelRemovalPrs":[5,6]}'
open_prs '[{"number":5,"headBranch":"factory/ENG-1","labels":[],"mergeable":"clean"}]'
run STUB_PR_5_LABELS_JSON='[]' STUB_PR_6_LABELS_JSON='[]'
ok "a pending removal set whose targets are all clean still wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'pr view 5 -R acme/test-app --json labels' '$STUB_LOG' && grep -q 'pr view 6 -R acme/test-app --json labels' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress"}'
open_prs "$(factory_pr '["needs-human"]' clean)"
run STUB_PUSHED_AT="$(ago 10800)"
ok "a quiet factory-parked pull request reads no Linear labels" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'orca linear issue' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","onHold":true}'
open_prs "$(factory_pr '[]' clean)"
run STUB_THREADS=1
ok "a factory-parked claim with onHold and no pull request label stays quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG' && ! grep -q 'orca linear issue' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","heldQuestions":["Which billing plan should apply?"]}'
open_prs "$(factory_pr '[]' clean)"
run STUB_THREADS=1
ok "a factory-parked claim with an unanswered owner question and no pull request label stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG' && ! grep -q 'orca linear issue' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '[]' clean)"
run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[{"name":"needs-human"}]'
ok "a factory-parked claim already with the owner and needs-human on the ticket stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG' && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '[]' conflict)"
run STUB_LINEAR_LABELS_JSON='[]'
ok "a handed-back factory-parked claim wakes on a conflict" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '[]' clean)"
run STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_LINEAR_LABELS_JSON='[]'
ok "a handed-back factory-parked claim wakes on a failing check" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","ownerAskedAt":"2020-01-01T00:00:00Z"}'
open_prs "$(factory_pr '[]' clean)"
run STUB_THREADS=1 STUB_LINEAR_LABELS_JSON='[]'
ok "a handed-back factory-parked claim wakes on an unresolved thread" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-1 --json' '$STUB_LOG' && grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5}'
open_prs '[{"number":6,"headBranch":"factory/ENG-1","labels":["needs-human"],"mergeable":"clean"},{"number":5,"headBranch":"factory/ENG-1","labels":["security","needs-human"],"mergeable":"clean"}]'
run STUB_THREADS=1 STUB_LABELS_JSON='["security","needs-human"]'
ok "a security-held pending removal target on another pull request of the same branch stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 5 -R acme/test-app --json labels' '$STUB_LOG' && ! grep -q 'orca linear issue' '$STUB_LOG'"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","factoryReleaseReason":"stage fix made no progress","factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5}'
open_prs '[{"number":6,"headBranch":"factory/ENG-1","labels":["needs-human"],"mergeable":"clean"},{"number":5,"headBranch":"factory/ENG-1","labels":["needs-human"],"mergeable":"clean"}]'
run STUB_THREADS=1 STUB_LABELS_FAIL=1
ok "an unreadable pending removal target stays quiet and leaves the record untouched" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 5 -R acme/test-app --json labels' '$STUB_LOG' && ! grep -q 'orca linear issue' '$STUB_LOG'"

healthy; claims_reset
run
ok "factory pull request with no claim directory exits 0 (orphaned claim)" "[ $rc = 0 ] && [ ! -s '$T/err' ]"
ok "an orphaned pull request decision names the repository and project" "grep -q 'orphan-pr 7 acme/test-app project=Test App' '$T/out'"

healthy; claims_reset
# shellcheck disable=SC2034 # read by the eval'd ok() assertion
out=$(PRECHECK_HEALTH_COLLECT=1 STUB_PR_LIST_JSON='[{"number":7,"headBranch":"factory/ENG-1","labels":[],"mergeable":"clean"},{"number":8,"headBranch":"factory/ENG-2","labels":[],"mergeable":"clean"}]' "$SF/precheck-health.sh" 2> "$T/err"); rc=$?
ok "collect mode reports every orphaned pull request, not only the first" "[ $rc = 0 ] && [ ! -s '$T/err' ] && [ \$(printf '%s\n' \"\$out\" | grep -c '^orphan-pr') = 2 ] && printf '%s\n' \"\$out\" | grep -q 'orphan-pr 7 acme/test-app project=Test App' && printf '%s\n' \"\$out\" | grep -q 'orphan-pr 8 acme/test-app project=Test App'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' conflict)"
ok "mergeable conflict exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"
ok "a conflict decision names the repository and project" "grep -q 'pr-conflict 7 acme/test-app project=Test App' '$T/out'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' behind)"
ok "mergeable behind with healthy checks exits 1 and reads the checks" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' unknown)"
ok "mergeable unknown exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
ok "a failing check exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# DEV-658 PR 153 (F20): judged through checks_by_name, the same per-name, newest-run-wins, checksRe-filtered rule
# bin/remediate.sh now judges stage fix through, so the two scripts agree: a rerun that recovered a failed check
# must not wake the sweep for nothing, and a check that is not required at all must not either.
healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"fail","at":"2020-01-01T00:00:00Z"},{"name":"build","state":"pass","at":"2020-01-02T00:00:00Z"}]'
ok "F20: fail then pass for one name (a rerun recovered) exits 1, agreeing with bin/remediate.sh" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"lint","state":"fail"}]'
ok "F20: a failing check that is not required (does not match checksRe) exits 1, agreeing with bin/remediate.sh" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

# FINDING 1 PR 153: "other" (SKIPPED, NEUTRAL, ACTION_REQUIRED or STALE on GitHub, a manual or skipped job on
# GitLab, or conflicting or unordered runs checks_by_name cannot resolve to one state) is not something a fix
# worker can repair, so only "fail" wakes the sweep, the same read bin/remediate.sh now gives it.
healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"other"}]'
ok "FINDING 1 PR 153: other alone exits 1, agreeing with bin/remediate.sh" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"other"}]'
ok "FINDING 1 PR 153: other beside a pass exits 1, agreeing with bin/remediate.sh" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"other"}]'
ok "FINDING 1 PR 153: other beside a fail still exits 0, agreeing with bin/remediate.sh" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"build","state":"other"}]'
ok "FINDING 1 PR 153: conflicting runs with no failure (resolves to other) exits 1, agreeing with bin/remediate.sh" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"other"}]' STUB_THREADS=1
ok "FINDING 1 PR 153: other beside another blocker (an unresolved thread) still exits 0 for the thread" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'graphql' '$STUB_LOG'"

healthy
run STUB_THREADS=1
ok "one unresolved review thread exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PUSHED_AT="$(ago 10800)"
ok "a head pushed 3 hours ago exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["awaiting-merge-approval"]')" STUB_PUSHED_AT="$(ago 10800)"
ok "an old head labelled awaiting-merge-approval exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
run
ok "a stale claim that watchdog --dry would release exits 0 even with no open pull request" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'pr list' '$STUB_LOG'"

healthy
run STUB_LIST_FAIL=1
ok "failed pull request list read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

healthy
run STUB_CHECKS_FAIL=1
ok "failed checks read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

healthy
run STUB_THREADS_FAIL=1
ok "failed review threads read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

healthy
run STUB_ACTIVITY_FAIL=1
ok "failed head push time read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

healthy
run STUB_PUSHED_AT=""
ok "a head with no readable push activity wakes conservatively instead of exiting 2" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A standing CHANGES_REQUESTED review from someone other than the factory account must wake the sweep for a claim
# past the pull-request stages, even with passing checks, no unresolved threads and the awaiting label present.
defaults; claim_record ENG-20 "released"
open_prs '[{"number":20,"headBranch":"factory/ENG-20","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-20.json"
run STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]'
ok "a standing changes-requested review from another login wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'pulls/20/reviews' '$STUB_LOG'"

defaults; claim_record ENG-21 "released"
open_prs '[{"number":21,"headBranch":"factory/ENG-21","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-21.json"
run STUB_LATEST_REVIEWS_JSON='[{"login":"owner","state":"CHANGES_REQUESTED"}]'
ok "a changes-requested review from the factory account itself does not wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

TOKEN=$(jq -cn '{login:"alice",state:"CHANGES_REQUESTED",at:"2026-01-01T00:00:00Z",id:""}' | shasum -a 256 | cut -c1-16)
defaults; claims_reset
claim ENG-22 '{"issue":"ENG-22","repo":"acme/test-app","stage":"released","handledChangesRequested":"'"$TOKEN"'","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":22,"headBranch":"factory/ENG-22","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-22.json"
run STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]'
ok "a changes-requested review already recorded as handled does not re-wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-23 '{"issue":"ENG-23","repo":"acme/test-app","stage":"released","staleReviewPending":true,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":23,"headBranch":"factory/ENG-23","labels":["awaiting-merge-approval"],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-23.json"
run STUB_PUSHED_AT="$(ago 10800)"
ok "a pending stale-review marker wakes the sweep even behind the awaiting-merge-approval label" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A ticket already with the owner (ownerAskedAt set) must not wake forever on a leftover stale-review marker: the
# onHold/ownerAskedAt checks run before staleReviewPending is read.
defaults; claims_reset
claim ENG-24 '{"issue":"ENG-24","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":24,"headBranch":"factory/ENG-24","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-24.json"
printf '[{"name":"needs-human"}]\n' > "$STUB_LINEAR_LABELS_FILE"
run
ok "a ticket already with the owner does not wake on a leftover stale-review marker" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-24 --json' '$STUB_LOG'"

# A handed-back ticket (the owner removed needs-human from the Linear ticket) with only a stale-review marker wakes
# the sweep; while the label remains on the ticket or the read fails it stays quiet.
defaults; claims_reset
claim ENG-28 '{"issue":"ENG-28","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":28,"headBranch":"factory/ENG-28","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-28.json"
printf '[]\n' > "$STUB_LINEAR_LABELS_FILE"
run
ok "an asked claim wakes when needs-human is gone from the ticket" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-28 --json' '$STUB_LOG'"

# bin/remediate.sh's handback_check never resumes a Done or Canceled ticket even once needs-human is gone, so that
# hand-back must not wake the sweep either.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-28 '{"issue":"ENG-28","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
  open_prs '[{"number":28,"headBranch":"factory/ENG-28","labels":[],"mergeable":"clean"}]'
  printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-28.json"
  run STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-28","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a $state ticket with needs-human gone stays quiet instead of waking as a hand-back" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-28 --json' '$STUB_LOG'"
done

defaults; claims_reset
claim ENG-29 '{"issue":"ENG-29","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":29,"headBranch":"factory/ENG-29","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-29.json"
printf '[{"name":"needs-human"}]\n' > "$STUB_LINEAR_LABELS_FILE"
run
ok "an asked claim stays quiet when needs-human is still on the ticket" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-29 --json' '$STUB_LOG'"

defaults; claims_reset
claim ENG-30 '{"issue":"ENG-30","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":30,"headBranch":"factory/ENG-30","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-30.json"
run STUB_LINEAR_FAIL=1
ok "an asked claim stays quiet when the ticket label read fails" "[ $rc = 1 ] && [ ! -s '$T/err' ]"
for shape in missing null string object parse; do
  case "$shape" in
    missing) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix"}}}';;
    null) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":null}}}';;
    string) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":"needs-human"}}}';;
    object) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":{"nodes":[{"name":"needs-human"}]}}}}';;
    parse) RAW_JSON='{not valid json';;
  esac
  defaults; claims_reset
  claim ENG-32 '{"issue":"ENG-32","repo":"acme/test-app","stage":"released","staleReviewPending":true,"ownerAskedAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
  open_prs '[{"number":32,"headBranch":"factory/ENG-32","labels":[],"mergeable":"clean"}]'
  printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-32.json"
  run STUB_LINEAR_RAW="$RAW_JSON"
  ok "an asked claim stays quiet when ticket labels are unreadable ($shape)" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-32 --json' '$STUB_LOG'"
done

# A pending owner notification (the needs-human label or comment from remediate.sh not yet delivered) is not yet
# "with the owner": it must still wake the sweep so remediate.sh can retry it, even with no stale-review marker.
defaults; claims_reset
claim ENG-25 '{"issue":"ENG-25","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":25,"headBranch":"factory/ENG-25","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-25.json"
run
ok "a pending owner notification wakes the sweep so it can be retried" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# Same notification, no needs-human pull request label: a Done or Canceled ticket stays quiet because
# bin/remediate.sh's finished-ticket report runs before it ever reaches the ask_owner retry.
for state in Done Canceled; do
  defaults; claims_reset
  claim ENG-25 '{"issue":"ENG-25","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
  open_prs '[{"number":25,"headBranch":"factory/ENG-25","labels":[],"mergeable":"clean"}]'
  printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-25.json"
  run STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-25","labels":[],"state":{"name":"'"$state"'"}}}}'
  ok "a pending owner notification stays quiet on a $state ticket" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'orca linear issue ENG-25 --json' '$STUB_LOG'"
done
defaults; claims_reset
claim ENG-25 '{"issue":"ENG-25","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":25,"headBranch":"factory/ENG-25","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-25.json"
run STUB_LINEAR_FAIL=1
ok "a pending owner notification still wakes when the ticket state is unreadable" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-28 '{"issue":"ENG-28","repo":"acme/test-app","stage":"released","ownerAskCommentPending":true,"heldQuestions":["Which billing plan should apply?"],"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
open_prs '[{"number":28,"headBranch":"factory/ENG-28","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-28.json"
run
ok "a pending owner notification with an unanswered owner question does not wake the sweep" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

# A bot code review inside its reply window is healthy work in flight (same BOTWAIT guard as recover.sh):
# remediate skips it, so fixable PR blockers must not wake the sweep until the bot replies or the timeout passes.
defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(now)"'","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
run STUB_THREADS=1
ok "a bot review inside its reply window does not wake on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG'"
run STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]'
ok "a bot review inside its reply window does not wake on a changes-requested review" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-27 '{"issue":"ENG-27","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"2020-01-01T00:00:00Z","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":27,"headBranch":"factory/ENG-27","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-27.json"
run STUB_THREADS=1
ok "past the bot reply timeout the health precheck wakes again" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# A claim lock held by another sweep makes recover.sh --dry print "claim busy", so the claim-state guard must
# decide the bot wait on its own inside the reply window.
defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((5 * 60)))"'","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
mkdir -p "$SF/state/locks/claim-test-app-ENG-26"
printf '{"owner":"suite-owner","since":"%s"}\n' "$(now)" > "$SF/state/locks/claim-test-app-ENG-26/owner.json"
run STUB_THREADS=1
rm -rf "$SF/state/locks/claim-test-app-ENG-26"
ok "a bot review inside its reply window stays quiet on an unresolved thread while the claim lock is held" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG'"

echo "--- DEV-864: a fresh botWorkingAt keeps a waiting bot review quiet until the hard limit"
defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botWorkingAt":"'"$(now)"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
mkdir -p "$SF/state/locks/claim-test-app-ENG-26"
printf '{"owner":"suite-owner","since":"%s"}\n' "$(now)" > "$SF/state/locks/claim-test-app-ENG-26/owner.json"
run STUB_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[]}}'
rm -rf "$SF/state/locks/claim-test-app-ENG-26"
ok "fresh botWorkingAt at 20 minutes stays quiet on an unresolved thread even while the claim lock is held" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
mkdir -p "$SF/state/locks/claim-test-app-ENG-26"
printf '{"owner":"suite-owner","since":"%s"}\n' "$(now)" > "$SF/state/locks/claim-test-app-ENG-26/owner.json"
run STUB_THREADS=1
rm -rf "$SF/state/locks/claim-test-app-ENG-26"
ok "without botWorkingAt an unresolved thread wakes on a quiet chat past the reply window while the claim lock is held" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((200 * 60)))"'","botWorkingAt":"'"$(now)"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
run STUB_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}'
ok "past the hard limit a fresh botWorkingAt wakes on an unresolved thread" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

# recover.sh --dry decides the live bot wait; the same skip keeps the claim quiet without a recorded botWorkingAt.
defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
run STUB_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}'
ok "a working bot chat at 20 minutes stays quiet on an unresolved thread without botWorkingAt" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
run STUB_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":false,"error":"stub unreadable chats"}'
ok "an unreadable bot chat at 20 minutes stays quiet on an unresolved thread" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'graphql' '$STUB_LOG'"

defaults; claims_reset
claim ENG-26 '{"issue":"ENG-26","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((200 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
open_prs '[{"number":26,"headBranch":"factory/ENG-26","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"pass"}]\n' > "$T/checks-26.json"
run STUB_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":false,"error":"stub unreadable chats"}'
ok "an unreadable bot chat past the hard limit wakes the health precheck" "[ $rc = 0 ] && grep -q 'dry-run recover WOULD fall back ENG-26' '$T/out' && ! grep -q 'graphql' '$STUB_LOG'"

echo "--- DEV-864: a cached recover bot skip only silences the same repository and the bot route"
defaults; claims_reset
jq '.repositories["Other App"] = (.repositories["Test App"] | .github="acme/other-app" | .slug="zrepo") | .linear.projects += ["Other App"]' "$P" > "$T/p" && mv "$T/p" "$P"
claim ENG-77 '{"issue":"ENG-77","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
mkdir -p "$SF/state/claims/zrepo/ENG-77"
printf '%s\n' '{"issue":"ENG-77","repo":"acme/other-app","stage":"awaiting-approval","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}' > "$SF/state/claims/zrepo/ENG-77/state.json"
export STUB_PR_LIST_BY_REPO='{"acme/test-app":[{"number":77,"headBranch":"factory/ENG-77","labels":[],"mergeable":"clean"}],"acme/other-app":[{"number":78,"headBranch":"factory/ENG-77","labels":[],"mergeable":"clean"}]}'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-77.json"
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-78.json"
# shellcheck disable=SC2034 # read by the eval'd ok() assertion
out=$(PRECHECK_HEALTH_COLLECT=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}' "$SF/precheck-health.sh" 2> "$T/err"); rc=$?
ok "same key in two repositories: a waiting bot review stays quiet in its own repository while the other repository wakes" "[ $rc = 0 ] && [ ! -s '$T/err' ] && printf '%s\n' \"\$out\" | grep -q 'pr-ci-fail 78 acme/other-app project=Other App' && ! printf '%s\n' \"\$out\" | grep -q 'pr-ci-fail 77 acme/test-app'"

defaults; claims_reset
claim ENG-78 '{"issue":"ENG-78","repo":"acme/test-app","stage":"review","reviewRoute":"bot","botSentAt":"'"$(ago $((20 * 60)))"'","botChatId":"chat-1","stageStartedAt":"'"$(now)"'","updatedAt":"'"$(now)"'"}'
mkdir -p "$SF/state/claims/test-app/ENG-78/pending-updates"
printf '%s\n' '{"set":{"stage":"fix"}}' > "$SF/state/claims/test-app/ENG-78/pending-updates/update-1.json"
open_prs '[{"number":78,"headBranch":"factory/ENG-78","labels":[],"mergeable":"clean"}]'
printf '[{"name":"build","state":"fail"}]\n' > "$T/checks-78.json"
run STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}'
ok "a claim not on the bot route wakes on failing CI even when recover --dry printed a bot review skip for its key" "[ $rc = 0 ] && grep -q 'pr-ci-fail 78 acme/test-app project=Test App' '$T/out'"

echo "--- DEV-659: stranded idle workers on a finished ticket wake the health precheck"
FINISHED_LINEAR='{"result":{"issue":{"identifier":"ENG-1","labels":[],"state":{"name":"Canceled"}}}}'
stranded_claim() {
  claims_reset
  claim ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","staleDispatchIds":["disp-stale"],"stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}'
}
stranded_marker() { # EPOCH
  mkdir -p "$SF/state/claims/test-app/ENG-1"
  printf '{"dispatchId":"disp-stale","firstIdleAt":%s}\n' "$1" > "$SF/state/claims/test-app/ENG-1/idle-worker-disp-stale.json"
}
IDLE_WORKER_JSON=$(jq -nc --arg t "$(now)" '{ok:true,result:{dispatch:{id:"disp-stale",status:"dispatched",completedAt:null,progressUpdatedAt:null},worker:{dispatchId:"disp-stale",state:"ready",stage:"input_accepted",updatedAt:$t},projection:{stage:{worker:"ready",dispatch:"dispatched",detail:"input_accepted",activity:"done"},liveness:{verdict:"live"},resource:{releaseState:"not_requested",terminalState:"active"}}}}')
IDLE_PROGRESS_WORKER_JSON=$(jq -nc --arg t "$(now)" --arg p "$(ago 600)" '{ok:true,result:{dispatch:{id:"disp-stale",status:"dispatched",completedAt:null,progressUpdatedAt:$p},worker:{dispatchId:"disp-stale",state:"ready",stage:"input_accepted",updatedAt:$t},projection:{stage:{worker:"ready",dispatch:"dispatched",detail:"input_accepted",activity:"done"},liveness:{verdict:"live"},resource:{releaseState:"not_requested",terminalState:"active"}}}}')
WORKING_WORKER_JSON=$(jq -nc --arg t "$(now)" '{ok:true,result:{dispatch:{id:"disp-stale",status:"dispatched",completedAt:null,progressUpdatedAt:null},worker:{dispatchId:"disp-stale",state:"ready",stage:"input_accepted",updatedAt:$t},projection:{stage:{worker:"ready",dispatch:"dispatched",detail:"input_accepted",activity:"working"},liveness:{verdict:"live"},resource:{releaseState:"not_requested",terminalState:"active"}}}}')

defaults; stranded_claim
run STUB_LINEAR_RAW="$FINISHED_LINEAR" STUB_WORKER_JSON="$IDLE_WORKER_JSON"
ok "a finished ticket's stranded idle worker with no first observation yet wakes the health precheck" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-stale' '$STUB_LOG' && [ ! -e '$SF/state/claims/test-app/ENG-1/idle-worker-disp-stale.json' ]"

defaults; stranded_claim; stranded_marker "$(( $(date -u +%s) - 3600 ))"
run STUB_LINEAR_RAW="$FINISHED_LINEAR" STUB_WORKER_JSON="$IDLE_WORKER_JSON"
ok "a finished ticket's young stranded idle worker with a current marker stays quiet" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-stale' '$STUB_LOG'"

defaults; stranded_claim; stranded_marker "$(( $(date -u +%s) - 7 * 3600 ))"
run STUB_LINEAR_RAW="$FINISHED_LINEAR" STUB_WORKER_JSON="$IDLE_WORKER_JSON"
ok "a finished ticket's stranded idle worker whose stop is due wakes the health precheck" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-stale' '$STUB_LOG'"

defaults; stranded_claim; stranded_marker "$(( $(date -u +%s) - 7 * 3600 ))"
run STUB_LINEAR_RAW="$FINISHED_LINEAR" STUB_WORKER_JSON="$IDLE_PROGRESS_WORKER_JSON"
ok "a finished ticket's stranded idle worker with newer progress than its marker wakes the health precheck" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-stale' '$STUB_LOG'"

defaults; stranded_claim; stranded_marker "$(( $(date -u +%s) - 7 * 3600 ))"
run STUB_LINEAR_RAW="$FINISHED_LINEAR" STUB_WORKER_JSON="$WORKING_WORKER_JSON"
ok "a finished ticket's working stranded worker stays quiet in the health precheck" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'worker-show --dispatch disp-stale' '$STUB_LOG'"

# GitLab forge cases: the health precheck lists open merge requests through bin/forge-gitlab.sh.
gitlab_policy() { jq '.repositories["Test App"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/gl-app"})' "$P" > "$T/p" && mv "$T/p" "$P"; }
gitlab_policy
gl_defaults() {
  unset STUB_GL_JOBS_FAIL
  export STUB_GL_PSTATUS=success STUB_GL_JOBS_JSON='[{"name":"build","status":"success"}]'
  export STUB_GL_BUILDS_ACCESS=enabled
  export STUB_GL_LIST_TRUNC_JSON='[{"iid":1,"source_branch":"owner/fix","labels":[],"detailed_merge_status":"mergeable"}]'
  STUB_GL_LIST_JSON=$(jq -cn '[{iid:1,source_branch:"owner/fix",labels:[],detailed_merge_status:"mergeable"},{iid:5,source_branch:"factory/ENG-1",labels:[],detailed_merge_status:"mergeable"}]')
  export STUB_GL_LIST_JSON
}
gl_healthy() { gl_defaults; healthy; gitlab_policy; }

gl_defaults; claims_reset
run
ok "gitlab list stays paginated so a factory merge request past page one still wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q -- '--paginate' '$STUB_LOG'"

gl_healthy
run
ok "healthy gitlab factory merge request exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

gl_healthy
run STUB_GL_PSTATUS=failed STUB_GL_JOBS_JSON='[]'
ok "permanent gitlab CI failure (cr_checks exit 3) wakes the sweep instead of exiting 2" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

gl_healthy
run STUB_GL_JOBS_FAIL=1 STUB_GL_BUILDS_ACCESS=disabled
ok "gitlab CI switched off (cr_checks exit 3) wakes the sweep instead of exiting 2" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

gl_healthy
run STUB_GL_JOBS_FAIL=1
ok "transient gitlab checks read failure still exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

ok "every exit 0 in this suite printed exactly one wake reason and no other exit printed on stdout (DEV-816)" "[ \"\$WAKES\" -gt 5 ] && [ -z \"\$WAKE_BAD\" ] || { echo \"\$WAKE_BAD\"; false; }"
echo "--- daily reports refresh hook"
cp "$SF/bin/reports.sh" "$T/reports.real"
cat > "$SF/bin/reports.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "$*" >> "$T/reports.calls"
exit "${STUB_REPORTS_RC:-0}"
EOS
chmod +x "$SF/bin/reports.sh"

defaults
: > "$T/reports.calls"
run FACTORY_REPORTS_SWEEP=1
ok "daily refresh is called once with refresh --json --daily on a quiet run" "[ $rc = 1 ] && [ ! -s '$T/err' ] && [ \"\$(cat '$T/reports.calls')\" = 'refresh --json --daily' ]"

defaults; set_policy '.enabled=false'
: > "$T/reports.calls"
run FACTORY_REPORTS_SWEEP=1
ok "daily refresh is not called when the factory is disabled" "[ $rc = 1 ] && [ ! -s '$T/reports.calls' ]"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"conflict"}]'
: > "$T/reports.calls"
run FACTORY_REPORTS_SWEEP=1
ok "daily refresh is called once with refresh --json --daily on a waking run" "[ $rc = 0 ] && [ \"\$(cat '$T/reports.calls')\" = 'refresh --json --daily' ]"

defaults
run
base_rc=$rc; cp "$T/out" "$T/base.out"; cp "$T/err" "$T/base.err"
: > "$T/reports.calls"
run FACTORY_REPORTS_SWEEP=1 STUB_REPORTS_RC=2
ok "a failing reports stub changes neither the quiet exit code nor output" "[ $rc = $base_rc ] && cmp -s '$T/out' '$T/base.out' && cmp -s '$T/err' '$T/base.err'"

defaults; claim_record ENG-4 "done"
open_prs '[{"number":4,"headBranch":"factory/ENG-4","labels":[],"mergeable":"conflict"}]'
run
base_rc=$rc; cp "$T/out" "$T/base.out"; cp "$T/err" "$T/base.err"
: > "$T/reports.calls"
run FACTORY_REPORTS_SWEEP=1 STUB_REPORTS_RC=7
ok "a failing reports stub changes neither the waking exit code nor output" "[ $rc = $base_rc ] && cmp -s '$T/out' '$T/base.out' && cmp -s '$T/err' '$T/base.err'"

mv "$T/reports.real" "$SF/bin/reports.sh"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
