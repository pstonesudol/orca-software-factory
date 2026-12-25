#!/bin/bash
# tests/score-pr-suite.sh [REPO_DIR]
# Stub suite for bin/score-pr.sh and the built-in model family defaults in bin/lib.sh:
# every real model id the factory uses today has a known family and a judge from another known family,
# claude/ model ids score under the built-in defaults, the claim record's stage models win over the
# factory log, --builder-model still overrides both, an unknown model still fails loudly without
# writing a score line, the policy family branch is unchanged, and scoring makes no forge write call.
# Uses temp dirs and a fake HOME only; no network, no real HOME.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-score-pr.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "pr view"*statusCheckRollup*)
    echo '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'; exit 0;;
  "pr view"*)
    echo '{"number":5,"title":"Test pull request","body":"Body","state":"merged","headBranch":"factory/ENG-1","headSha":"abc123","baseBranch":"main","mergedAt":"2026-01-01T00:00:00Z","mergeCommitSha":"def456","files":[]}'
    exit 0;;
  "pr diff"*) echo "diff --git a b"; exit 0;;
  "api repos/"*"/comments"*)
    if [ -n "${STUB_REVIEW_BODY:-}" ]; then
      jq -nc --arg b "$STUB_REVIEW_BODY" '{id:1,author:"factory-bot",authorIsBot:true,body:$b,createdAt:"2026-01-01T00:00:00Z"}'
    fi
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    echo '{"result":{"issue":{"identifier":"ENG-1","title":"Fix scores","state":{"name":"Done"},"labels":[],"description":"Ticket body"},"comments":[]}}';;
  "worktree create")
    shift 2; _repo=""; _name=""
    while [ $# -gt 0 ]; do case "$1" in --repo) _repo=${2#name:};; --name) _name=$2;; esac; shift; done
    _p="$HOME/orca/workspaces/$_repo/$_name"; mkdir -p "$_p"
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$_p";;
  "worktree set") :;;
  "worktree rm")
    shift 2
    while [ $# -gt 0 ]; do case "$1" in --worktree) rm -rf "${2#path:}";; esac; shift; done;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls"; : > "$STUB_LOG"

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1 || { echo "init failed"; exit 2; }

set_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
claim() { mkdir -p "$SF/state/claims/test-app/ENG-1"; printf '%s\n' "$1" > "$SF/state/claims/test-app/ENG-1/state.json"; }
clear_run_state() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$SF/logs/scores.jsonl"; }
libfn() { # FUNC ARG
  ( cd "$D/bin" && FACTORY_READONLY=1 FACTORY_SF="$SF" FACTORY_PROJECT="Test App" bash -c '. ./lib.sh; "$1" "$2"' _ "$1" "$2" )
}
no_forge_writes() {
  ! grep -qE '^gh (pr (edit|comment|merge|label|create)|label )' "$STUB_LOG" \
    && ! grep -qE '^orca linear (comment|label|status)' "$STUB_LOG"
}

echo "--- built-in family defaults cover every real model id the factory uses today"
# Keep this list in sync with the real model ids the live policy uses in models and ideas.models.
# A newly adopted model must be added here so a missing family fails this suite.
REAL_MODELS="claude-agent/claude-fable-5-2 claude-agent/claude-haiku-4-5-20251001 claude-agent/claude-opus-5 claude-agent/claude-sonnet-5 claude/claude-opus-5-6 claude/claude-sonnet-5-6 opencode-go/deepseek-v4-pro opencode-go/deepseek-v4.1-flash"
for m in $REAL_MODELS; do
  f=$(libfn builtin_model_family "$m")
  ok "known family: $m has a built-in family" "[ -n \"$f\" ]"
  j=$(libfn builtin_judge_for "$f")
  jf=$(libfn builtin_model_family "$j")
  ok "another family judges $m (builder $f, judge $j family $jf)" "[ -n \"$j\" ] && [ -n \"$jf\" ] && [ \"$jf\" != \"$f\" ]"
done
f=$(libfn builtin_model_family "vendor/unknown-1")
ok "an unknown model id has no built-in family and is never guessed" "[ -z \"$f\" ]"
f=$(libfn builtin_model_family "")
ok "an empty model id has no built-in family" "[ -z \"$f\" ]"
f=$(libfn builtin_model_family "claude/")
ok "a bare claude/ prefix with no model is still the claude family" "[ \"$f\" = claude ]"

echo "--- claude/claude-sonnet-5-6 and claude/claude-opus-5-6 get a review-quality score under the defaults"
set_policy '.scoring={enabled:false} | .forbiddenProviders=[]'
for m in claude/claude-sonnet-5-6 claude/claude-opus-5-6; do
  claim "$(jq -nc --arg m "$m" '{issue:"ENG-1",stage:"review",botModel:$m}')"
  clear_run_state
  STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 --dry --only review-quality > "$T/out" 2> "$T/err"; rc=$?
  ok "review-quality with botModel $m prints builder and judge" "[ $rc = 0 ] && grep -q \"builder(Code Reviewer)=$m judge=opencode-go/deepseek-v4.1-flash\" '$T/out'"
  ok "review-quality with botModel $m reports no unknown family" "! grep -q 'unknown or ambiguous builder family' '$T/err' '$T/out'"
done

echo "--- the claim record supplies the developer, QA and architect models when the log has no ticket line"
claim '{"issue":"ENG-1","stage":"dev","devModel":"claude-agent/claude-opus-5","qaModel":"opencode-go/deepseek-v4-pro","architectModel":"opencode-go/deepseek-v4.1-flash"}'
clear_run_state
"$SF/bin/score-pr.sh" 5 --dry --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "score-pr --dry with an empty log resolves the developer model from the claim record" "[ $rc = 0 ] && grep -q 'builder(Developer)=claude-agent/claude-opus-5' '$T/out' && ! grep -q 'unknown or ambiguous builder family' '$T/err'"
ok "the builders line carries all three stage models from the claim record" "grep ': builders ' '$T/out' | sed 's/^.*: builders //' | jq -e '.developer==\"claude-agent/claude-opus-5\" and .qa_validator==\"opencode-go/deepseek-v4-pro\" and .architect==\"opencode-go/deepseek-v4.1-flash\"' >/dev/null"

echo "--- the claim record wins over the factory log"
claim '{"issue":"ENG-1","stage":"dev","devModel":"claude-agent/claude-opus-5"}'
clear_run_state
printf '%s\n' '{"issue":"ENG-1","stage":"dev","result":"worker started vendor/stale-1"}' > "$SF/logs/factory.jsonl"
"$SF/bin/score-pr.sh" 5 --dry --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "a claim devModel overrides a stale log line for the same ticket" "[ $rc = 0 ] && grep -q 'builder(Developer)=claude-agent/claude-opus-5' '$T/out'"

echo "--- the factory log still supplies the model when the claim has none"
claim '{"issue":"ENG-1","stage":"dev"}'
clear_run_state
printf '%s\n' '{"issue":"ENG-1","stage":"dev","result":"worker started claude-agent/claude-sonnet-5"}' > "$SF/logs/factory.jsonl"
"$SF/bin/score-pr.sh" 5 --dry --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "the log fallback supplies the developer model when the claim has no devModel" "[ $rc = 0 ] && grep -q 'builder(Developer)=claude-agent/claude-sonnet-5' '$T/out'"

echo "--- --builder-model overrides both the claim record and the log"
claim '{"issue":"ENG-1","stage":"dev","devModel":"claude-agent/claude-opus-5"}'
clear_run_state
printf '%s\n' '{"issue":"ENG-1","stage":"dev","result":"worker started claude-agent/claude-sonnet-5"}' > "$SF/logs/factory.jsonl"
"$SF/bin/score-pr.sh" 5 --dry --only scope-adherence --builder-model vendor/x > "$T/out" 2> "$T/err"; rc=$?
ok "--builder-model replaces a claim and log model and the unknown override is reported" "[ $rc = 0 ] && grep ': builders ' '$T/out' | sed 's/^.*: builders //' | jq -e '.developer==\"vendor/x\"' >/dev/null && grep -q \"unknown or ambiguous builder family for 'vendor/x'\" '$T/err'"

echo "--- an unknown model still fails loudly and writes no score line, never guessing a family"
claim '{"issue":"ENG-1","stage":"dev"}'
clear_run_state
"$SF/bin/score-pr.sh" 5 --dry --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "dry run with no model reports unknown or ambiguous builder family" "[ $rc = 0 ] && grep -q \"unknown or ambiguous builder family for ''\" '$T/err'"
claim '{"issue":"ENG-1","stage":"dev"}'
clear_run_state
"$SF/bin/score-pr.sh" 5 --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "non-dry run with no model logs one score_failed event with the unknown family reason" "[ $rc = 0 ] && jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==\"scope-adherence\" and (.reason|contains(\"unknown or ambiguous builder family\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "non-dry run with no model writes no score line" "[ ! -e '$SF/logs/scores.jsonl' ]"
ok "the unknown-model run makes no forge or ticket write call" "no_forge_writes"

echo "--- the policy family branch is unchanged"
set_policy '.scoring={enabled:false,families:{claude:["claude/"],deepseek:["opencode-go/deepseek"]},judgeFor:{claude:"claude-agent/claude-sonnet-5",deepseek:"claude/claude-opus-5-6"}} | .forbiddenProviders=[]'
claim '{"issue":"ENG-1","stage":"review","botModel":"claude/claude-sonnet-5-6","devModel":"opencode-go/deepseek-v4.1-flash"}'
clear_run_state
STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 --dry > "$T/out" 2> "$T/err"; rc=$?
ok "a same-family judge under policy families is refused with the different-family reason" "[ $rc = 0 ] && grep -q 'review-quality' '$T/err' && grep -q 'must belong to a different known family' '$T/err'"
ok "review-quality starts no judge when its judge is refused" "! grep -q 'DRY review-quality: builder' '$T/out'"
ok "the other rubrics still resolve their allowed judge under the same policy" "grep -q 'DRY scope-adherence: builder(Developer)=opencode-go/deepseek-v4.1-flash judge=claude/claude-opus-5-6' '$T/out' && grep -q 'DRY test-and-migration-quality: builder(Developer)=opencode-go/deepseek-v4.1-flash judge=claude/claude-opus-5-6' '$T/out'"
clear_run_state
STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 --only review-quality > "$T/out" 2> "$T/err"; rc=$?
ok "the refused policy judge writes no score line and logs its failure" "[ $rc = 0 ] && [ ! -e '$SF/logs/scores.jsonl' ] && jq -es 'map(select(.event==\"score_failed\" and .scorer==\"review-quality\" and (.reason|contains(\"must belong to a different known family\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "the refused policy judge makes no forge or ticket write call" "no_forge_writes"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
