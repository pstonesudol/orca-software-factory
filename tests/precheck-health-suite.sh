#!/bin/bash
# tests/precheck-health-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-health.sh: wake only for an active claim or a factory pull request
# that needs action (orphaned claim, conflict, failing CI, unresolved threads or a stalled head).
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-precheck-health.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = list ]; then
  if [ "${STUB_LIST_FAIL:-0}" = 1 ]; then echo "gh: simulated list failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_PR_LIST_JSON:-[]}"; exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case " $* " in
    *" --json statusCheckRollup "*)
      if [ "${STUB_CHECKS_FAIL:-0}" = 1 ]; then echo "gh: simulated checks failure" >&2; exit 1; fi
      printf '%s\n' "${STUB_CHECKS_JSON:-[]}"; exit 0;;
    *" --json headRefOid "*)
      if [ "${STUB_HEAD_FAIL:-0}" = 1 ]; then echo "gh: simulated head read failure" >&2; exit 1; fi
      printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-abc123}"; exit 0;;
  esac
fi
if [ "$1" = api ] && [ "$2" = graphql ]; then
  if [ "${STUB_THREADS_FAIL:-0}" = 1 ]; then echo "gh: simulated threads failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_THREADS:-0}"; exit 0
fi
if [ "$1" = api ] && [[ "$2" = repos/*/activity* ]]; then
  if [ "${STUB_ACTIVITY_FAIL:-0}" = 1 ]; then echo "gh: simulated activity failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_PUSHED_AT:-}"; exit 0
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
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
    printf '%s\n' "${STUB_GL_DISC_JSON:-[{\"id\":\"d1\",\"notes\":[{\"resolvable\":true,\"resolved\":true}]}]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fgl-app --hostname gitlab.example.com")
    echo '{"builds_access_level":"'"${STUB_GL_BUILDS_ACCESS:-enabled}"'"}'; exit 0;;
esac
echo "unexpected glab $*" >&2; exit 99
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true' "$P" > "$T/p" && mv "$T/p" "$P"
ago() { jq -nr --argjson s "$1" '((now - $s) | floor | todate)'; }
defaults() {
  unset STUB_LIST_FAIL STUB_CHECKS_FAIL STUB_THREADS_FAIL STUB_ACTIVITY_FAIL STUB_HEAD_FAIL
  STUB_PUSHED_AT=$(ago 600)
  export STUB_PR_LIST_JSON='[]' STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_THREADS=0
  export STUB_HEAD_SHA=abc123 STUB_PUSHED_AT
}
factory_pr() { # [LABELS_JSON] [MERGEABLE]
  jq -cn --argjson labels "${1:-[]}" --arg m "${2:-clean}" \
    '[{number:7,headBranch:"factory/ENG-1",labels:$labels,mergeable:$m}]'
}
claims_reset() { rm -rf "$SF/state/claims/test-app"; }
claim_record() { # KEY STAGE
  mkdir -p "$SF/state/claims/test-app/$1"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"}\n' "$1" "$2" > "$SF/state/claims/test-app/$1/state.json"
}
healthy() { # green, clean, thread free, recent head and a claim directory that is not active
  defaults; claims_reset; claim_record ENG-1 "done"
  STUB_PR_LIST_JSON=$(factory_pr '[]' clean)
}
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-health.sh" > "$T/out" 2> "$T/err" || rc=$?; }

defaults; claims_reset
run
ok "no open pull request exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset
run STUB_PR_LIST_JSON='[{"number":1,"headBranch":"dependabot/npm_and_yarn/x","labels":[],"mergeable":"clean"},{"number":2,"headBranch":"owner/fix","labels":[],"mergeable":"clean"}]'
ok "only non-factory branches exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

defaults; claims_reset
run STUB_PR_LIST_JSON="$(jq -cn '[range(1;101) | {number:.,headBranch:"dependabot/npm_and_yarn/x",labels:[],mergeable:"clean"}]')"
ok "a github pull request list that reaches the 100 item cap wakes the sweep conservatively" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run
ok "green clean factory pull request with its claim directory exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["needs-human"]')"
ok "factory pull request labelled needs-human exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["security"]')"
ok "factory pull request labelled security exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy; claims_reset
run
ok "factory pull request with no claim directory exits 0 (orphaned claim)" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' conflict)"
ok "mergeable conflict exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' behind)"
ok "mergeable behind exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '[]' unknown)"
ok "mergeable unknown exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'statusCheckRollup' '$STUB_LOG'"

healthy
run STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
ok "a failing check exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_THREADS=1
ok "one unresolved review thread exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PUSHED_AT="$(ago 10800)"
ok "a head pushed 3 hours ago exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

healthy
run STUB_PR_LIST_JSON="$(factory_pr '["awaiting-merge-approval"]')" STUB_PUSHED_AT="$(ago 10800)"
ok "an old head labelled awaiting-merge-approval exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; claims_reset; claim_record ENG-1 dev
run
ok "an active claim exits 0 even with no open pull request" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'pr list' '$STUB_LOG'"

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

# GitLab forge cases: the health precheck lists open merge requests through bin/forge-gitlab.sh.
jq '.repositories["Test App"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/gl-app"})' "$P" > "$T/p" && mv "$T/p" "$P"
gl_defaults() {
  unset STUB_GL_JOBS_FAIL
  export STUB_GL_PSTATUS=success STUB_GL_JOBS_JSON='[{"name":"build","status":"success"}]'
  export STUB_GL_BUILDS_ACCESS=enabled
  export STUB_GL_LIST_TRUNC_JSON='[{"iid":1,"source_branch":"owner/fix","labels":[],"detailed_merge_status":"mergeable"}]'
  STUB_GL_LIST_JSON=$(jq -cn '[{iid:1,source_branch:"owner/fix",labels:[],detailed_merge_status:"mergeable"},{iid:5,source_branch:"factory/ENG-1",labels:[],detailed_merge_status:"mergeable"}]')
  export STUB_GL_LIST_JSON
}

gl_defaults; claims_reset
run
ok "gitlab list stays paginated so a factory merge request past page one still wakes the sweep" "[ $rc = 0 ] && [ ! -s '$T/err' ] && grep -q -- '--paginate' '$STUB_LOG'"

gl_defaults; healthy
run
ok "healthy gitlab factory merge request exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

gl_defaults; healthy
run STUB_GL_PSTATUS=failed STUB_GL_JOBS_JSON='[]'
ok "permanent gitlab CI failure (cr_checks exit 3) wakes the sweep instead of exiting 2" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

gl_defaults; healthy
run STUB_GL_JOBS_FAIL=1 STUB_GL_BUILDS_ACCESS=disabled
ok "gitlab CI switched off (cr_checks exit 3) wakes the sweep instead of exiting 2" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

gl_defaults; healthy
run STUB_GL_JOBS_FAIL=1
ok "transient gitlab checks read failure still exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh)' '$T/err'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
