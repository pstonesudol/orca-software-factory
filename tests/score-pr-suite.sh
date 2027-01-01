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
  "orchestration worker-start")
    shift 2; _spec=""; _model=""
    while [ $# -gt 0 ]; do case "$1" in --spec-file) _spec=$2;; --model) _model=$2;; esac; shift; done
    _n=0; [ -f "$STUB_WORKERS/count" ] && _n=$(cat "$STUB_WORKERS/count")
    _n=$((_n + 1)); printf '%s\n' "$_n" > "$STUB_WORKERS/count"
    [ -n "$_spec" ] && cp "$_spec" "$STUB_WORKERS/spec-$_n.md"
    printf '%s\n' "$_model" > "$STUB_WORKERS/model-$_n"
    case " ${STUB_FAIL_STARTS:-} " in *" $_n "*) echo '{"ok":false,"error":"stub start failed"}'; exit 0;; esac
    printf '{"ok":true,"result":{"dispatchId":"d%s"}}\n' "$_n";;
  "orchestration worker-read")
    shift 2; _d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) _d=$2;; esac; shift; done
    _n=${_d#d}
    if [ -f "$STUB_WORKERS/reply-$_n.txt" ]; then
      jq -Rs '{result:{transcript:{messages:[{role:"assistant",blocks:[{type:"text",text:.}]}]}}}' "$STUB_WORKERS/reply-$_n.txt"
    else
      echo '{"result":{"transcript":{"messages":[]}}}'
    fi;;
  "orchestration worker-show")
    shift 2; _d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) _d=$2;; esac; shift; done
    _n=${_d#d}; _st=succeeded
    [ -f "$STUB_WORKERS/state-$_n.txt" ] && _st=$(cat "$STUB_WORKERS/state-$_n.txt")
    printf '{"result":{"state":"%s"}}\n' "$_st";;
  "orchestration worker-stop") echo '{"ok":true}';;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls"; : > "$STUB_LOG"
export STUB_WORKERS="$T/workers"; mkdir -p "$STUB_WORKERS"
export SCORE_POLL_SECONDS=0 SCORE_MISSING_WAIT_SECONDS=0

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1 || { echo "init failed"; exit 2; }

set_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
claim() { mkdir -p "$SF/state/claims/test-app/ENG-1"; printf '%s\n' "$1" > "$SF/state/claims/test-app/ENG-1/state.json"; }
clear_run_state() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$SF/logs/scores.jsonl"; rm -rf "$STUB_WORKERS"; mkdir -p "$STUB_WORKERS"; }
reset_trial_run() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -rf "$STUB_WORKERS"; mkdir -p "$STUB_WORKERS"; }
hide_review_quality() { [ -d "$SF/scorers/review-quality" ] && mv "$SF/scorers/review-quality" "$T/review-quality.hidden"; }
show_review_quality() { [ -d "$T/review-quality.hidden" ] && mv "$T/review-quality.hidden" "$SF/scorers/review-quality"; }
worker_reply() { # N TEXT
  printf '%s\n' "$2" > "$STUB_WORKERS/reply-$1.txt"
}
worker_starts() { grep -c '^orca orchestration worker-start ' "$STUB_LOG" || true; }
seq_start_claim() { claim '{"issue":"ENG-1","stage":"review","devModel":"claude-agent/claude-opus-5","botModel":"opencode-go/deepseek-v4-pro"}'; }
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


echo "--- switch off: separate sessions, today's prompt shape, no repeat on an invalid reply"
hide_review_quality
for cv in absent false; do
  if [ "$cv" = absent ]; then set_policy '.scoring={enabled:false} | .forbiddenProviders=[]'; else set_policy '.scoring={enabled:false,combineSessions:false} | .forbiddenProviders=[]'; fi
  seq_start_claim; clear_run_state
  worker_reply 1 'SCORE_JSON: {"label":"bogus","evidence":"bad label reply."}'
  worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"test evidence for switch off."}'
  "$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
  ok "switch $cv: two separate sessions for the two Developer scores" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q 'scope-adherence: judge' '$T/out' && grep -q 'test-and-migration-quality: judge' '$T/out'"
  ok "switch $cv: each single-score spec has one rubric, one evidence block and today's SCORE_JSON line" "grep -q '^<rubric>$' '$STUB_WORKERS/spec-1.md' && grep -q '(scorer: scope-adherence)' '$STUB_WORKERS/spec-1.md' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-2.md' && grep -q '(scorer: test-and-migration-quality)' '$STUB_WORKERS/spec-2.md' && [ \"\$(grep -c '^<evidence>$' '$STUB_WORKERS/spec-1.md')\" = 1 ] && grep -q 'SCORE_JSON: {\"label\":\"<one allowed label>\",\"evidence\":' '$STUB_WORKERS/spec-1.md' && ! grep -q 'SCORE_JSON: {\"scorer\"' '$STUB_WORKERS/spec-1.md' && ! grep -q '<rubric slug=' '$STUB_WORKERS/spec-1.md'"
  ok "switch $cv: an invalid reply is stored as invalid without a repeat and the other score is stored" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"invalid\" and .score==null)]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"good\" and .score==0.67 and .evidence==\"test evidence for switch off.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es 'map(select(.event==\"score_failed\" and .scorer==\"scope-adherence\"))|length==1' '$SF/logs/factory.jsonl' >/dev/null && ! grep -q 'repeating' '$T/out'"
  ok "switch $cv makes no forge or ticket write call" "no_forge_writes"
done

echo "--- switch off: malformed reply with a quoted label in evidence keeps the real label"
set_policy '.scoring={enabled:false,combineSessions:false} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
worker_reply 1 'SCORE_JSON: {"label":"weak","evidence":"the diff says "label": "excellent" here"}'
worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"test evidence beside malformed scope."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "switch off malformed: the first label and score win over quoted text inside evidence" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"weak\" and .score==0.33 and (.evidence|contains(\"recovered from malformed JSON\")))]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"good\" and .score==0.67)]|length==1' '$SF/logs/scores.jsonl' >/dev/null"
ok "switch off malformed run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch off: malformed reply with another key before label stays invalid as on main"
set_policy '.scoring={enabled:false,combineSessions:false} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
worker_reply 1 'SCORE_JSON: {"note":"x","label":"good","evidence":"has "stray" quote"}'
worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"test evidence beside label-not-first."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "switch off malformed: a key before label keeps the reply invalid without a repeat" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"invalid\" and .score==null)]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"good\" and .score==0.67)]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es 'map(select(.event==\"score_failed\" and .scorer==\"scope-adherence\"))|length==1' '$SF/logs/factory.jsonl' >/dev/null && ! grep -q 'repeating' '$T/out'"
ok "switch off label-not-first run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch off: a scorer folder name with a space stays one slug"
set_policy '.scoring={enabled:false,combineSessions:false} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
cp -R "$SF/scorers/scope-adherence" "$SF/scorers/code quality"
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"space slug scored as one session."}'
"$SF/bin/score-pr.sh" 5 --only "code quality" > "$T/out" 2> "$T/err"; rc=$?
ok "a scorer folder with a space starts one session with its own rubric and stores a valid score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && grep -q '(scorer: code quality)' '$STUB_WORKERS/spec-1.md' && grep -q '# Rubric: scope adherence' '$STUB_WORKERS/spec-1.md' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ] && jq -es '[.[]|select(.scorer==\"code quality\" and .label==\"good\" and .score==0.67 and .evidence==\"space slug scored as one session.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null"
ok "space slug run makes no forge or ticket write call" "no_forge_writes"
rm -rf "$SF/scorers/code quality"

echo "--- switch on: one combined session for both, two stored lines share its dispatch"
set_policy '.scoring={enabled:false,combineSessions:true} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope evidence for combined."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"excellent","evidence":"test evidence for combined."}
Reasoning line.'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "switch on: one worker session scores both Developer rubrics" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && [ \"\$(cat '$STUB_WORKERS/count')\" = 1 ]"
ok "switch on: the combined spec has both rubrics by slug and one copy of the evidence" "grep -q '<rubric slug=\"scope-adherence\">' '$STUB_WORKERS/spec-1.md' && grep -q '<rubric slug=\"test-and-migration-quality\">' '$STUB_WORKERS/spec-1.md' && [ \"\$(grep -c '^<evidence>$' '$STUB_WORKERS/spec-1.md')\" = 1 ] && [ \"\$(grep -c '^## PR DIFF ' '$STUB_WORKERS/spec-1.md')\" = 1 ] && grep -q 'Score each rubric independently from the same evidence.' '$STUB_WORKERS/spec-1.md' && grep -q 'SCORE_JSON: {\"scorer\":\"scope-adherence\",\"label\"' '$STUB_WORKERS/spec-1.md' && grep -q 'SCORE_JSON: {\"scorer\":\"test-and-migration-quality\",\"label\"' '$STUB_WORKERS/spec-1.md'"
ok "switch on: two stored lines keep their own label and evidence with the shared dispatch id" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.dispatch)|unique==[\"d1\"]' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"good\" and .evidence==\"scope evidence for combined.\" and .dispatch==\"d1\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"excellent\" and .evidence==\"test evidence for combined.\" and .dispatch==\"d1\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null"
ok "switch on combined success leaves no failure record and makes no forge or ticket write call" "jq -es 'map(select(.event==\"score_failed\" or .event==\"score_trial_failed\"))|length==0' '$SF/logs/factory.jsonl' >/dev/null && no_forge_writes"

echo "--- switch on: malformed combined reply with quoted label and scorer in evidence keeps its own fields"
clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"weak","evidence":"the diff says "label": "excellent" and "scorer": "test-and-migration-quality" here"}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":"test evidence beside malformed scope."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "combined malformed: quoted fields inside evidence do not change the scorer or label" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"weak\" and .score==0.33 and (.evidence|contains(\"recovered from malformed JSON\")))]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"good\" and .score==0.67)]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q 'repeating' '$T/out'"
ok "combined malformed run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: a combined reply cut off inside the second evidence is repeated"
clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope valid before cut off."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":"The diff ad'
worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"test repeated after cut off."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "combined cut off: only the cut-off score is repeated once in its own session" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q 'repeating test-and-migration-quality in its own session for PR 5' '$T/out' && ! grep -q 'repeating scope-adherence' '$T/out' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-2.md' && grep -q '(scorer: test-and-migration-quality)' '$STUB_WORKERS/spec-2.md'"
ok "combined cut off: the good score stays and the repeat fills the other with no failure record" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .dispatch==\"d1\" and .label==\"good\" and .evidence==\"scope valid before cut off.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .dispatch==\"d2\" and .label==\"good\" and .evidence==\"test repeated after cut off.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q '\"invalid\"' '$SF/logs/scores.jsonl' && jq -es 'map(select(.event==\"score_failed\" or .event==\"score_trial_failed\"))|length==0' '$SF/logs/factory.jsonl' >/dev/null"
ok "combined cut off run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: a duplicate line for one scorer does not overwrite its first valid score"
clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"first valid scope line."}
SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"cut off duplicate
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":"test beside duplicate."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "duplicate line: the first valid score is kept and no repeat starts" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .dispatch==\"d1\" and .label==\"good\" and .evidence==\"first valid scope line.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .dispatch==\"d1\" and .label==\"good\" and .evidence==\"test beside duplicate.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q 'repeating' '$T/out'"
ok "duplicate line run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: results in reverse order still go to the right score"
clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"test-and-migration-quality","label":"weak","evidence":"test evidence appearing first."}
SCORE_JSON: {"scorer":"scope-adherence","label":"excellent","evidence":"scope evidence appearing second."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "reverse order: one session still maps each scorer field to its own score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"excellent\" and .evidence==\"scope evidence appearing second.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"weak\" and .evidence==\"test evidence appearing first.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null"

echo "--- switch on: a missing, bad-label or malformed score is repeated alone"
for kind in missing badlabel malformed; do
  clear_run_state
  case "$kind" in
    missing) worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope good for missing case."}' ;;
    badlabel) worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope good for badlabel case."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"bogus","evidence":"bad label reply."}' ;;
    malformed) worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope good for malformed case."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":' ;;
  esac
  worker_reply 2 "SCORE_JSON: {\"label\":\"good\",\"evidence\":\"test repeated for $kind case.\"}"
  "$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
  ok "$kind: two sessions and only the missing score is repeated in its own single-score session" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q 'repeating test-and-migration-quality in its own session for PR 5' '$T/out' && ! grep -q 'repeating scope-adherence' '$T/out' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-2.md' && grep -q '(scorer: test-and-migration-quality)' '$STUB_WORKERS/spec-2.md'"
  ok "$kind: the good score is stored once and the repeat fills only the other score, with no failure record" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\")]|length==1 and .[0].dispatch==\"d1\" and .[0].evidence==\"scope good for $kind case.\"' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"good\" and .evidence==\"test repeated for $kind case.\" and .dispatch==\"d2\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q '\"invalid\"' '$SF/logs/scores.jsonl' && jq -es 'map(select(.event==\"score_failed\" or .event==\"score_trial_failed\"))|length==0' '$SF/logs/factory.jsonl' >/dev/null"
  ok "$kind repeat makes no forge or ticket write call" "no_forge_writes"
done

echo "--- switch on: a repeat that also fails stores one invalid line and one score_failed, with no third session"
clear_run_state
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope good while repeat fails."}'
worker_reply 2 'SCORE_JSON: {"label":"bogus","evidence":"repeat reply has a bad label."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "failing repeat: exactly two sessions, one combined and one repeat" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q 'repeating test-and-migration-quality in its own session for PR 5' '$T/out' && ! grep -q 'repeating scope-adherence' '$T/out'"
ok "failing repeat: the scope score stays valid and the test score is one invalid line" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .label==\"good\" and .dispatch==\"d1\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .label==\"invalid\" and .score==null and (.evidence|contains(\"judge output missing a valid SCORE_JSON line\")))]|length==1' '$SF/logs/scores.jsonl' >/dev/null"
ok "failing repeat: exactly one score_failed for the failed score only" "jq -es 'map(select(.event==\"score_failed\" and .scorer==\"test-and-migration-quality\"))|length==1 and (map(select(.event==\"score_failed\" and .scorer==\"scope-adherence\"))|length==0)' '$SF/logs/factory.jsonl' >/dev/null"
ok "failing repeat makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: combined start failure tries each score once on its own"
clear_run_state
worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"scope own session after combined start failed."}'
worker_reply 3 'SCORE_JSON: {"label":"good","evidence":"test own session after combined start failed."}'
STUB_FAIL_STARTS=1 "$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "combined start failure: three starts in total, the failed combined start and one single session per score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 3 ] && grep -q 'repeating scope-adherence in its own session for PR 5' '$T/out' && grep -q 'repeating test-and-migration-quality in its own session for PR 5' '$T/out'"
ok "combined start failure: each single session runs its own one-rubric spec" "grep -q '<rubric slug=\"scope-adherence\">' '$STUB_WORKERS/spec-1.md' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-2.md' && grep -q '(scorer: scope-adherence)' '$STUB_WORKERS/spec-2.md' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-3.md' && grep -q '(scorer: test-and-migration-quality)' '$STUB_WORKERS/spec-3.md'"
ok "combined start failure: both scores are stored from their own repeat, with no score_failed" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .dispatch==\"d2\" and .label==\"good\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .dispatch==\"d3\" and .label==\"good\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q 'score_failed' '$SF/logs/factory.jsonl'"
ok "combined start failure repeat makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: one score already stored and --only each use a single session"
clear_run_state
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","repo":"acme/test-app","pr":5,"ticket":"ENG-1","scorer":"scope-adherence","score":0.67,"scale3":2,"label":"good","evidence":"existing scope line","dispatch":"old"}' > "$SF/logs/scores.jsonl"
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"test single after existing scope."}'
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "one score already stored: only the missing score starts one single session" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && grep -q '^<rubric>$' '$STUB_WORKERS/spec-1.md' && grep -q '(scorer: test-and-migration-quality)' '$STUB_WORKERS/spec-1.md' && ! grep -q '<rubric slug=' '$STUB_WORKERS/spec-1.md'"
ok "one score already stored: the existing line stays and the missing score is added once" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .evidence==\"existing scope line\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .evidence==\"test single after existing scope.\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q 'repeating' '$T/out'"
clear_run_state
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"scope only run."}'
"$SF/bin/score-pr.sh" 5 --only scope-adherence > "$T/out" 2> "$T/err"; rc=$?
ok "--only with the switch on starts one single session for that score with no repeat" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && grep -q '^<rubric>$' '$STUB_WORKERS/spec-1.md' && grep -q '(scorer: scope-adherence)' '$STUB_WORKERS/spec-1.md' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ] && ! grep -q 'repeating' '$T/out'"
ok "--only makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: review-quality keeps its own session"
show_review_quality
set_policy '.scoring={enabled:false,combineSessions:true} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"review quality own session."}'
worker_reply 2 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope in review run."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":"test in review run."}'
STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "review-quality with the switch on runs in its own single session beside the combined Developer session" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q '^<rubric>$' '$STUB_WORKERS/spec-1.md' && grep -q '(scorer: review-quality)' '$STUB_WORKERS/spec-1.md' && [ \"\$(cat '$STUB_WORKERS/model-1')\" = claude-agent/claude-sonnet-5 ] && grep -q '<rubric slug=\"scope-adherence\">' '$STUB_WORKERS/spec-2.md' && grep -q '<rubric slug=\"test-and-migration-quality\">' '$STUB_WORKERS/spec-2.md' && ! grep -q 'review-quality' '$STUB_WORKERS/spec-2.md'"
ok "review-quality with the switch on stores three lines with review on its own dispatch and the two Developer scores sharing one" "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 3 ] && jq -es '[.[]|select(.scorer==\"review-quality\" and .dispatch==\"d1\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"scope-adherence\" and .dispatch==\"d2\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"test-and-migration-quality\" and .dispatch==\"d2\")]|length==1' '$SF/logs/scores.jsonl' >/dev/null && ! grep -q 'score_failed' '$SF/logs/factory.jsonl'"
ok "review-quality combined run makes no forge or ticket write call" "no_forge_writes"

echo "--- switch on: a same-family judge is refused and no session starts"
hide_review_quality
set_policy '.scoring={enabled:false,combineSessions:true,families:{claude:["claude/"],deepseek:["opencode-go/deepseek"]},judgeFor:{claude:"claude-agent/claude-sonnet-5",deepseek:"opencode-go/deepseek-v4.1-flash"}} | .forbiddenProviders=[]'
claim '{"issue":"ENG-1","stage":"review","devModel":"opencode-go/deepseek-v4.1-flash","botModel":"opencode-go/deepseek-v4-pro"}'
clear_run_state
"$SF/bin/score-pr.sh" 5 > "$T/out" 2> "$T/err"; rc=$?
ok "same-family judge: no worker session starts for the two Developer scores" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 0 ] && [ ! -e '$SF/logs/scores.jsonl' ]"
ok "same-family judge: both scores log score_failed with the different-family reason" "jq -es 'map(select(.event==\"score_failed\" and (.scorer==\"scope-adherence\" or .scorer==\"test-and-migration-quality\") and (.reason|contains(\"must belong to a different known family\"))))|length==2' '$SF/logs/factory.jsonl' >/dev/null"
ok "same-family judge makes no forge or ticket write call" "no_forge_writes"

echo "--- trial mode: writes only the trial file, leaves scores unchanged, skips review-quality, rejects bad modes"
show_review_quality
set_policy '.scoring={enabled:false,combineSessions:false} | .forbiddenProviders=[]'
seq_start_claim; reset_trial_run
rm -f "$SF/logs/score-trial-"*.jsonl
printf '%s\n' '{"keep":"scores byte identical"}' > "$SF/logs/scores.jsonl"
cp "$SF/logs/scores.jsonl" "$T/scores.before"
worker_reply 1 'SCORE_JSON: {"scorer":"scope-adherence","label":"good","evidence":"scope trial combined."}
SCORE_JSON: {"scorer":"test-and-migration-quality","label":"good","evidence":"test trial combined."}'
STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 --trial combined > "$T/out" 2> "$T/err"; rc=$?
ok "trial combined overrides the off switch, skips review-quality and starts one combined session" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 1 ] && grep -q '<rubric slug=\"scope-adherence\">' '$STUB_WORKERS/spec-1.md' && grep -q '<rubric slug=\"test-and-migration-quality\">' '$STUB_WORKERS/spec-1.md' && ! grep -q 'review-quality' '$STUB_WORKERS/spec-1.md'"
ok "trial combined writes only the trial file and leaves scores.jsonl byte-identical" "cmp -s '$SF/logs/scores.jsonl' '$T/scores.before' && [ \"\$(wc -l < '$SF/logs/score-trial-combined.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/score-trial-combined.jsonl' >/dev/null && [ ! -e '$SF/logs/score-trial-separate.jsonl' ] && ! grep -q 'review-quality' '$SF/logs/score-trial-combined.jsonl'"
set_policy '.scoring={enabled:false,combineSessions:true} | .forbiddenProviders=[]'
reset_trial_run
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"scope trial separate."}'
worker_reply 2 'SCORE_JSON: {"label":"good","evidence":"test trial separate."}'
STUB_REVIEW_BODY='<!-- factory-review:v1 head=abc123 verdict=APPROVED -->' "$SF/bin/score-pr.sh" 5 --trial separate > "$T/out" 2> "$T/err"; rc=$?
ok "trial separate overrides the on switch and runs two single sessions for the two eligible rubrics only" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 2 ] && grep -q '^<rubric>$' '$STUB_WORKERS/spec-1.md' && grep -q '^<rubric>$' '$STUB_WORKERS/spec-2.md' && [ \"\$(wc -l < '$SF/logs/score-trial-separate.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/score-trial-separate.jsonl' >/dev/null && cmp -s '$SF/logs/scores.jsonl' '$T/scores.before'"
reset_trial_run
rm -f "$SF/logs/score-trial-separate.jsonl"
worker_reply 1 'SCORE_JSON: {"label":"good","evidence":"should not start."}'
"$SF/bin/score-pr.sh" 5 --trial separate --only scope-adherence --builder-model vendor/unknown-1 > "$T/out" 2> "$T/err"; rc=$?
ok "trial failures log score_trial_failed, never score_failed, and write no trial score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 0 ] && jq -es 'map(select(.event==\"score_trial_failed\" and .scorer==\"scope-adherence\"))|length==1' '$SF/logs/factory.jsonl' >/dev/null && jq -es 'map(select(.event==\"score_failed\"))|length==0' '$SF/logs/factory.jsonl' >/dev/null && [ ! -e '$SF/logs/score-trial-separate.jsonl' ] && cmp -s '$SF/logs/scores.jsonl' '$T/scores.before'"
FACTORY_SF="$SF" FACTORY_LOG="$SF/logs/factory.jsonl" FACTORY_SCORE_FAILURES_STATE="$T/trial-fail-state.json" "$SF/bin/score-failures.sh" --dry > "$T/sf.out" 2>&1; sfrc=$?
ok "score-failures.sh ignores trial failures" "[ $sfrc = 0 ] && grep -q 'no new scoring failures' '$T/sf.out'"
ok "trial mode makes no forge or ticket write call" "no_forge_writes"
: > "$STUB_LOG"
"$SF/bin/score-pr.sh" 5 --trial bogus > "$T/out" 2> "$T/err"; rc=$?
ok "trial rejects a bad mode with exit 1 and usage before any forge or Orca call" "[ $rc = 1 ] && grep -q 'usage: score-pr.sh' '$T/err' && [ ! -s '$STUB_LOG' ]"
: > "$STUB_LOG"
"$SF/bin/score-pr.sh" 5 --trial > "$T/out" 2> "$T/err"; rc=$?
ok "trial rejects a missing mode with exit 1 and usage before any forge or Orca call" "[ $rc = 1 ] && grep -q 'usage: score-pr.sh' '$T/err' && [ ! -s '$STUB_LOG' ]"
: > "$STUB_LOG"
"$SF/bin/score-pr.sh" 5 --trial "" > "$T/out" 2> "$T/err"; rc=$?
ok "trial rejects an empty mode with exit 1 and usage before any forge or Orca call" "[ $rc = 1 ] && grep -q 'usage: score-pr.sh' '$T/err' && [ ! -s '$STUB_LOG' ] && cmp -s '$SF/logs/scores.jsonl' '$T/scores.before'"
reset_trial_run
rm -f "$SF/logs/score-trial-"*.jsonl
"$SF/bin/score-pr.sh" 5 --trial combined --dry --builder-model claude-agent/claude-opus-5 > "$T/out" 2> "$T/err"; rc=$?
ok "trial works with --dry and --builder-model without starting a worker or writing a score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 0 ] && grep -q 'DRY scope-adherence: builder(Developer)=claude-agent/claude-opus-5' '$T/out' && grep -q 'DRY test-and-migration-quality: builder(Developer)=claude-agent/claude-opus-5' '$T/out' && grep -q 'DRY combined:' '$T/out' && [ ! -e '$SF/logs/score-trial-combined.jsonl' ] && [ ! -e '$SF/logs/score-trial-separate.jsonl' ] && cmp -s '$SF/logs/scores.jsonl' '$T/scores.before'"

echo "--- switch on: --dry starts no worker and writes no score"
hide_review_quality
set_policy '.scoring={enabled:false,combineSessions:true} | .forbiddenProviders=[]'
seq_start_claim; clear_run_state
"$SF/bin/score-pr.sh" 5 --dry > "$T/out" 2> "$T/err"; rc=$?
ok "switch on --dry prints both score plans and the shared session line, starts no worker and writes no score" "[ $rc = 0 ] && [ \"\$(worker_starts)\" = 0 ] && grep -q 'DRY scope-adherence: builder(Developer)=claude-agent/claude-opus-5' '$T/out' && grep -q 'DRY test-and-migration-quality: builder(Developer)=claude-agent/claude-opus-5' '$T/out' && grep -q 'DRY combined:' '$T/out' && grep -q 'share one judge session' '$T/out' && [ ! -e '$SF/logs/scores.jsonl' ]"
ok "switch on --dry makes no forge or ticket write call" "no_forge_writes"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
