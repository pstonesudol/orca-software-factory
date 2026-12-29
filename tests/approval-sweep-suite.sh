#!/bin/bash
# tests/approval-sweep-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-approvals.sh, automations/approval-sweep.txt and
# automations/create-automations.sh: an approval signal wakes the sweep only for a covered
# awaiting-approval claim with allowBotMerge true; no writes, minimal PATH, exclusion by
# policy key and owner/repo, and the approval automation command.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-approval-sweep.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/labels"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
export STUB_LABELS_DIR="$T/labels"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case " $* " in
    *" --json state "*)
      if [ -n "${STUB_STATE_FAIL_PR:-}" ] && [ "$3" = "$STUB_STATE_FAIL_PR" ]; then echo "gh: simulated view failure" >&2; exit 1; fi
      echo '{"state":"open"}'; exit 0;;
    *" --json labels "*)
      if [ "${STUB_LABELS_FAIL:-0}" = 1 ]; then echo "gh: simulated labels read failure" >&2; exit 1; fi
      repo="$5"
      if [ -n "${STUB_LABELS_DIR:-}" ] && [ -f "$STUB_LABELS_DIR/${repo//\//__}" ]; then
        cat "$STUB_LABELS_DIR/${repo//\//__}"
      else
        echo '{"labels":'"${STUB_LABELS_JSON:-[]}"'}'
      fi
      exit 0;;
  esac
fi
if [ "$1" = api ]; then
  case "$2" in
    repos/*/rules/branches/*)
      if [ "${STUB_RULES_STRICT:-0}" = 1 ]; then echo '[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]'; else echo '[]'; fi
      exit 0;;
    repos/*/branches/*/protection) echo '{"required_status_checks":{"strict":false}}'; exit 0;;
  esac
fi
if [ "$1" = api ] && [ "$2" = user ]; then
  if [ "${STUB_WHOAMI_FAIL:-0}" = 1 ]; then echo "gh: simulated user read failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_WHOAMI:-owner}"; exit 0
fi
if [ "$1" = api ] && [[ "$2" = repos/*/issues/*/comments ]]; then
  if [ "${STUB_COMMENTS_FAIL:-0}" = 1 ]; then echo "gh: simulated comments read failure" >&2; exit 1; fi
  printf '%s' "${STUB_COMMENTS_JSON:-[]}" | jq -c '.[]'
  exit 0
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "automations create") exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .merge.allowBotMerge=true | del(.repositories["Test App"].allowBotMerge) | .linear.excludedProjects=[]' "$P" > "$T/p" && mv "$T/p" "$P"
cp "$P" "$T/policy.base"

defaults() {
  unset STUB_LABELS_FAIL STUB_WHOAMI_FAIL STUB_COMMENTS_FAIL STUB_LABELS_JSON STUB_COMMENTS_JSON
  export STUB_LABELS_JSON='[]' STUB_WHOAMI=owner STUB_COMMENTS_JSON='[]'
  rm -rf "$STUB_LABELS_DIR"; mkdir -p "$STUB_LABELS_DIR"
}
reset_policy() { cp "$T/policy.base" "$P"; }
clear_claims() { rm -rf "$SF/state/claims"; }
awaiting() {
  mkdir -p "$SF/state/claims/test-app/ENG-1"
  printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
}
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-approvals.sh" > "$T/out" 2> "$T/err" || rc=$?; }

defaults; clear_claims
run
ok "no claims at all exits 1 with empty stderr and no gh call" "[ $rc = 1 ] && [ ! -s '$T/err' ] && ! grep -q '^gh ' '$STUB_LOG'"

defaults; clear_claims; awaiting
run
ok "awaiting claim with no label and no comment exits 1 after reading labels and comments" "[ $rc = 1 ] && grep -q 'pr view 7 -R acme/test-app --json labels' '$STUB_LOG' && grep -q 'repos/acme/test-app/issues/7/comments' '$STUB_LOG'"

defaults; clear_claims; awaiting
run STUB_LABELS_JSON='["merge-approved"]'
ok "merge-approved label exits 0" "[ $rc = 0 ]"

defaults; clear_claims; awaiting
run STUB_COMMENTS_JSON='[{"author":"owner","body":"/merge","createdAt":"2026-01-01T00:00:00Z"}]'
ok "owner /merge comment after awaitingSince exits 0" "[ $rc = 0 ]"

defaults; clear_claims; awaiting
run STUB_COMMENTS_JSON='[{"author":"owner","body":"/merge","createdAt":"2024-01-01T00:00:00Z"}]'
ok "/merge comment before awaitingSince exits 1" "[ $rc = 1 ]"

defaults; clear_claims; awaiting
run STUB_COMMENTS_JSON='[{"author":"someone","body":"/merge","createdAt":"2026-01-01T00:00:00Z"}]'
ok "/merge comment from someone other than the owner exits 1" "[ $rc = 1 ]"

defaults; clear_claims
mkdir -p "$SF/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
run STUB_LABELS_JSON='["merge-approved"]'
ok "claim in another stage with merge-approved label exits 1 and makes no gh call" "[ $rc = 1 ] && ! grep -q '^gh ' '$STUB_LOG'"

defaults; clear_claims; awaiting
jq '.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_LABELS_JSON='["merge-approved"]'
ok "enabled false exits 1 with no gh call" "[ $rc = 1 ] && ! grep -q '^gh ' '$STUB_LOG'"
reset_policy

defaults; clear_claims; awaiting
"$SF/bin/lock.sh" acquire install test-owner >/dev/null 2>&1
run STUB_LABELS_JSON='["merge-approved"]'
release_rc=0; "$SF/bin/lock.sh" release install test-owner >/dev/null 2>&1 || release_rc=$?
ok "install lock held exits 1 with a reason on stderr and no gh call" "[ $release_rc = 0 ] && [ $rc = 1 ] && [ -s '$T/err' ] && grep -q 'install' '$T/err' && ! grep -q '^gh ' '$STUB_LOG'"

defaults; clear_claims; awaiting
run STUB_LABELS_FAIL=1
ok "failed labels read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-approvals.sh)' '$T/err'"

defaults; clear_claims; awaiting
run STUB_COMMENTS_FAIL=1
ok "failed comments read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-approvals.sh)' '$T/err'"

defaults; clear_claims; awaiting
jq '.merge.allowBotMerge=false' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_LABELS_JSON='["merge-approved"]'
ok "global allowBotMerge false exits 1 with a reason on stderr and no gh call" "[ $rc = 1 ] && [ -s '$T/err' ] && grep -q 'allowBotMerge' '$T/err' && ! grep -q '^gh ' '$STUB_LOG'"

defaults; clear_claims; awaiting
jq '.repositories["Test App"].allowBotMerge=false' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_LABELS_JSON='["merge-approved"]'
ok "repository allowBotMerge false exits 1 with a reason on stderr and no gh call" "[ $rc = 1 ] && [ -s '$T/err' ] && grep -q 'allowBotMerge' '$T/err' && ! grep -q '^gh ' '$STUB_LOG'"
reset_policy

defaults; clear_claims; awaiting
ST="$SF/state/claims/test-app/ENG-1/state.json"
BEFORE=$(shasum "$ST" | cut -d' ' -f1)
run STUB_LABELS_JSON='["merge-approved"]'
AFTER=$(shasum "$ST" | cut -d' ' -f1)
ok "read only: a run that exits 0 leaves the claim state unchanged and makes no write call" "[ $rc = 0 ] && [ '$BEFORE' = '$AFTER' ] && ! grep -Eq '(label (add|remove)|pr comment|pr merge|linear (comment|status))' '$STUB_LOG'"
defaults; clear_claims; awaiting
ST="$SF/state/claims/test-app/ENG-1/state.json"
BEFORE=$(shasum "$ST" | cut -d' ' -f1)
run
AFTER=$(shasum "$ST" | cut -d' ' -f1)
ok "read only: a run that exits 1 leaves the claim state unchanged and makes no write call" "[ $rc = 1 ] && [ '$BEFORE' = '$AFTER' ] && ! grep -Eq '(label (add|remove)|pr comment|pr merge|linear (comment|status))' '$STUB_LOG'"

defaults; clear_claims; awaiting
system_tools_without_gh "$T/nogh"
minimal() {
  mrc=0; : > "$STUB_LOG"
  env -i HOME="$HOME" PATH="$T/nogh" PRECHECK_EXTRA_PATH="$T/stub:/opt/homebrew/bin" STUB_LOG="$STUB_LOG" STUB_WHOAMI=owner STUB_COMMENTS_JSON='[]' STUB_LABELS_JSON="$1" "$SF/precheck-approvals.sh" > "$T/out" 2> "$T/err" || mrc=$?
}
minimal '["merge-approved"]'
ok "minimal PATH reproduces the merge-approved label wake (exit 0)" "[ $mrc = 0 ]"
minimal '[]'
ok "minimal PATH reproduces the no-signal skip (exit 1)" "[ $mrc = 1 ]"

defaults; clear_claims; reset_policy
jq '.repositories["Second App"] = (.repositories["Test App"] | .github="acme/second-app" | .slug="second-app") | .linear.projects += ["Second App"]' "$P" > "$T/p" && mv "$T/p" "$P"
mkdir -p "$SF/state/claims/test-app/ENG-1" "$SF/state/claims/second-app/ENG-2"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
printf '%s\n' '{"issue":"ENG-2","repo":"acme/second-app","stage":"awaiting-approval","prNumber":8,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/second-app/ENG-2/state.json"
printf '%s\n' '{"labels":[]}' > "$STUB_LABELS_DIR/acme__test-app"
printf '%s\n' '{"labels":["merge-approved"]}' > "$STUB_LABELS_DIR/acme__second-app"
run
ok "two repositories: only the second with merge-approved exits 0 and the second repository is read" "[ $rc = 0 ] && grep -q 'pr view 8 -R acme/second-app --json labels' '$STUB_LOG'"

openchamber_policy() {
  jq --arg ex "$1" '.repositories["OpenChamber"] = (.repositories["Test App"] | .github="acme/openchamber" | .slug="openchamber") | .linear.projects += ["OpenChamber"] | .linear.excludedProjects=[$ex]' "$T/policy.base" > "$T/p" && mv "$T/p" "$P"
}
openchamber_claim() {
  clear_claims; defaults
  mkdir -p "$SF/state/claims/openchamber/ENG-9"
  printf '%s\n' '{"issue":"ENG-9","repo":"acme/openchamber","stage":"awaiting-approval","prNumber":5,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/openchamber/ENG-9/state.json"
  printf '%s\n' '{"labels":["merge-approved"]}' > "$STUB_LABELS_DIR/acme__openchamber"
}

openchamber_policy "OpenChamber"; openchamber_claim
run
ok "excluded project key OpenChamber exits 1 and no gh call names its repository" "[ $rc = 1 ] && ! grep -q 'acme/openchamber' '$STUB_LOG'"

openchamber_policy "acme/openchamber"; openchamber_claim
run
ok "excluded owner/repo acme/openchamber exits 1 and no gh call names it" "[ $rc = 1 ] && ! grep -q 'acme/openchamber' '$STUB_LOG'"

openchamber_policy "acme/openchamber"; openchamber_claim
mkdir -p "$SF/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
printf '%s\n' '{"labels":["merge-approved"]}' > "$STUB_LABELS_DIR/acme__test-app"
run
ok "excluded owner/repo is skipped while a non-excluded repository with a label exits 0" "[ $rc = 0 ] && ! grep -q 'acme/openchamber' '$STUB_LOG' && grep -q 'acme/test-app' '$STUB_LOG'"

reset_policy
: > "$STUB_LOG"
(cd "$SF" && bash prompts/create-automations.sh) > "$T/create.out" 2> "$T/create.err"; create_rc=$?
app_count=$(grep -c 'Factory approval sweep' "$STUB_LOG")
approval_cmd=$(grep -F 'Factory approval sweep' "$STUB_LOG")
prompt_text=$(cat "$SF/prompts/approval-sweep.txt")
flags_ok=0
if [ "$create_rc" = 0 ] && [ "$app_count" = 1 ] && printf '%s\n' "$approval_cmd" | grep -qF -- "--name Factory approval sweep --trigger * * * * * --bot Factory Lead --agent opencode --runs-in new --results-to chat --precheck $SF/bin/sweep.sh approvals --precheck-timeout 600 --prompt "; then flags_ok=1; fi
ok "create-automations.sh builds exactly one Factory approval sweep automation with every flag" "[ $flags_ok = 1 ]"
prompt_ok=0
if [ "$app_count" = 1 ] && printf '%s\n' "$approval_cmd" | grep -qF -- "$prompt_text"; then prompt_ok=1; fi
ok "the approval automation prompt text comes from prompts/approval-sweep.txt" "[ $prompt_ok = 1 ]"

ok "setup/init.sh installed executable precheck-approvals.sh and prompts/approval-sweep.txt" "[ -x '$SF/precheck-approvals.sh' ] && [ -f '$SF/prompts/approval-sweep.txt' ]"
ok "installed prompt names approvals.sh, FACTORY_PROJECT and bin/projects.sh" "grep -qF 'approvals.sh' '$SF/prompts/approval-sweep.txt' && grep -qF 'FACTORY_PROJECT' '$SF/prompts/approval-sweep.txt' && grep -qF 'bin/projects.sh' '$SF/prompts/approval-sweep.txt'"
dash_found=0
LC_ALL=C grep -q $'\xe2\x80\x94' "$SF/prompts/approval-sweep.txt" && dash_found=1
LC_ALL=C grep -q $'\xe2\x80\x93' "$SF/prompts/approval-sweep.txt" && dash_found=1
ok "installed prompt contains no em dash or en dash" "[ $dash_found = 0 ]"

openchamber_policy "OpenChamber"
: > "$STUB_LOG"
(cd "$SF" && bash prompts/create-automations.sh) > "$T/create2.out" 2> "$T/create2.err"
approval_cmd2=$(grep -F 'Factory approval sweep' "$STUB_LOG")
neutral_ok=0
if printf '%s\n' "$approval_cmd2" | grep -qF 'Factory approval sweep' && ! printf '%s\n' "$approval_cmd2" | grep -qi 'openchamber'; then neutral_ok=1; fi
ok "created approval automation command names no excluded project or owner/repo" "[ $neutral_ok = 1 ]"

echo "--- DEV-585: approvals.sh dispatches one batch, falls back on exit 8 and keeps --dry read only"
cp "$SF/bin/clear-approval.sh" "$T/clear.real"
cp "$SF/bin/approval.sh" "$T/approval.real"
cat > "$SF/bin/clear-approval.sh" <<'EOS'
#!/bin/bash
echo "clear $*" >> "$STUB_LOG"
exit 0
EOS
cat > "$SF/bin/approval.sh" <<'EOS'
#!/bin/bash
echo "approval $*" >> "$STUB_LOG"
if [ -n "${STUB_APPROVAL_BLOCK:-}" ] && [ "$1" = "$STUB_APPROVAL_BLOCK" ]; then
  : > "$STUB_APPROVAL_BLOCK_STARTED"
  i=0
  while [ ! -f "$STUB_APPROVAL_BLOCK_RELEASE" ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
fi
echo "label merge-approved"
exit 0
EOS
cat > "$SF/bin/merge-batch.sh" <<'EOS'
#!/bin/bash
echo "merge-batch $*" >> "$STUB_LOG"
while IFS= read -r line; do echo "input $line" >> "$STUB_LOG"; done
exit "${STUB_MERGE_BATCH_RC:-0}"
EOS
cat > "$SF/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "single-merge $*" >> "$STUB_LOG"
exit 0
EOS
cat > "$SF/bin/finish.sh" <<'EOS'
#!/bin/bash
echo "finish $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SF/bin/clear-approval.sh" "$SF/bin/approval.sh" "$SF/bin/merge-batch.sh" "$SF/bin/merge.sh" "$SF/bin/finish.sh"
batch_claims() {
  rm -rf "$SF/state/claims"; mkdir -p "$SF/state/claims/test-app/ENG-1" "$SF/state/claims/test-app/ENG-2"
  printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"awaiting-approval","prNumber":5,"mergeSubject":"One (#5)","awaitingSince":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
  printf '%s\n' '{"issue":"ENG-2","repo":"acme/test-app","stage":"awaiting-approval","prNumber":6,"mergeSubject":"Two (#6)","awaitingSince":"2026-01-01T00:01:00Z"}' > "$SF/state/claims/test-app/ENG-2/state.json"
}
wait_for_log() { # N PATTERN
  local i=0 c=0
  while [ $i -lt 200 ]; do
    c=$(grep -c "$2" "$STUB_LOG" 2>/dev/null || true)
    [ "$c" -ge "$1" ] && return 0
    /bin/sleep 0.05; i=$((i+1))
  done
  return 1
}
cp "$T/policy.base" "$P"
jq '.merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true' "$P" > "$T/pb" && mv "$T/pb" "$P"
batch_claims; : > "$STUB_LOG"
GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/adry" 2>&1 </dev/null
ok "approvals.sh --dry with batching on and two approved claims prints one batch plan and launches nothing" "grep -q 'WOULD batch merge 2 candidates via .*merge-batch.sh: ENG-1 PR 5, ENG-2 PR 6' '$T/adry' && ! grep -q '^merge-batch' '$STUB_LOG' && ! grep -q '^single-merge' '$STUB_LOG'"
rm -rf "$SF/state/claims/test-app/ENG-2"; : > "$STUB_LOG"
GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/adry1" 2>&1 </dev/null
ok "approvals.sh --dry with one approved claim keeps the single merge plan" "grep -q 'WOULD merge ENG-1 PR 5: approved via label merge-approved' '$T/adry1' && ! grep -q 'WOULD batch merge' '$T/adry1' && ! grep -q '^merge-batch' '$STUB_LOG'"
batch_claims; jq '.merge.batch.enabled=false' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/adryoff" 2>&1 </dev/null
ok "approvals.sh --dry with the batch switch off lists two single merges" "grep -q 'WOULD merge ENG-1 PR 5' '$T/adryoff' && grep -q 'WOULD merge ENG-2 PR 6' '$T/adryoff' && ! grep -q 'WOULD batch merge' '$T/adryoff'"
batch_claims; jq '.merge.batch={enabled:true,maxSize:5}' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
STUB_RULES_STRICT=1 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/adrystrict" 2>&1 </dev/null
ok "approvals.sh --dry with a strict base branch reports batching off and plans single merges" "grep -q 'batching off: main still requires branches to be up to date' '$T/adrystrict' && grep -q 'WOULD merge ENG-1 PR 5' '$T/adrystrict' && ! grep -q 'WOULD batch merge' '$T/adrystrict'"
batch_claims; : > "$STUB_LOG"
STUB_MERGE_BATCH_RC=0 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/abatch" 2>&1 </dev/null
wait_for_log 3 'input ENG-'
ok "two approved claims launch one background merge-batch.sh carrying both candidates and no per-PR merge" "grep -q '^merge-batch' '$STUB_LOG' && [ \"\$(grep -c '^merge-batch' '$STUB_LOG')\" = 1 ] && grep -q '^input ENG-1	5	One (#5)\$' '$STUB_LOG' && grep -q '^input ENG-2	6	Two (#6)\$' '$STUB_LOG' && ! grep -q '^single-merge' '$STUB_LOG'"
batch_claims; : > "$STUB_LOG"
STUB_MERGE_BATCH_RC=8 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/abatch8" 2>&1 </dev/null
wait_for_log 2 '^single-merge '
ok "a batch exit 8 falls back to both single merges and finishes" "grep -q '^merge-batch' '$STUB_LOG' && [ \"\$(grep -c '^single-merge ' '$STUB_LOG')\" = 2 ] && wait_for_log 2 '^finish ' && grep -q '^single-merge ENG-1 5 One (#5)\$' '$STUB_LOG' && grep -q '^single-merge ENG-2 6 Two (#6)\$' '$STUB_LOG'"

echo "--- F6: approvals.sh launches approved claims without loss when a later read fails"
batch_claims; jq '.merge.batch.enabled=false' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
f6rc=0
STUB_STATE_FAIL_PR=6 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/af6off" 2>&1 </dev/null || f6rc=$?
wait_for_log 1 '^single-merge ENG-1 5 One (#5)$'; /bin/sleep 0.2
ok "F6 switch off: first approved claim is launched before the second cr_view fails" "[ $f6rc = 2 ] && grep -q '^single-merge ENG-1 5 One (#5)$' '$STUB_LOG' && [ \"\$(grep -c '^single-merge ' '$STUB_LOG')\" = 1 ] && ! grep -q '^merge-batch' '$STUB_LOG'"
batch_claims; cp "$T/policy.base" "$P"
jq '.merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
f6rc=0
STUB_STATE_FAIL_PR=6 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/af6on" 2>&1 </dev/null || f6rc=$?
wait_for_log 1 '^single-merge ENG-1 5 One (#5)$'; /bin/sleep 0.2
ok "F6 switch on: the collected first claim is launched on the single path when the second cr_view fails" "[ $f6rc = 2 ] && grep -q '^single-merge ENG-1 5 One (#5)$' '$STUB_LOG' && [ \"\$(grep -c '^single-merge ' '$STUB_LOG')\" = 1 ] && ! grep -q '^merge-batch' '$STUB_LOG'"
batch_claims; jq '.merge.batch.enabled=false' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
f6rc=0
STUB_STATE_FAIL_PR=6 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/af6dry" 2>&1 </dev/null || f6rc=$?
/bin/sleep 0.2
ok "F6 dry run starts nothing even after an approved claim when the next read fails" "[ $f6rc = 2 ] && ! grep -q '^single-merge' '$STUB_LOG' && ! grep -q '^merge-batch' '$STUB_LOG'"
batch_claims; jq '.merge.batch.enabled=false' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
f20rc=0
STUB_STATE_FAIL_PR=6 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/af20off" 2>&1 </dev/null || f20rc=$?
ok "F20 dry with the batch switch off prints WOULD merge for ENG-1 before the ENG-2 read fails and exits 2" "[ $f20rc = 2 ] && grep -q 'WOULD merge ENG-1 PR 5: approved via label merge-approved' '$T/af20off' && ! grep -q 'WOULD merge ENG-2' '$T/af20off'"
batch_claims; cp "$T/policy.base" "$P"
jq '.merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
f20rc=0
STUB_STATE_FAIL_PR=6 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/af20on" 2>&1 </dev/null || f20rc=$?
ok "F20 dry with batching on still prints what was found for ENG-1 before the ENG-2 read fails and exits 2" "[ $f20rc = 2 ] && grep -q 'WOULD merge ENG-1 PR 5: approved via label merge-approved' '$T/af20on' && ! grep -q 'WOULD merge ENG-2' '$T/af20on' && ! grep -q '^merge-batch' '$STUB_LOG'"
batch_claims; cp "$T/policy.base" "$P"
jq '.merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true' "$P" > "$T/pb" && mv "$T/pb" "$P"; : > "$STUB_LOG"
rm -f "$T/block-started" "$T/block-release"
f6rc=0
STUB_APPROVAL_BLOCK=ENG-2 STUB_APPROVAL_BLOCK_STARTED="$T/block-started" STUB_APPROVAL_BLOCK_RELEASE="$T/block-release" GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/af6sig" 2>&1 </dev/null &
f6pid=$!
i=0; while [ $i -lt 400 ] && [ ! -f "$T/block-started" ]; do /bin/sleep 0.05; i=$((i+1)); done
kill -TERM "$f6pid" 2>/dev/null || true
: > "$T/block-release"
wait "$f6pid" || f6rc=$?
wait_for_log 1 '^single-merge ENG-1 5 One (#5)$'; /bin/sleep 0.2
ok "F6 a signal after a claim was collected launches the collected claim once on the single path" "[ $f6rc = 143 ] && grep -q '^single-merge ENG-1 5 One (#5)$' '$STUB_LOG' && [ \"\$(grep -c '^single-merge ' '$STUB_LOG')\" = 1 ] && ! grep -q '^merge-batch' '$STUB_LOG'"
cp "$T/policy.base" "$P"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
