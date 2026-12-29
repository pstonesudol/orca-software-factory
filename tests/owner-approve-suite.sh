#!/bin/bash
# tests/owner-approve-suite.sh [REPO_DIR]
# Stub test suite for bin/owner-approve.sh, the dashboard.actions.approve switch and the contract docs.
# Uses a fake HOME, a temporary template copy installed by setup/init.sh and stub gh and orca.
# It never touches your real ~/.orca, your real gh or orca, or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-owner-approve-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
signal_script() { # SIG
  local sig=$1 pid=$PPID args
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    args=$(ps -o args= -p "$pid" 2>/dev/null || true)
    case "$args" in
      *owner-approve.sh*) kill -s "$sig" "$pid" 2>/dev/null || true; return 0;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
  return 1
}
head_next() {
  local n
  n=$(cat "$STUB_HEAD_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_HEAD_COUNTER"
  echo "$n"
}
head_value() { # COUNT
  if [ "$1" -gt 1 ] && [ -f "$STUB_HEAD_SECOND_FILE" ]; then cat "$STUB_HEAD_SECOND_FILE"; else cat "$STUB_HEAD_FILE"; fi
}
case "$*" in
  "pr view "*"--json state,headRefOid"*)
    n=$(head_next)
    if [ "${STUB_VIEW_FAIL:-0}" = 1 ]; then echo "gh: simulated view failure" >&2; exit 1; fi
    if [ "${STUB_VIEW_NONJSON:-0}" = 1 ]; then echo "not json"; exit 0; fi
    printf '{"state":"%s","headSha":"%s"}\n' "${STUB_STATE:-open}" "$(head_value "$n")"
    exit 0;;
  "pr view "*"--json headRefOid"*)
    n=$(head_next)
    if [ "${STUB_SECOND_VIEW_FAIL:-0}" = 1 ]; then echo "gh: simulated second view failure" >&2; exit 1; fi
    if [ "${STUB_SECOND_VIEW_NONJSON:-0}" = 1 ]; then echo "not json"; exit 0; fi
    printf '{"headSha":"%s"}\n' "$(head_value "$n")"
    exit 0;;
  "pr view "*"--json labels"*)
    if [ "${STUB_LABELS_FAIL:-0}" = 1 ] || { [ "${STUB_LABELS_FAIL_AFTER_ADD:-0}" = 1 ] && [ -f "$STUB_ADD_ATTEMPTED_FILE" ]; }; then echo "gh: simulated labels failure" >&2; exit 1; fi
    if [ "${STUB_LABELS_NONJSON:-0}" = 1 ]; then echo "not json"; exit 0; fi
    printf '{"labels":%s}\n' "$(jq -Rn '[inputs]' < "$STUB_LABELS_FILE")"
    if [ -n "${STUB_SIGNAL_ON_LABELS:-}" ]; then signal_script "$STUB_SIGNAL_ON_LABELS" || true; fi
    exit 0;;
  "pr diff "*)
    if [ "${STUB_DIFF_FAIL:-0}" = 1 ]; then echo "gh: simulated diff failure" >&2; exit 1; fi
    printf '%s\n' "${STUB_DIFF_TEXT:-diff --git a b}"
    exit 0;;
  "pr edit "*)
    args="$*"
    case "$args" in
      *"--add-label "*)
        [ -n "${STUB_ADD_ATTEMPTED_FILE:-}" ] && : > "$STUB_ADD_ATTEMPTED_FILE"
        if [ "${STUB_ADD_FAIL:-0}" = 1 ]; then
          if [ "${STUB_ADD_FAIL_APPLIED:-0}" = 1 ]; then
            name=${args##*--add-label }
            grep -qx -- "$name" "$STUB_LABELS_FILE" || printf '%s\n' "$name" >> "$STUB_LABELS_FILE"
          fi
          echo "gh: simulated add failure" >&2; exit 1
        fi
        name=${args##*--add-label }
        grep -qx -- "$name" "$STUB_LABELS_FILE" || printf '%s\n' "$name" >> "$STUB_LABELS_FILE"
        if [ -n "${STUB_SIGNAL_AFTER_ADD:-}" ]; then signal_script "$STUB_SIGNAL_AFTER_ADD" || true; fi
        exit 0;;
      *"--remove-label "*)
        if [ "${STUB_REMOVE_FAIL:-0}" = 1 ]; then echo "gh: simulated removal failure" >&2; exit 1; fi
        name=${args##*--remove-label }
        grep -vx -- "$name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
        mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
        exit 0;;
    esac
    exit 99;;
esac
echo "unexpected gh $*" >&2
exit 99
EOS
printf '#!/bin/bash\necho "orca $*" >> "$STUB_LOG"\necho stub\n' > "$T/stub/orca"
chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
REAL_JQ=$(command -v jq) || { echo "jq is required" >&2; exit 2; }
export STUB_REAL_JQ="$REAL_JQ"
cat > "$T/stub/signal_owner" <<'EOS'
#!/bin/bash
# Send SIG to the outermost ancestor running owner-approve.sh.
sig=$1 target="" pid=$PPID
while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
  args=$(ps -o args= -p "$pid" 2>/dev/null || true)
  case "$args" in
    *owner-approve.sh*) target=$pid;;
  esac
  pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
done
[ -n "$target" ] || exit 1
kill -s "$sig" "$target" 2>/dev/null || exit 1
EOS
cat > "$T/stub/jq" <<'EOS'
#!/bin/bash
# Wrap jq to send a stop signal at a chosen owner-approve.sh step.
sig="" prev=""
for a in "$@"; do
  if [ "$prev" = "--arg" ]; then
    case "$a" in
      code) [ -n "${STUB_SIGNAL_ON_ANSWER:-}" ] && sig=$STUB_SIGNAL_ON_ANSWER;;
      diff) [ -n "${STUB_SIGNAL_ON_EXTRA:-}" ] && sig=$STUB_SIGNAL_ON_EXTRA;;
      t) [ -n "${STUB_SIGNAL_ON_LOG:-}" ] && sig=$STUB_SIGNAL_ON_LOG;;
    esac
  fi
  prev=$a
done
if [ -n "$sig" ]; then "$(dirname "$0")/signal_owner" "$sig" || true; fi
exec "$STUB_REAL_JQ" "$@"
EOS
chmod +x "$T/stub/signal_owner" "$T/stub/jq"
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cp -R "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
cp -R "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
export HOME="$T/home"
SFT="$HOME/.orca/software-factory"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
APP="$SFT/bin/owner-approve.sh"
POLF="$SFT/intake-policy.json"
HEAD="0123456789abcdef0123456789abcdef01234567"
HEAD2="fedcba9876543210fedcba9876543210fedcba98"
HEAD64="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
DIFF_TEXT='diff --git a b'
DIFF_HASH=$(printf '%s\n' "$DIFF_TEXT" | shasum -a 256 | cut -c1-16)
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

export STUB_LOG="$T/calls" STUB_HEAD_COUNTER="$T/head-count" STUB_HEAD_FILE="$T/head" \
  STUB_HEAD_SECOND_FILE="$T/head2" STUB_LABELS_FILE="$T/labels" STUB_DIFF_TEXT="$DIFF_TEXT" \
  STUB_ADD_ATTEMPTED_FILE="$T/add-attempted"
SIGNALS="CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE CLAUDE_CODE_IS_COWORK OPENCODE_SESSION_ID OPENCODE_BIN_PATH OPENCODE AGENT AI_AGENT CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID ORCA_SESSION_ID ORCA_AGENT_SESSION_ID ORCA_TASK_ID ORCA_DISPATCH_ID ORCA_WORKER FACTORY_WORKER CI GITHUB_ACTIONS"

jq '
  .approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01"
  | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"]
  | .forbiddenProviders=["none"]
  | .models |= with_entries(.value=["stub/a","stub/b"])
  | .ideas.models |= with_entries(.value=["stub/a","stub/b"])
  | .limits.maxConcurrentImplementations=3 | .limits.maxRemediationAttempts=3 | .limits.maxHeldClaims=10
  | .merge.requiredCheckCount=2
  | .repositories["Test App"].path="'"$T/checkout"'" | .repositories["Test App"].slug="test-app"
  | .repositories["Test App"].team="ENG" | .repositories["Test App"].checksRe="^test"
  | .repositories["Test App"].requiredCheckCount=1 | .repositories["Test App"].allowBotMerge=true
  | .merge.allowBotMerge=true | .dashboard.actions.approve=true
' "$POLF" > "$T/fill.json" && cat "$T/fill.json" > "$POLF" || exit 2
cp -p "$POLF" "$T/base-policy.json"

write_claim() { # [KEY]
  local k=${1:-ENG-1}
  mkdir -p "$SFT/state/claims/test-app/$k"
  jq -n --arg k "$k" --arg h "$HEAD" --arg d "$DIFF_HASH" \
    '{issue:$k,repo:"acme/test-app",stage:"awaiting-approval",prNumber:7,awaitingHead:$h,awaitingDiffSha:$d}' \
    > "$SFT/state/claims/test-app/$k/state.json"
}
reset_run() {
  : > "$STUB_LOG"
  : > "$T/factory.log"
  rm -f "$STUB_HEAD_COUNTER" "$STUB_HEAD_SECOND_FILE" "$T/head2" "$STUB_LABELS_FILE" "$T/labels.tmp" "$STUB_ADD_ATTEMPTED_FILE"
  cp -p "$T/base-policy.json" "$POLF"
  printf '%s\n' "$HEAD" > "$STUB_HEAD_FILE"
  printf '[]\n' > "$STUB_LABELS_FILE"
  : > "$SFT/logs/factory.jsonl"
  rm -rf "$SFT/state/claims/test-app"
  rm -f "$SFT/state/replacing.json" "$SFT/state/running"/*.json 2>/dev/null || true
  write_claim ENG-1
  export STUB_STATE=open STUB_VIEW_FAIL=0 STUB_VIEW_NONJSON=0 \
    STUB_SECOND_VIEW_FAIL=0 STUB_SECOND_VIEW_NONJSON=0 \
    STUB_LABELS_FAIL=0 STUB_LABELS_FAIL_AFTER_ADD=0 STUB_LABELS_NONJSON=0 STUB_DIFF_FAIL=0 \
    STUB_REMOVE_FAIL=0 STUB_ADD_FAIL=0 STUB_ADD_FAIL_APPLIED=0 STUB_DIFF_TEXT="$DIFF_TEXT" \
    STUB_SIGNAL_AFTER_ADD='' STUB_SIGNAL_ON_LABELS='' \
    STUB_SIGNAL_ON_ANSWER='' STUB_SIGNAL_ON_EXTRA='' STUB_SIGNAL_ON_LOG='' \
    STUB_SIGNAL_ON_UNLOCK='' STUB_SIGNAL_ON_SOURCE='' STUB_SIGNAL_ON_SOURCE_SIGNAL=''
}
run_cmd() {
  out=$(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE -u CLAUDE_CODE_IS_COWORK \
    -u OPENCODE_SESSION_ID -u OPENCODE_BIN_PATH -u OPENCODE -u AGENT -u AI_AGENT \
    -u CODEX_SANDBOX -u CODEX_CI -u CODEX_THREAD_ID \
    -u ORCA_SESSION_ID -u ORCA_AGENT_SESSION_ID -u ORCA_TASK_ID -u ORCA_DISPATCH_ID -u ORCA_WORKER -u FACTORY_WORKER \
    -u CI -u GITHUB_ACTIONS GH_TRY_FAST=1 "$APP" "$@" 2>"$T/err"); rc=$?
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  err=$(cat "$T/err")
}
run_with_signal() { # SIGNAL ARGS...
  local sig=$1; shift
  local -a clears=()
  local v
  for v in $SIGNALS; do [ "$v" = "$sig" ] || clears+=(-u "$v"); done
  out=$(env "${clears[@]}" "$sig=1" GH_TRY_FAST=1 "$APP" "$@" 2>"$T/err"); rc=$?
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  err=$(cat "$T/err")
}
one_json() { printf '%s' "$1" | jq -e -s 'length == 1 and (.[0] | type) == "object"' >/dev/null; }
gh_calls() { grep -c '^gh ' "$STUB_LOG" 2>/dev/null || true; }
label_writes() { grep -E '^gh pr edit .*--(add|remove)-label ' "$STUB_LOG" 2>/dev/null || true; }
labels_has_approved() { grep -qx 'merge-approved' "$STUB_LABELS_FILE"; }
policy_set() { jq "$1" "$T/base-policy.json" > "$POLF"; }
claim_set() { jq "$1" "$SFT/state/claims/test-app/ENG-1/state.json" > "$T/claim.json" && cat "$T/claim.json" > "$SFT/state/claims/test-app/ENG-1/state.json"; }
reset_run
"$D/bin/validate-policy.sh" "$T/base-policy.json" >"$T/base-val" 2>&1; rc=$?
ok "the test base policy passes validate-policy.sh with no FAIL" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/base-val'"

echo "--- validator and example policy"
val_case() { # FILTER
  jq "$1" "$T/base-policy.json" > "$T/vcase.json"
  "$D/bin/validate-policy.sh" "$T/vcase.json" > "$T/vcase.out" 2>&1
  VRC=$?
}
val_case '.dashboard.actions.approve="yes"'
ok "validator fails a string dashboard.actions.approve" "[ $VRC = 1 ] && grep -q '^FAIL  dashboard.actions.approve' '$T/vcase.out'"
val_case '.dashboard.actions.approve=true'
ok "validator accepts boolean dashboard.actions.approve true" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.dashboard.actions.approve=false'
ok "validator accepts boolean dashboard.actions.approve false" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case 'del(.dashboard.actions.approve)'
ok "validator accepts an absent dashboard.actions.approve" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
ok "the example policy ships dashboard.actions.approve false" "jq -e '.dashboard.actions.approve == false' '$D/policy/intake-policy.example.json' >/dev/null"

echo "--- approved and already approved"
reset_run
cp -p "$SFT/state/claims/test-app/ENG-1/state.json" "$T/claim-before.json"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "approval exits 0 with one JSON object" "[ $rc = 0 ] && one_json \"\$out\""
ok "approval reports approved true, changed false and labelLeftBehind false" "printf '%s' \"\$out\" | jq -e '.schemaVersion==1 and .ok==true and .approved==true and .changed==false and .code==\"approved\" and .labelLeftBehind==false' >/dev/null"
ok "approval reports ticket, repository, pull request, head and diffSha" "printf '%s' \"\$out\" | jq -e --arg h '$HEAD' --arg d '$DIFF_HASH' '.ticket==\"ENG-1\" and .repository==\"acme/test-app\" and .pullRequest==7 and .head==\$h and .diffSha==\$d' >/dev/null"
ok "approval added only the approval label once" "[ \"\$(grep -c -- '--add-label merge-approved' '$STUB_LOG')\" = 1 ] && [ -z \"\$(grep -F -- '--remove-label' '$STUB_LOG')\" ] && labels_has_approved"
ok "approval records one factory log line with ticket, repository, pull request, head and diffSha" "[ \"\$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ')\" = 1 ] && tail -n 1 '$SFT/logs/factory.jsonl' | jq -e --arg h '$HEAD' --arg d '$DIFF_HASH' '.stage==\"owner-approve\" and .issue==\"ENG-1\" and .ticket==\"ENG-1\" and .repository==\"acme/test-app\" and .pullRequest==7 and .head==\$h and .diffSha==\$d' >/dev/null"
ok "approval writes no claim field and releases the claim lock" "cmp -s '$T/claim-before.json' '$SFT/state/claims/test-app/ENG-1/state.json' && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
ok "approval never merges and makes no forge write other than the label" "! grep -Eq '^gh pr merge|--auto' '$STUB_LOG' && ! grep -Eq '^gh pr (comment|review|edit .*--body)' '$STUB_LOG'"
ok "the script names no approval sweep, merge script or auto-merge flag" "! grep -Fq 'approvals.sh' '$D/bin/owner-approve.sh' && ! grep -Fq 'merge.sh' '$D/bin/owner-approve.sh' && ! grep -Fq -- '--auto' '$D/bin/owner-approve.sh'"
ok "the installed script is not a merge or approval script wrapper" "! grep -Eq '(^|[^a-z])bin/(approvals|merge|approval)\\.sh' '$D/bin/owner-approve.sh'"

reset_run
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "already approved exits 0 with code already-approved" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .approved==true and .changed==false and .code==\"already-approved\" and .labelLeftBehind==false' >/dev/null"
ok "already approved calls neither add nor remove" "[ -z \"\$(label_writes)\" ] && labels_has_approved"
ok "already approved leaves the claim lock released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"

echo "--- replacement marker returns update-running without changing anything"
reset_run
jq -nc --arg owner "orca-factory-update:999" --arg setAt "$(date -u +%FT%TZ)" --arg target "$SFT" \
  '{owner:$owner,setAt:$setAt,target:$target}' > "$SFT/state/replacing.json"
cp -p "$SFT/state/replacing.json" "$T/marker-before.json"
cp -p "$SFT/state/claims/test-app/ENG-1/state.json" "$T/claim-marker-before.json"
cp -p "$STUB_LABELS_FILE" "$T/labels-marker-before.json"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "approval during a live replacement exits 4 with update-running" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==false and .code==\"update-running\" and (.message|test(\"update is running\";\"i\")) and (.message|test(\"minute\";\"i\"))' >/dev/null"
ok "approval during a live replacement makes no forge call, keeps the marker, claim and labels unchanged" "[ \"\$(gh_calls)\" = 0 ] && cmp -s '$T/marker-before.json' '$SFT/state/replacing.json' && cmp -s '$T/claim-marker-before.json' '$SFT/state/claims/test-app/ENG-1/state.json' && cmp -s '$T/labels-marker-before.json' '$STUB_LABELS_FILE' && [ ! -s '$SFT/logs/factory.jsonl' ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
ok "approval during a live replacement removes its own running record" "[ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
rm -f "$SFT/state/replacing.json"

echo "--- a child of owner-approve never inherits record-only"
reset_run
cp -p "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.real"
cat > "$SFT/bin/claimctl.sh" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "lock" ]; then printf '%s' "${FACTORY_RUNNING_RECORD-unset}" > "$CHILD_REC_FILE"; fi
exec bash "$CLAIMCTL_REAL" "$@"
EOF
chmod +x "$SFT/bin/claimctl.sh"
export CHILD_REC_FILE="$T/child.rec" CLAIMCTL_REAL="$SFT/bin/claimctl.real"
rm -f "$CHILD_REC_FILE"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
unset CHILD_REC_FILE CLAIMCTL_REAL
mv "$SFT/bin/claimctl.real" "$SFT/bin/claimctl.sh"
ok "approval reaches its claimctl child with a value other than record-only" "[ $rc = 0 ] && [ -f '$T/child.rec' ] && [ \"\$(cat '$T/child.rec')\" != record-only ]"
ok "OWNER-APPROVE-JSON.md documents the update-running error and try again in a minute" "grep -q 'update-running' '$D/docs/OWNER-APPROVE-JSON.md' && grep -qi 'try again in a minute' '$D/docs/OWNER-APPROVE-JSON.md'"

echo "--- refusals before any forge call"
reset_run
policy_set '.dashboard.actions.approve=false'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "switch off refuses with exit 4 switch-off" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==false and .code==\"switch-off\" and .labelLeftBehind==false' >/dev/null"
ok "switch off makes no forge call and leaves no label" "[ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
policy_set '.dashboard.actions.approve="true"'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "a string switch value refuses with switch-off" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"switch-off\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ]"

reset_run
claim_set '.stage="dev"'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "wrong stage refuses with exit 4 wrong-stage" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"wrong-stage\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
claim_set '.prNumber=8'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "wrong pull request number refuses with exit 4 wrong-pull-request" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"wrong-pull-request\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
claim_set '.repo="acme/other-app"'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "claim repository mismatch refuses with exit 4 wrong-repository" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"wrong-repository\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
run_cmd ENG-1 --pr 7 --head "$HEAD" --json --repo no-such-repo
ok "an unknown --repo slug refuses with exit 4 wrong-repository" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"wrong-repository\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
rm -rf "$SFT/state/claims/test-app"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "a missing claim refuses with exit 4 wrong-repository" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"wrong-repository\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ]"

reset_run
policy_set '.repositories["Test App"].allowBotMerge=false'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "a repository merged by hand refuses with exit 4 bot-merge-off" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"bot-merge-off\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
policy_set '.merge.allowBotMerge=false'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "global bot merging off also refuses with bot-merge-off" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"bot-merge-off\"' >/dev/null && [ \"\$(gh_calls)\" = 0 ]"

echo "--- unreadable policy and claim"
reset_run
printf '{not json\n' > "$POLF"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "an unreadable policy refuses with exit 3 policy-unreadable and no forge call" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==false and .code==\"policy-unreadable\" and .labelLeftBehind==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
rm -f "$POLF"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "a missing policy refuses with exit 3 policy-unreadable and no forge call" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
printf '{not json\n' > "$SFT/state/claims/test-app/ENG-1/state.json"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "an unreadable claim refuses with exit 3 claim-unreadable and no forge call" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==false and .code==\"claim-unreadable\" and .labelLeftBehind==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
reset_run
printf '[]\n' > "$SFT/state/claims/test-app/ENG-1/state.json"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "a non-object claim refuses with exit 3 claim-unreadable and no forge call" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"claim-unreadable\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"

echo "--- changed head and changed diff"
reset_run
printf '%s\n' "$HEAD2" > "$STUB_HEAD_FILE"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "moved head refuses with exit 5 changed" "[ $rc = 5 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==true and .code==\"changed\" and .labelLeftBehind==false' >/dev/null"
ok "moved head adds no label and releases the lock" "[ -z \"\$(label_writes)\" ] && ! labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
reset_run
export STUB_DIFF_TEXT='diff --git a changed'
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_DIFF_TEXT="$DIFF_TEXT"
ok "changed diff refuses with exit 5 changed" "[ $rc = 5 ] && printf '%s' \"\$out\" | jq -e '.code==\"changed\" and .changed==true and .approved==false' >/dev/null"
ok "changed diff adds no label" "[ -z \"\$(label_writes)\" ] && ! labels_has_approved"

echo "--- changes and failures after the label"
reset_run
printf '%s\n' "$HEAD2" > "$T/head2"
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
ok "head moving after the label exits 5 changed" "[ $rc = 5 ] && printf '%s' \"\$out\" | jq -e '.code==\"changed\" and .changed==true and .approved==false and .labelLeftBehind==false' >/dev/null"
ok "head moving after the label removes the label it added" "[ \"\$(grep -c -- '--add-label merge-approved' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved"
ok "head moving after the label releases the lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
reset_run
printf '%s\n' "$HEAD2" > "$T/head2"
export STUB_REMOVE_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_REMOVE_FAIL=0
ok "failing removal exits 7 label-left-behind" "[ $rc = 7 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .approved==false and .changed==false and .code==\"label-left-behind\" and .labelLeftBehind==true' >/dev/null"
ok "label-left-behind message names label, repository and pull request and says remove by hand" "printf '%s' \"\$out\" | jq -e '.message | (contains(\"merge-approved\") and contains(\"acme/test-app\") and contains(\"7\") and contains(\"removed by hand\"))' >/dev/null"
ok "label-left-behind leaves the label present and releases the lock" "labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"

reset_run
export STUB_SECOND_VIEW_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_SECOND_VIEW_FAIL=0
ok "an unreadable head after the label exits 6 and removes the label" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false and .labelLeftBehind==false' >/dev/null && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved"
reset_run
export STUB_SECOND_VIEW_NONJSON=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_SECOND_VIEW_NONJSON=0
ok "a non-JSON head after the label exits 6 and removes the label" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved"
reset_run
export STUB_ADD_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_ADD_FAIL=0
ok "a failed label add re-reads the labels and exits 6 with no label left" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false and .labelLeftBehind==false' >/dev/null && ! labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
reset_run
export STUB_ADD_FAIL=1 STUB_ADD_FAIL_APPLIED=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_ADD_FAIL=0 STUB_ADD_FAIL_APPLIED=0
ok "a failed label add that applied the label anyway removes it and exits 6" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false and .labelLeftBehind==false' >/dev/null && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
reset_run
export STUB_ADD_FAIL=1 STUB_ADD_FAIL_APPLIED=1 STUB_REMOVE_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_ADD_FAIL=0 STUB_ADD_FAIL_APPLIED=0 STUB_REMOVE_FAIL=0
ok "a failed label add whose label cannot be removed exits 7 label-left-behind" "[ $rc = 7 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"label-left-behind\" and .approved==false and .labelLeftBehind==true' >/dev/null && labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
reset_run
export STUB_ADD_FAIL=1 STUB_LABELS_FAIL_AFTER_ADD=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_ADD_FAIL=0 STUB_LABELS_FAIL_AFTER_ADD=0
ok "an unknown label add with unreadable labels removes the label and exits 6" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false and .labelLeftBehind==false' >/dev/null && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved"

echo "--- signals after the label"
for sig in TERM INT HUP; do
  case "$sig" in
    TERM) want_rc=143;;
    INT) want_rc=130;;
    HUP) want_rc=129;;
  esac
  reset_run
  export STUB_SIGNAL_AFTER_ADD=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_AFTER_ADD=''
  ok "a $sig signal after the label exits $want_rc, removes the label this run added and releases the lock" "[ $rc = $want_rc ] && [ \"\$(grep -c -- '--remove-label merge-approved' '$STUB_LOG')\" = 1 ] && ! labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
  ok "a $sig signal after the label prints one JSON interrupted answer" "one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .approved==false and .changed==false and .labelLeftBehind==false' >/dev/null"
done
reset_run
export STUB_SIGNAL_AFTER_ADD=TERM STUB_REMOVE_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_SIGNAL_AFTER_ADD='' STUB_REMOVE_FAIL=0
ok "a signal after the label whose removal fails exits 7 label-left-behind" "[ $rc = 7 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"label-left-behind\" and .approved==false and .labelLeftBehind==true' >/dev/null && labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"

echo "--- stop signals after the approval is final"
for sig in TERM INT HUP; do
  reset_run
  export STUB_SIGNAL_ON_EXTRA=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_ON_EXTRA=''
  ok "a $sig signal during the extra work after the label is verified still exits 0 approved with one JSON" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"approved\" and .ok==true and .approved==true and .changed==false and .labelLeftBehind==false' >/dev/null"
  ok "a $sig signal during the extra work after the label is verified leaves the label on the pull request and releases the lock" "labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
  reset_run
  export STUB_SIGNAL_ON_LOG=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_ON_LOG=''
  ok "a $sig signal during the approval log after the label is verified still exits 0 approved with one JSON" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"approved\" and .ok==true and .approved==true and .changed==false and .labelLeftBehind==false' >/dev/null"
  ok "a $sig signal during the approval log after the label is verified leaves the label on the pull request and releases the lock" "labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
done

echo "--- stop signals while an answer is being written"
for sig in TERM INT HUP; do
  reset_run
  printf '%s\n' "$HEAD2" > "$STUB_HEAD_FILE"
  export STUB_SIGNAL_ON_ANSWER=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_ON_ANSWER=''
  ok "a $sig signal while an answer is being written exits 5 with one changed JSON" "[ $rc = 5 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"changed\" and .ok==false and .approved==false and .changed==true and .labelLeftBehind==false' >/dev/null"
  ok "a $sig signal while an answer is being written adds no label and releases the lock" "! labels_has_approved && [ -z \"\$(label_writes)\" ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
done

reset_run
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
export STUB_SIGNAL_ON_LABELS=TERM
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_SIGNAL_ON_LABELS=''
ok "a TERM signal before the add exits 143, leaves a label that was already there and releases the lock" "[ $rc = 143 ] && labels_has_approved && [ -z \"\$(grep -F -- '--remove-label' '$STUB_LOG')\" ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
ok "a TERM signal before the add prints one JSON interrupted answer" "one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .approved==false and .labelLeftBehind==false' >/dev/null"

echo "--- unreadable forge answers never approve"
reset_run
export STUB_VIEW_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_VIEW_FAIL=0
ok "a failing state read exits 6 with no label call" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"
reset_run
export STUB_VIEW_NONJSON=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_VIEW_NONJSON=0
ok "a non-JSON state read exits 6 with no label call" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"
reset_run
export STUB_DIFF_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_DIFF_FAIL=0
ok "a failing diff read exits 6 with no label call" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"
reset_run
export STUB_LABELS_FAIL=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_LABELS_FAIL=0
ok "a failing label read exits 6 with no label call" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"
reset_run
export STUB_LABELS_NONJSON=1
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_LABELS_NONJSON=0
ok "a non-JSON label read exits 6 with no label call" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"forge-unreadable\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"

echo "--- merged and closed pull requests"
reset_run
export STUB_STATE=merged
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_STATE=open
ok "a merged pull request refuses with exit 4 pull-request-merged" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"pull-request-merged\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"
reset_run
export STUB_STATE=closed
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_STATE=open
ok "a closed pull request refuses with exit 4 pull-request-closed" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"pull-request-closed\" and .approved==false' >/dev/null && [ -z \"\$(label_writes)\" ] && ! labels_has_approved"

echo "--- agent session refusal"
for sig in $SIGNALS; do
  reset_run
  run_with_signal "$sig" ENG-1 --pr 7 --head "$HEAD" --json
  ok "an agent session with $sig refuses with exit 4 agent-session and no forge call" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"agent-session\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"
done
reset_run
clear_args=()
for v in $SIGNALS; do clear_args+=(-u "$v"); done
out=$(env "${clear_args[@]}" CODEX_THREAD_ID=thread-1 CODEX_SANDBOX=1 AI_AGENT=codex ORCA_AGENT_SESSION_ID=session-1 GH_TRY_FAST=1 "$APP" ENG-1 --pr 7 --head "$HEAD" --json 2>"$T/err"); rc=$?
ok "a Codex agent session with CODEX_THREAD_ID, CODEX_SANDBOX, AI_AGENT=codex and ORCA_AGENT_SESSION_ID refuses with exit 4 and no forge call" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"agent-session\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"

echo "--- claim lock held"
reset_run
FACTORY_SF="$SFT" FACTORY_POLICY="$POLF" FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" acquire claim-test-app-ENG-1 other-owner 5
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
FACTORY_SF="$SFT" FACTORY_POLICY="$POLF" FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" release claim-test-app-ENG-1 other-owner
ok "a held claim lock refuses with exit 4 claim-busy and no forge call" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"claim-busy\" and .approved==false' >/dev/null && [ \"\$(gh_calls)\" = 0 ] && ! labels_has_approved"

echo "--- stop signal while taking the claim lock"
cp -p "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl-real.sh"
cat > "$SFT/bin/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "${1:-}" = unlock ] && [ -n "${STUB_SIGNAL_ON_UNLOCK:-}" ]; then
  pid=$PPID
  args=""
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    args=$(ps -o args= -p "$pid" 2>/dev/null || true)
    case "$args" in
      *owner-approve.sh*) kill -s "$STUB_SIGNAL_ON_UNLOCK" "$pid" 2>/dev/null || true; break;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
fi
"$(dirname "$0")/claimctl-real.sh" "$@"
st=$?
if [ "${1:-}" = lock ] && [ -n "${STUB_SIGNAL_ON_LOCK:-}" ]; then
  pid=$PPID
  args=""
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    args=$(ps -o args= -p "$pid" 2>/dev/null || true)
    case "$args" in
      *owner-approve.sh*) kill -s "$STUB_SIGNAL_ON_LOCK" "$pid" 2>/dev/null || true; break;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
fi
exit "$st"
EOS
chmod +x "$SFT/bin/claimctl.sh"
LOCK_DIR="$SFT/state/locks/claim-test-app-ENG-1"
for sig in TERM INT HUP; do
  case "$sig" in
    TERM) want_rc=143;;
    INT) want_rc=130;;
    HUP) want_rc=129;;
  esac
  reset_run
  rm -rf "$LOCK_DIR"
  export STUB_SIGNAL_ON_LOCK=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_ON_LOCK=''
  ok "a $sig signal while taking the claim lock exits $want_rc with one interrupted answer and no lock left" "[ $rc = $want_rc ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .approved==false and .changed==false and .labelLeftBehind==false' >/dev/null && [ ! -d '$LOCK_DIR' ] && [ \"\$(gh_calls)\" = 0 ]"
done
reset_run
FACTORY_SF="$SFT" FACTORY_POLICY="$POLF" FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" acquire claim-test-app-ENG-1 other-owner 5
export STUB_SIGNAL_ON_LOCK=TERM
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
export STUB_SIGNAL_ON_LOCK=''
ok "a TERM signal while taking another run's claim lock exits 143 with one interrupted answer" "[ $rc = 143 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .approved==false' >/dev/null"
ok "a stop signal during a failed claim lock acquisition leaves another run's lock and owner untouched" "[ -d '$LOCK_DIR' ] && [ \"\$(jq -r '.owner // empty' '$LOCK_DIR/owner.json' 2>/dev/null)\" = other-owner ] && [ \"\$(gh_calls)\" = 0 ]"
FACTORY_SF="$SFT" FACTORY_POLICY="$POLF" FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" release claim-test-app-ENG-1 other-owner

echo "--- stop signal during cleanup"
for sig in TERM INT HUP; do
  reset_run
  printf '%s\n' "$HEAD2" > "$STUB_HEAD_FILE"
  export STUB_SIGNAL_ON_UNLOCK=$sig
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  export STUB_SIGNAL_ON_UNLOCK=''
  ok "a $sig signal during cleanup after a changed answer exits 5 with one changed JSON" "[ $rc = 5 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"changed\" and .ok==false and .approved==false and .changed==true and .labelLeftBehind==false' >/dev/null"
  ok "a $sig signal during cleanup after a changed answer leaves no label and releases the lock" "! labels_has_approved && [ -z \"\$(label_writes)\" ] && [ ! -d '$LOCK_DIR' ]"
done
cp -p "$SFT/bin/claimctl-real.sh" "$SFT/bin/claimctl.sh"
rm -f "$SFT/bin/claimctl-real.sh"

echo "--- stop signals while the shared helper scripts are sourced"
for src in lib.sh approval-diff.sh; do
  cp -p "$SFT/bin/$src" "$SFT/bin/$src.orig"
  {
    printf '%s\n' 'if [ "${STUB_SIGNAL_ON_SOURCE:-}" = "'"$src"'" ]; then kill -s "${STUB_SIGNAL_ON_SOURCE_SIGNAL:?}" $$; fi'
    cat "$SFT/bin/$src.orig"
  } > "$SFT/bin/$src"
  for sig in TERM INT HUP; do
    case "$sig" in
      TERM) want_rc=143;;
      INT) want_rc=130;;
      HUP) want_rc=129;;
    esac
    reset_run
    export STUB_SIGNAL_ON_SOURCE=$src STUB_SIGNAL_ON_SOURCE_SIGNAL=$sig
    run_cmd ENG-1 --pr 7 --head "$HEAD" --json
    export STUB_SIGNAL_ON_SOURCE='' STUB_SIGNAL_ON_SOURCE_SIGNAL=''
    ok "a $sig signal while $src is being sourced exits $want_rc with one interrupted answer and no label or lock" "[ $rc = $want_rc ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .approved==false and .changed==false and .labelLeftBehind==false' >/dev/null && ! labels_has_approved && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
  done
  cp -p "$SFT/bin/$src.orig" "$SFT/bin/$src"
  rm -f "$SFT/bin/$src.orig"
done

echo "--- argument validation"
reset_run
# shellcheck disable=SC2034 # used by the ok assertion below
out=$(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE -u CLAUDE_CODE_IS_COWORK \
  -u OPENCODE_SESSION_ID -u OPENCODE_BIN_PATH -u OPENCODE -u AGENT -u AI_AGENT \
  -u CODEX_SANDBOX -u CODEX_CI -u CODEX_THREAD_ID \
  -u ORCA_SESSION_ID -u ORCA_AGENT_SESSION_ID -u ORCA_TASK_ID -u ORCA_DISPATCH_ID -u ORCA_WORKER -u FACTORY_WORKER \
  -u CI -u GITHUB_ACTIONS GH_TRY_FAST=1 "$APP" ENG-1 --pr 7 --head "$HEAD" 2>"$T/err"); rc=$?
ok "missing --json exits 2 with usage on stderr and no stdout" "[ $rc = 2 ] && [ -z \"\$out\" ] && grep -q 'Usage:' '$T/err'"
for bad_case in \
  'badkey|--pr|7|--head|HEAD|--json' \
  'ENG-1|--pr|abc|--head|HEAD|--json' \
  'ENG-1|--pr|0|--head|HEAD|--json' \
  'ENG-1|--pr|7|--head|xyz|--json' \
  'ENG-1|--pr|7|--head|abc|--json' \
  'ENG-1|--pr|7|--head|SHORTHEAD|--json' \
  'ENG-1|--pr|7|--head|UPPERHEAD|--json' \
  'ENG-1|--pr|7|--head|HEAD|--json|--bogus' \
  'ENG-1|--pr|7|--pr|8|--head|HEAD|--json' \
  'ENG-1|--pr|7|--head|HEAD|--json|--json'; do
  IFS='|' read -ra parts <<< "$bad_case"
  args=()
  for p in "${parts[@]}"; do
    case "$p" in
      HEAD) args+=("$HEAD");;
      SHORTHEAD) args+=("${HEAD:0:7}");;
      UPPERHEAD) args+=("$(printf '%s' "$HEAD" | tr 'a-f' 'A-F')");;
      *) args+=("$p");;
    esac
  done
  run_cmd "${args[@]}"
  ok "bad arguments '$bad_case' exit 2 with bad-arguments and usage" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\" and .ok==false' >/dev/null && grep -q 'Usage:' '$T/err' && [ \"\$(gh_calls)\" = 0 ]"
done
reset_run
printf '%s\n' "$HEAD64" > "$STUB_HEAD_FILE"
claim_set '.awaitingHead="'"$HEAD64"'"'
run_cmd ENG-1 --pr 7 --head "$HEAD64" --json
ok "a 64 character lowercase head is still accepted and approved" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e --arg h '$HEAD64' '.code==\"approved\" and .approved==true and .head==\$h' >/dev/null"

echo "--- switch agreement with status.sh"
switch_case() { # LABEL EXPECTED POLICY_FILTER
  local label=$1 expected=$2 filter=$3
  reset_run
  policy_set "$filter"
  "$SFT/bin/status.sh" --json --sf "$SFT" > "$T/status-out" 2>"$T/status-err"; src=$?
  run_cmd ENG-1 --pr 7 --head "$HEAD" --json
  local status_approve owner_code
  status_approve=$(jq -r '.actions.approve' "$T/status-out" 2>/dev/null || echo missing)
  owner_code=$(printf '%s' "$out" | jq -r '.code // empty' 2>/dev/null || echo missing)
  ok "status.sh exits 0 for $label" "[ $src = 0 ]"
  ok "status.sh reports actions.approve $expected for $label" "[ '$status_approve' = '$expected' ]"
  if [ "$expected" = true ]; then
    ok "owner-approve.sh succeeds rather than refusing for $label" "[ $rc = 0 ] && [ '$owner_code' = approved ]"
  else
    ok "owner-approve.sh refuses and never approves for $label" "[ $rc != 0 ] && [ '$owner_code' != approved ]"
  fi
  if [ "$owner_code" != policy-unreadable ]; then
    if [ "$status_approve" = true ]; then
      ok "status.sh actions.approve true agrees with owner-approve.sh proceeding past the switch for $label" "[ '$owner_code' != switch-off ]"
    else
      ok "status.sh actions.approve false agrees with owner-approve.sh switch-off answer for $label" "[ '$owner_code' = switch-off ]"
    fi
  fi
}

switch_case "boolean true" true '.dashboard.actions.approve=true'
switch_case "boolean false" false '.dashboard.actions.approve=false'
switch_case "absent key" false 'del(.dashboard.actions.approve)'
switch_case "string true" false '.dashboard.actions.approve="true"'
switch_case "non-object dashboard" false '.dashboard="off"'
switch_case "non-object actions" false '.dashboard.actions="on"'

reset_run
printf '{not json\n' > "$POLF"
"$SFT/bin/status.sh" --json --sf "$SFT" > "$T/status-out" 2>"$T/status-err"; src=$?
run_cmd ENG-1 --pr 7 --head "$HEAD" --json
status_approve=$(jq -r '.actions.approve' "$T/status-out" 2>/dev/null || echo missing)
owner_code=$(printf '%s' "$out" | jq -r '.code // empty' 2>/dev/null || echo missing)
ok "status.sh exits 0 for an unreadable policy" "[ $src = 0 ]"
ok "status.sh reports actions.approve false for an unreadable policy" "[ '$status_approve' = false ]"
ok "owner-approve.sh reports policy-unreadable and never approves for an unreadable policy" "[ $rc = 3 ] && [ '$owner_code' = policy-unreadable ]"
ok "status.sh is never true when owner-approve.sh does not reach the switch for an unreadable policy" "[ '$status_approve' = false ]"
reset_run

for guard in '.dashboard | type) == "object"' '.dashboard.actions | type) == "object"' '.dashboard.actions.approve == true'; do
  ok "owner-approve.sh switch filter contains $guard" "grep -Fq -- '$guard' '$D/bin/owner-approve.sh'"
  ok "status.sh approve clause contains $guard" "grep -Fq -- '$guard' '$D/bin/status.sh'"
done

echo "--- contract documents"
DOC="$D/docs/OWNER-APPROVE-JSON.md"
ok "docs/OWNER-APPROVE-JSON.md exists and links STATUS-JSON.md" "[ -f '$DOC' ] && grep -Fq '[STATUS-JSON.md](STATUS-JSON.md)' '$DOC'"
for code in approved already-approved bad-arguments policy-unreadable claim-unreadable switch-off agent-session wrong-stage wrong-pull-request wrong-repository bot-merge-off pull-request-merged pull-request-closed claim-busy changed forge-unreadable label-left-behind interrupted; do
  ok "the contract documents code $code" "grep -Fq -- '$code' '$DOC'"
done
for ec in 143 130 129; do
  ok "the contract lists exit code $ec with interrupted" "grep -Eq '\\| $ec \\|[^|]*interrupted' '$DOC'"
done
ok "the contract says --head must be a full lowercase commit" "grep -Fq 'must be a full lowercase commit' '$DOC'"
ok "the contract says a short or uppercase --head is refused" "grep -Fq 'short or uppercase commit is refused' '$DOC'"
ok "the contract says signals are ignored once the approval is final" "grep -Fq 'Once the approval is final' '$DOC' && grep -Fq 'TERM\`, \`INT\` and \`HUP\` are ignored' '$DOC'"
ok "the contract says signals are ignored while writing an answer and during cleanup" "grep -Fq 'at the start of writing an answer and of the exit cleanup' '$DOC'"
ok "the contract says the traps are installed before the helper scripts are sourced" "grep -Fq 'traps are installed after argument validation' '$DOC' && grep -Fq 'before \`bin/lib.sh\` and \`bin/approval-diff.sh\` are sourced' '$DOC'"
for sig in $SIGNALS; do
  ok "the contract names agent signal $sig" "grep -Fq -- '$sig' '$DOC'"
done
ok "the contract lists the log line fields and says what the signals cannot stop" "grep -Fq 'ticket' '$DOC' && grep -Fq 'repository' '$DOC' && grep -Fq 'pullRequest' '$DOC' && grep -Fq 'head' '$DOC' && grep -Fq 'diffSha' '$DOC' && grep -Fq 'cannot stop a bot that unsets the variables' '$DOC' && grep -Fq 'not proof that a person pressed it' '$DOC'"
ok "docs/playbook/merge.md says bots must never run the command" "grep -Ei 'bots must never run .*owner-approve\\.sh' '$D/docs/playbook/merge.md' >/dev/null"
ok "docs/guide/merge.md says bots must never run the command" "grep -Ei 'bots must never run .*owner-approve\\.sh' '$D/docs/guide/merge.md' >/dev/null"
ok "docs/POLICY.md documents dashboard.actions.approve" "grep -Fq 'dashboard.actions.approve' '$D/docs/POLICY.md'"
ok "docs/GLOSSARY.md documents dashboard.actions.approve" "grep -Fq 'dashboard.actions.approve' '$D/docs/GLOSSARY.md'"
ok "docs/STATUS-JSON.md documents the owner-approve feature" "grep -Fq 'owner-approve' '$D/docs/STATUS-JSON.md'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
