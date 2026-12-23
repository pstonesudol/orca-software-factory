#!/bin/bash
# tests/score-summary-suite.sh [REPO_DIR]
# Stub test suite for bin/score-summary.sh. Uses a fake HOME tree, fixture scores.jsonl files and stub gh and
# orca that record any call. Real tools, network and the real ~/.orca are untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-score-summary-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.orca/software-factory/logs" "$T/stub" "$T/log"
export HOME="$T/home"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
export CALL_LOG="$T/log/calls"
printf '#!/bin/bash\necho "gh $*" >> "$CALL_LOG"\nexit 1\n' > "$T/stub/gh"
printf '#!/bin/bash\necho "orca $*" >> "$CALL_LOG"\nexit 1\n' > "$T/stub/orca"
chmod +x "$T/stub/"*
SFT="$HOME/.orca/software-factory"; F="$SFT/logs/scores.jsonl"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
run() { env FACTORY_SF="$SFT" "$D/bin/score-summary.sh" "$@"; }
NOW=$(date -u +%FT%TZ); EARLIER=$(utc_ago 2 H); THREE_DAYS=$(utc_ago 3 d)

echo "--- 1. missing or empty scores file"
rm -f "$F"
run > "$T/o" 2>&1; rc=$?
ok "missing scores.jsonl prints the no-new-scores message and exits 0" "[ $rc = 0 ] && grep -qx 'No new scores in the last 7 days.' '$T/o'"
: > "$F"
run > "$T/o" 2>&1; rc=$?
ok "empty scores.jsonl prints the no-new-scores message and exits 0" "[ $rc = 0 ] && grep -qx 'No new scores in the last 7 days.' '$T/o'"
run --json > "$T/o" 2>&1; rc=$?
ok "empty scores.jsonl with --json reports the message and zero totals" "[ $rc = 0 ] && jq -e '.message==\"No new scores in the last 7 days.\" and .total_entries==0 and .valid_total==0 and (.judges|length)==0 and (.developer_models|length)==0 and (.common_reasons|length)==0' '$T/o' >/dev/null"

echo "--- 2. scores older than the window"
cat > "$F" <<EOF
{"ts":"2020-01-01T00:00:00Z","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"scope-adherence","score":0.67,"scale3":2,"label":"good","evidence":"old","builder_model":"dev-a"}
EOF
run > "$T/o" 2>&1; rc=$?
ok "all lines outside the default window print the no-new-scores message" "[ $rc = 0 ] && grep -qx 'No new scores in the last 7 days.' '$T/o'"
cat > "$F" <<EOF
{"ts":"$THREE_DAYS","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"scope-adherence","score":0.67,"scale3":2,"label":"good","evidence":"old","builder_model":"dev-a"}
EOF
run --days 2 > "$T/o" 2>&1; rc=$?
ok "--days 2 excludes a line 3 days old and names the window" "[ $rc = 0 ] && grep -qx 'No new scores in the last 2 days.' '$T/o'"
run --days 4 --json > "$T/o" 2>&1; rc=$?
ok "--days 4 includes a line 3 days old" "[ $rc = 0 ] && jq -e '.days==4 and .valid_total==1 and .total_entries==1' '$T/o' >/dev/null"

echo "--- 3. latest line per (repo, pr, scorer)"
cat > "$F" <<EOF
{"ts":"$EARLIER","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"scope-adherence","score":0.33,"scale3":1,"label":"weak","evidence":"old reason","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"scope-adherence","score":1.0,"scale3":3,"label":"excellent","evidence":"new reason","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"test-and-migration-quality","score":0.67,"scale3":2,"label":"good","evidence":"ok","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":1,"ticket":"ENG-1","scorer":"review-quality","score":0.33,"scale3":1,"label":"weak","evidence":"review reason","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/other","pr":1,"ticket":"ENG-2","scorer":"scope-adherence","score":0.0,"scale3":0,"label":"fail","evidence":"other reason","builder_model":"dev-b"}
EOF
run --json > "$T/j3" 2>&1; rc=$?
ok "dedupe keeps one line per pull request and judge" "[ $rc = 0 ] && jq -e '.total_entries==4 and .valid_total==4 and .days==7' '$T/j3' >/dev/null"
ok "dedupe keeps the newest label for (repo, pr, scorer)" "jq -e '.judges | map(select(.scorer==\"scope-adherence\"))[0] | .total==2 and .excellent==1 and .weak==0 and .fail==1 and .low==1' '$T/j3' >/dev/null"
ok "the deduped older weak reason is not counted" "jq -e '.common_reasons | map(.reason) | index(\"old reason\") == null' '$T/j3' >/dev/null"
ok "different scorers and different repos still count separately" "jq -e '(.judges | length)==3 and (.judges | map(.total) | add)==4' '$T/j3' >/dev/null"

echo "--- 4. failed and no-review entries are data-quality totals only"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"good work","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"review-quality","score":0.67,"label":"good","evidence":"good review","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"scope-adherence","score":null,"label":"invalid","evidence":"judge output missing a valid SCORE_JSON line","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"review-quality","score":null,"label":"good","evidence":"null score failed entry","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":5,"scorer":"review-quality","score":0.0,"label":"fail","evidence":"no factory review comment","no_review":true,"builder_model":""}
{"ts":"$NOW","repo":"acme/app","pr":6,"scorer":"scope-adherence","score":0.0,"label":"fail","evidence":"no review scope","no_review":true,"builder_model":"dev-a"}
EOF
run --json > "$T/j4" 2>&1; rc=$?
ok "data quality totals count failed and no-review entries" "[ $rc = 0 ] && jq -e '.total_entries==6 and .valid_total==2 and .data_quality.failed==2 and .data_quality.no_review==2' '$T/j4' >/dev/null"
ok "failed and no-review lines add no label or low counts to judges" "jq -e '.judges | map(.scorer) | sort == [\"review-quality\",\"scope-adherence\"]' '$T/j4' >/dev/null && jq -e '[.judges[] | .total==1 and .good==1 and .fail==0 and .low==0] | all' '$T/j4' >/dev/null"
ok "failed and no-review lines add no developer-model counts" "jq -e '.developer_models | length==1 and .[0].builder_model==\"dev-a\" and .[0].total==1 and .[0].good==1 and .[0].low==0' '$T/j4' >/dev/null"
ok "failed and no-review evidence is not a common reason" "jq -e '.common_reasons | length==0' '$T/j4' >/dev/null"
run > "$T/o" 2>&1
ok "plain report shows valid, failed and no-review totals" "grep -q 'Entries: 6 (valid 2, failed 2, no-review 2)' '$T/o'"

echo "--- 5. per-judge counts"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":1.0,"label":"excellent","evidence":"great tests","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"fine","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"missing edge case","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"scope-adherence","score":0.0,"label":"fail","evidence":"breaks build","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"test-and-migration-quality","score":1.0,"label":"excellent","evidence":"tests pass","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"test-and-migration-quality","score":1.0,"label":"excellent","evidence":"tests pass","builder_model":"dev-b"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"test-and-migration-quality","score":0.0,"label":"fail","evidence":"no migration","builder_model":"dev-b"}
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"review-quality","score":0.67,"label":"good","evidence":"solid review","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"review-quality","score":0.67,"label":"good","evidence":"solid review","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"review-quality","score":0.33,"label":"weak","evidence":"vague review","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"review-quality","score":0.33,"label":"weak","evidence":"vague review","builder_model":"reviewer-x"}
{"ts":"$NOW","repo":"acme/app","pr":5,"scorer":"review-quality","score":0.0,"label":"fail","evidence":"no tests reviewed","builder_model":"reviewer-x"}
EOF
run --json > "$T/j5" 2>&1; rc=$?
ok "--json parses and totals 12 valid lines" "[ $rc = 0 ] && jq -e '.valid_total==12 and .total_entries==12' '$T/j5' >/dev/null"
ok "scope-adherence exact counts and low total" "jq -e '.judges | map(select(.scorer==\"scope-adherence\"))[0] | .total==4 and .excellent==1 and .good==1 and .weak==1 and .fail==1 and .low==2 and .low_share==0.5' '$T/j5' >/dev/null"
ok "test-and-migration-quality exact counts and low total" "jq -e '.judges | map(select(.scorer==\"test-and-migration-quality\"))[0] | .total==3 and .excellent==2 and .good==0 and .weak==0 and .fail==1 and .low==1 and .low_share==0.333' '$T/j5' >/dev/null"
ok "review-quality exact counts and low total" "jq -e '.judges | map(select(.scorer==\"review-quality\"))[0] | .total==5 and .excellent==0 and .good==2 and .weak==2 and .fail==1 and .low==3 and .low_share==0.6' '$T/j5' >/dev/null"

echo "--- 6. per-developer-model counts"
ok "developer models are grouped by builder_model for scope and test scorers only" "jq -e '.developer_models | map(.builder_model) | sort == [\"dev-a\",\"dev-b\"]' '$T/j5' >/dev/null"
ok "dev-a counts exclude review-quality lines" "jq -e '.developer_models | map(select(.builder_model==\"dev-a\"))[0] | .total==5 and .excellent==2 and .good==1 and .weak==1 and .fail==1 and .low==2' '$T/j5' >/dev/null"
ok "dev-b counts group test-and-migration-quality lines" "jq -e '.developer_models | map(select(.builder_model==\"dev-b\"))[0] | .total==2 and .excellent==1 and .good==0 and .weak==0 and .fail==1 and .low==1' '$T/j5' >/dev/null"
run > "$T/o" 2>&1
ok "review-quality builder is never named as a developer model" "! grep -q 'reviewer-x' '$T/o' && grep -q 'dev-a: total 5, excellent 2, good 1, weak 1, fail 1, low 2 (40%)' '$T/o'"

echo "--- 7. common reasons for low scores"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"Missing test coverage","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"test-and-migration-quality","score":0.33,"label":"weak","evidence":"  Missing test coverage  ","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"scope-adherence","score":0.0,"label":"fail","evidence":"Scope creep","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"test-and-migration-quality","score":0.0,"label":"fail","evidence":"Untested error path","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":5,"scorer":"scope-adherence","score":1.0,"label":"excellent","evidence":"Missing test coverage","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":6,"scorer":"review-quality","score":0.0,"label":"fail","evidence":"No factory review","no_review":true,"builder_model":""}
{"ts":"$NOW","repo":"acme/app","pr":7,"scorer":"scope-adherence","score":null,"label":"invalid","evidence":"Invalid judge output","builder_model":"dev-a"}
EOF
run --json > "$T/j7" 2>&1; rc=$?
ok "reasons are trimmed and counted most common first" "[ $rc = 0 ] && jq -e '.common_reasons | length==3 and .[0].reason==\"Missing test coverage\" and .[0].count==2 and .[1].reason==\"Scope creep\" and .[1].count==1 and .[2].reason==\"Untested error path\"' '$T/j7' >/dev/null"
run > "$T/o" 2>&1
ok "plain report lists reasons in the same order" "grep -q '^  1. Missing test coverage (2)$' '$T/o' && grep -q '^  2. Scope creep (1)$' '$T/o' && grep -q '^  3. Untested error path (1)$' '$T/o'"
: > "$F"
i=1
while [ "$i" -le 12 ]; do
  printf '{"ts":"%s","repo":"acme/app","pr":%s,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"reason %02d","builder_model":"dev-a"}\n' "$NOW" "$i" "$i" >> "$F"
  i=$((i+1))
done
run --json > "$T/j7b" 2>&1
ok "reasons are capped at 10" "jq -e '(.common_reasons | length)==10 and .common_reasons[0].reason==\"reason 01\"' '$T/j7b' >/dev/null"

echo "--- 8. --json matches the plain report and the script stays read-only"
run --json > "$T/j8" 2>&1; rc=$?
ok "--json is parseable JSON" "[ $rc = 0 ] && jq -e 'type==\"object\"' '$T/j8' >/dev/null"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"Missing test coverage","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"ok","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"test-and-migration-quality","score":0.0,"label":"fail","evidence":"Missing test coverage","builder_model":"dev-b"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"review-quality","score":0.67,"label":"good","evidence":"ok","builder_model":"reviewer-x"}
EOF
snap() { find "$SFT" -type f -print0 | sort -z | xargs -0 cat | shasum; }
S0=$(snap)
run > "$T/p8" 2>&1; run --json > "$T/j8" 2>&1
S1=$(snap)
ok "plain and --json agree on totals" "grep -q 'Entries: 4 (valid 4, failed 0, no-review 0)' '$T/p8' && jq -e '.total_entries==4 and .valid_total==4 and .data_quality=={failed:0,no_review:0}' '$T/j8' >/dev/null"
ok "plain and --json agree on judge counts" "grep -q 'scope-adherence (judge unknown): total 2, excellent 0, good 1, weak 1, fail 0, low 1 (50%)' '$T/p8' && grep -q 'test-and-migration-quality (judge unknown): total 1, excellent 0, good 0, weak 0, fail 1, low 1 (100%)' '$T/p8' && jq -e '.judges | map(select(.scorer==\"scope-adherence\"))[0] | .judge_model==\"unknown\" and .total==2 and .good==1 and .weak==1 and .low==1 and .low_share==0.5' '$T/j8' >/dev/null"
ok "plain and --json agree on developer-model counts" "grep -q 'dev-b: total 1, excellent 0, good 0, weak 0, fail 1, low 1 (100%)' '$T/p8' && jq -e '.developer_models | map(.builder_model) | sort == [\"dev-a\",\"dev-b\"]' '$T/j8' >/dev/null"
ok "plain and --json agree on common reasons" "grep -q '^  1. Missing test coverage (2)$' '$T/p8' && jq -e '.common_reasons==[{\"reason\":\"Missing test coverage\",\"count\":2}]' '$T/j8' >/dev/null"
ok "the script changed no file under the factory tree" "[ \"$S0\" = \"$S1\" ]"
ok "the script never called gh or orca" "[ ! -s '$CALL_LOG' ]"

echo "--- 9. dedupe is per rubric while per-judge rows break down by judge model"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":1.0,"label":"excellent","evidence":"ok","builder_model":"dev-a","judge_model":"claude-agent/claude-sonnet-5"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"missing edge case","builder_model":"dev-a","judge_model":"claude-agent/claude-sonnet-5"}
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":0.0,"label":"fail","evidence":"out of scope","builder_model":"dev-b","judge_model":"opencode-go/deepseek-v4.1-flash"}
{"ts":"$EARLIER","repo":"acme/app","pr":3,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"old reason","builder_model":"dev-b","judge_model":"opencode-go/deepseek-v4.1-flash"}
{"ts":"$NOW","repo":"acme/app","pr":3,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"new reason","builder_model":"dev-b","judge_model":"opencode-go/deepseek-v4.1-flash"}
{"ts":"$NOW","repo":"acme/app","pr":5,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"ok","builder_model":"dev-a","judge_model":"claude-agent/claude-sonnet-5"}
{"ts":"$NOW","repo":"acme/app","pr":5,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"missing edge case","builder_model":"dev-a","judge_model":"opencode-go/deepseek-v4.1-flash"}
{"ts":"$NOW","repo":"acme/app","pr":4,"scorer":"review-quality","score":0.33,"label":"weak","evidence":"vague review","builder_model":"reviewer-x","judge_model":"claude-agent/claude-sonnet-5"}
EOF
run --json > "$T/j9" 2>&1; rc=$?
ok "different judge models on one rubric get one row each" "[ $rc = 0 ] && jq -e '(.judges | length)==3 and ([.judges[].judge_model] | sort) == [\"claude-agent/claude-sonnet-5\",\"claude-agent/claude-sonnet-5\",\"opencode-go/deepseek-v4.1-flash\"]' '$T/j9' >/dev/null"
ok "claude judge row attributes only the rows it produced" "jq -e '.judges | map(select(.scorer==\"scope-adherence\" and .judge_model==\"claude-agent/claude-sonnet-5\"))[0] | .total==1 and .excellent==0 and .good==0 and .weak==1 and .fail==0 and .low==1 and .low_share==1' '$T/j9' >/dev/null"
ok "deepseek judge row attributes only the rows it produced" "jq -e '.judges | map(select(.scorer==\"scope-adherence\" and .judge_model==\"opencode-go/deepseek-v4.1-flash\"))[0] | .total==3 and .excellent==0 and .good==1 and .weak==1 and .fail==1 and .low==2 and .low_share==0.667' '$T/j9' >/dev/null"
ok "a pull request counts once per rubric even across judge models" "jq -e '([.judges[] | select(.scorer==\"scope-adherence\") | .total] | add)==4' '$T/j9' >/dev/null"
ok "dedupe keeps the newest line per pull request and rubric regardless of judge model" "jq -e '(.common_reasons | map(.reason) | index(\"old reason\") == null) and ((.common_reasons | map(select(.reason==\"missing edge case\"))[0].count)==2)' '$T/j9' >/dev/null"
ok "the newest line wins for the same pull request and rubric" "jq -e '([.judges[] | select(.scorer==\"scope-adherence\" and .fail==1) | .judge_model] == [\"opencode-go/deepseek-v4.1-flash\"]) and ([.judges[] | select(.scorer==\"scope-adherence\" and .good==1) | .judge_model] == [\"opencode-go/deepseek-v4.1-flash\"])' '$T/j9' >/dev/null"
ok "the same judge model on another rubric keeps a separate row" "jq -e '.judges | map(select(.scorer==\"review-quality\"))[0] | .judge_model==\"claude-agent/claude-sonnet-5\" and .total==1 and .weak==1' '$T/j9' >/dev/null"
run > "$T/o" 2>&1
ok "plain report names the judge model on each judge row" "grep -q 'scope-adherence (judge claude-agent/claude-sonnet-5): total 1, excellent 0, good 0, weak 1, fail 0, low 1 (100%)' '$T/o' && grep -q 'scope-adherence (judge opencode-go/deepseek-v4.1-flash): total 3, excellent 0, good 1, weak 1, fail 1, low 2 (67%)' '$T/o' && grep -q 'review-quality (judge claude-agent/claude-sonnet-5): total 1, excellent 0, good 0, weak 1, fail 0, low 1 (100%)' '$T/o'"

echo "--- 10. missing judge_model is reported as unknown"
cat > "$F" <<EOF
{"ts":"$NOW","repo":"acme/app","pr":1,"scorer":"scope-adherence","score":0.67,"label":"good","evidence":"ok","builder_model":"dev-a"}
{"ts":"$NOW","repo":"acme/app","pr":2,"scorer":"scope-adherence","score":0.33,"label":"weak","evidence":"missing edge case","builder_model":"dev-a","judge_model":null}
EOF
run --json > "$T/j10" 2>&1
ok "entries without a judge model share one unknown judge row" "jq -e '.judges | length==1 and .[0].judge_model==\"unknown\" and .[0].scorer==\"scope-adherence\" and .[0].total==2' '$T/j10' >/dev/null"
run > "$T/o" 2>&1
ok "plain report labels a missing judge model as unknown" "grep -q 'scope-adherence (judge unknown): total 2' '$T/o'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
