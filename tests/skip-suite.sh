#!/bin/bash
# tests/skip-suite.sh [REPO_DIR]
# Stub test for the skip decision and recording: resolution (global vs project override), recording on the
# claim, the stage order helpers, and that a hand-edited protected name is dropped and logged.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-skip-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in "auth status") echo "Logged in"; exit 0;; esac
if [ "$1" = pr ] && [ "$2" = create ]; then
  prev=""
  for a in "$@"; do
    [ "$prev" = --body-file ] && [ -n "${STUB_PR_BODY:-}" ] && cp "$a" "$STUB_PR_BODY"
    prev=$a
  done
  echo "https://github.com/acme/test-app/pull/1"
fi
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*"--relations --json")
    if [ -n "${STUB_RELATIONS:-}" ] && [ -f "$STUB_RELATIONS" ]; then cat "$STUB_RELATIONS"
    else echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'; fi;;
  "linear issue "*"--json")
    if [ -n "${STUB_ISSUE:-}" ] && [ -f "$STUB_ISSUE" ]; then cat "$STUB_ISSUE"; fi;;
  "linear list-issues "*)
    if [ -n "${STUB_ISSUES:-}" ] && [ -f "$STUB_ISSUES" ]; then cat "$STUB_ISSUES"
    else echo '{"result":{"issues":[]}}'; fi;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }

run() { ( . "$B/lib.sh"; "$@"; ) }

# Global list, no project override.
update "$P" '.stages.skip=["triage","spec"]'
ok "global skip list returns triage and spec" "[ \"\$(run skip_list)\" = \$'triage\\nspec' ]"

# Project override wins.
update "$P" '.repositories."Test App".stages.skip=["spec"]'
ok "project override wins over the global list" "[ \"\$(run skip_list)\" = spec ]"

# Empty project list switches both back on.
update "$P" '.repositories."Test App".stages.skip=[]'
ok "an empty project list switches both stages back on" "[ -z \"\$(run skip_list)\" ]"

# Missing project list falls back to the global list.
update "$P" 'del(.repositories."Test App".stages)'
ok "missing project list falls back to the global list" "[ \"\$(run skip_list)\" = \$'triage\\nspec' ]"

# A hand-edited list naming a protected stage is dropped and logged.
update "$P" '.stages.skip=["review"]'
: > "$SFT/logs/factory.jsonl"
ok "a protected stage name is ignored" "[ -z \"\$(run skip_list)\" ]"
ok "the ignored name is logged" "grep -q 'ignored skip name: review' '$SFT/logs/factory.jsonl'"

update "$P" '.stages.skip=["architect","triage"]'
: > "$SFT/logs/factory.jsonl"
ok "a mixed hand-edited list keeps only the allowed name" "[ \"\$(run skip_list)\" = triage ]"
ok "the other ignored name is logged too" "grep -q 'ignored skip name: architect' '$SFT/logs/factory.jsonl'"

# Repeated calls in one script run resolve the skip list once and log the ignored name once.
: > "$SFT/logs/factory.jsonl"
( . "$B/lib.sh"; skip_list >/dev/null; skip_list >/dev/null )
ok "repeated skip_list calls in one run log an ignored name once" "[ \$(grep -c 'ignored skip name: architect' '$SFT/logs/factory.jsonl') = 1 ]"

# first_stage and next_stage use the single stage order.
update "$P" '.stages.skip=["spec"]'
ok "next_stage architect is dev with spec skipped" "[ \"\$(run next_stage architect)\" = dev ]"
update "$P" '.stages.skip=["triage"]'
ok "first_stage is architect with triage skipped" "[ \"\$(run first_stage)\" = architect ]"

# Recording on the claim.
update "$P" '.stages.skip=["triage","spec"]'
"$B/claimctl.sh" claim ENG-1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-1
ok "the claim's skipped field is the effective skip list" "jq -e '.skipped==[\"triage\",\"spec\"]' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "the claim's stage is unchanged" "jq -e '.stage==\"claimed\"' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "the log says the stage was skipped because the policy asked for it" "grep -q 'skipped: policy asked for it' '$SFT/logs/factory.jsonl'"
ok "each skipped stage is logged once" "[ \$(grep -c 'skipped: policy asked for it' '$SFT/logs/factory.jsonl') = 2 ]"

# Re-running skip with the same effective list does not append duplicate log lines.
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-1
ok "re-running claimctl skip does not duplicate the skipped log lines" "[ ! -s '$SFT/logs/factory.jsonl' ]"
"$B/skip.sh" ENG-1 >/dev/null
ok "re-running skip.sh KEY does not duplicate the skipped log lines" "[ ! -s '$SFT/logs/factory.jsonl' ]"

# Changing the effective list writes and logs again.
update "$P" '.stages.skip=["spec"]'
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-1
ok "a changed skip list updates the claim and logs the current skipped stage" "jq -e '.skipped==[\"spec\"]' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null && grep -q 'skipped: policy asked for it' '$SFT/logs/factory.jsonl' && [ \$(grep -c 'skipped: policy asked for it' '$SFT/logs/factory.jsonl') = 1 ]"

# One skip.sh KEY command with a hand-edited protected name logs the ignored name once.
update "$P" '.stages.skip=["review"]'
: > "$SFT/logs/factory.jsonl"
"$B/skip.sh" ENG-1 >/dev/null
ok "skip.sh KEY logs an ignored protected name once" "[ \$(grep -c 'ignored skip name: review' '$SFT/logs/factory.jsonl') = 1 ]"

# Docs-only skip rule: a ticket with the docs-only label skips triage and spec as a union with the policy list.
cat > "$T/issue-docs" <<'EOF'
{"result":{"issue":{"identifier":"ENG-30","labels":[{"name":"docs-only"}]}}}
EOF
cat > "$T/issue-docs-nodes" <<'EOF'
{"result":{"issue":{"identifier":"ENG-31","labels":{"nodes":[{"name":"docs-only"}]}}}}
EOF
cat > "$T/issue-code" <<'EOF'
{"result":{"issue":{"identifier":"ENG-32","labels":[{"name":"bug"}]}}}
EOF
: > "$T/issue-empty"
cat > "$T/issue-bad" <<'EOF'
{not json
EOF
cat > "$T/issue-custom" <<'EOF'
{"result":{"issue":{"identifier":"ENG-35","labels":[{"name":"documentation"}]}}}
EOF

echo "--- docs-only label"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-30 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-30
ok "docs-only ticket records triage and spec" "jq -e '.skipped==[\"triage\",\"spec\"]' '$SFT/state/claims/test-app/ENG-30/state.json' >/dev/null"
ok "docs-only ticket records docs-only reasons for both stages" "jq -e '.skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-30/state.json' >/dev/null"
ok "docs-only skip logs docs-only label twice and no policy line" "[ \$(grep -c 'skipped: docs-only label' '$SFT/logs/factory.jsonl') = 2 ] && ! grep -q 'policy asked for it' '$SFT/logs/factory.jsonl'"
ok "skip_list KEY returns triage then spec for a docs-only ticket" "[ \"\$(run skip_list ENG-30)\" = \$'triage\\nspec' ]"
ok "first_stage is architect for a docs-only ticket" "[ \"\$(run first_stage ENG-30)\" = architect ]"
ok "next_stage architect is dev for a docs-only ticket" "[ \"\$(run next_stage architect ENG-30)\" = dev ]"

echo "--- docs-only union with policy list"
update "$P" '.stages.skip=["spec"] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs-nodes"
"$B/claimctl.sh" claim ENG-31 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-31
ok "docs-only union with policy keeps stage order" "jq -e '.skipped==[\"triage\",\"spec\"]' '$SFT/state/claims/test-app/ENG-31/state.json' >/dev/null"
ok "policy stage keeps policy reason and added stage is docs-only" "jq -e '.skipReasons=={\"triage\":\"docs-only\",\"spec\":\"policy\"}' '$SFT/state/claims/test-app/ENG-31/state.json' >/dev/null"
ok "union logs one docs-only line and one policy line" "[ \$(grep -c 'skipped: docs-only label' '$SFT/logs/factory.jsonl') = 1 ] && [ \$(grep -c 'skipped: policy asked for it' '$SFT/logs/factory.jsonl') = 1 ]"
ok "labels.nodes shape is honoured" "[ \"\$(run skip_list ENG-31)\" = \$'triage\\nspec' ]"

echo "--- code ticket still runs every stage"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-code"
"$B/claimctl.sh" claim ENG-32 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-32
ok "code ticket records an empty skip list" "jq -e '.skipped==[]' '$SFT/state/claims/test-app/ENG-32/state.json' >/dev/null"
ok "code ticket logs no skipped stage" "! grep -q 'skipped:' '$SFT/logs/factory.jsonl'"
ok "code ticket first_stage is triage" "[ \"\$(run first_stage ENG-32)\" = triage ]"
ok "code ticket next_stage triage is architect" "[ \"\$(run next_stage triage ENG-32)\" = architect ]"
ok "code ticket skip_list is empty" "[ -z \"\$(run skip_list ENG-32)\" ]"

echo "--- docs-only fail safe and off switch"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-empty"
"$B/claimctl.sh" claim ENG-33 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-33
ok "empty issue response adds no docs-only skip" "jq -e '.skipped==[]' '$SFT/state/claims/test-app/ENG-33/state.json' >/dev/null && [ -z \"\$(run skip_list ENG-33)\" ]"
ok "empty issue response adds no skipped log line" "! grep -q 'skipped:' '$SFT/logs/factory.jsonl'"
export STUB_ISSUE="$T/issue-bad"
ok "unreadable issue response adds no docs-only skip" "[ -z \"\$(run skip_list ENG-30)\" ]"
export STUB_ISSUE="$T/issue-docs"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel=""'
ok "an empty docsOnlyLabel turns the docs-only rule off" "[ -z \"\$(run skip_list ENG-30)\" ]"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="documentation"'
export STUB_ISSUE="$T/issue-custom"
ok "a custom docsOnlyLabel is honoured" "[ \"\$(run skip_list ENG-35)\" = \$'triage\\nspec' ]"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
ok "a ticket with another label is not docs-only under the default" "[ -z \"\$(STUB_ISSUE='$T/issue-custom' bash -c '. \"\$0\"; skip_list ENG-35' '$B/lib.sh')\" ]"

echo "--- docs-only never skips a protected stage"
update "$P" '.stages.skip=["review"] | .stages.docsOnlyLabel="docs-only"'
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-30
ok "a protected policy name is still dropped on a docs-only ticket" "jq -e '.skipped==[\"triage\",\"spec\"]' '$SFT/state/claims/test-app/ENG-30/state.json' >/dev/null"
ok "the ignored protected name is still logged on a docs-only ticket" "grep -q 'ignored skip name: review' '$SFT/logs/factory.jsonl'"
ok "the docs-only ticket logs no policy skip line for the dropped name" "! grep -q 'skipped: policy asked for it' '$SFT/logs/factory.jsonl'"

echo "--- one skip.sh KEY run reads Linear once and logs once"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-36 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"; : > "$STUB_LOG"
"$B/skip.sh" ENG-36 > "$T/skip-out"
ok "skip.sh KEY prints the docs-only list" "[ \"\$(cat '$T/skip-out')\" = \$'triage\\nspec' ]"
ok "skip.sh KEY makes exactly one Linear issue read" "[ \$(grep -c '^orca linear issue ENG-36 --json\$' '$STUB_LOG') = 1 ]"
ok "skip.sh KEY records docs-only reasons" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-36/state.json' >/dev/null"
ok "skip.sh KEY logs each skipped stage once" "[ \$(grep -c 'skipped: docs-only label' '$SFT/logs/factory.jsonl') = 2 ]"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
BEFORE_STATE=$(cat "$SFT/state/claims/test-app/ENG-36/state.json")
: > "$SFT/logs/factory.jsonl"
"$B/skip.sh" ENG-36 > /dev/null
ok "a second skip.sh KEY writes nothing and logs nothing" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-36/state.json')\" = \"\$BEFORE_STATE\" ] && [ ! -s '$SFT/logs/factory.jsonl' ]"
# A recorded docs-only decision survives a later run when Linear is unreadable or the label is gone.
export STUB_ISSUE="$T/issue-bad"
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-36
ok "a second claimctl skip keeps the recorded docs-only list when Linear is unreadable" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-36/state.json' >/dev/null"
ok "a second claimctl skip with an unreadable issue logs nothing" "[ ! -s '$SFT/logs/factory.jsonl' ]"
"$B/skip.sh" ENG-36 > "$T/skip-out-unreadable"
ok "a second skip.sh KEY keeps the recorded docs-only list when Linear is unreadable" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-36/state.json' >/dev/null"
ok "a second skip.sh KEY still prints the recorded docs-only list when Linear is unreadable" "[ \"\$(cat '$T/skip-out-unreadable')\" = \$'triage\\nspec' ]"
ok "a second skip.sh KEY with an unreadable issue logs nothing" "[ ! -s '$SFT/logs/factory.jsonl' ]"
export STUB_ISSUE="$T/issue-code"
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-36
ok "a second claimctl skip keeps the recorded docs-only list after the label is removed" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-36/state.json' >/dev/null"
ok "a second claimctl skip after the label is removed logs nothing" "[ ! -s '$SFT/logs/factory.jsonl' ]"
export STUB_ISSUE="$T/issue-docs"

echo "--- a re-claimed ticket records a fresh decision"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-37 >/dev/null 2>&1
"$B/claimctl.sh" skip ENG-37
ok "a docs-only claim records the docs-only decision before release" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-37/state.json' >/dev/null"
"$B/claimctl.sh" release ENG-37 released
export STUB_ISSUE="$T/issue-code"
"$B/claimctl.sh" claim ENG-37 >/dev/null 2>&1
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-37
ok "a re-claimed released ticket clears the old docs-only decision and records a fresh one" "jq -e '.skipped==[] and .skipReasons=={}' '$SFT/state/claims/test-app/ENG-37/state.json' >/dev/null"
export STUB_ISSUE="$T/issue-docs"
: > "$SFT/logs/factory.jsonl"
"$B/claimctl.sh" skip ENG-37
ok "a recorded empty decision is kept when the docs-only label is added later" "jq -e '.skipped==[] and .skipReasons=={}' '$SFT/state/claims/test-app/ENG-37/state.json' >/dev/null && [ ! -s '$SFT/logs/factory.jsonl' ]"
"$B/claimctl.sh" release ENG-37 released

# An old claim with .skipped: [] and no .skipReasons is not a recorded decision.
"$B/claimctl.sh" claim ENG-38 >/dev/null 2>&1
jq '.skipped=[] | del(.skipReasons)' "$SFT/state/claims/test-app/ENG-38/state.json" > "$T/state" && mv "$T/state" "$SFT/state/claims/test-app/ENG-38/state.json"
"$B/claimctl.sh" release ENG-38 'done'
"$B/claimctl.sh" claim ENG-38 >/dev/null 2>&1
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" skip ENG-38
ok "a re-claimed old claim with .skipped: [] and no .skipReasons records a fresh docs-only decision" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-38/state.json' >/dev/null"
"$B/claimctl.sh" release ENG-38 released

echo "--- removing a policy skip keeps docs-only entries"
update "$P" '.stages.skip=["spec"] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-39 >/dev/null 2>&1
"$B/claimctl.sh" skip ENG-39
ok "a mixed docs-only claim records docs-only triage and policy spec" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"policy\"}' '$SFT/state/claims/test-app/ENG-39/state.json' >/dev/null"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
"$B/skip.sh" ENG-39 > "$T/skip-out-policy-removed"
ok "removing the policy skip keeps both stages docs-only when the fresh label is present" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-39/state.json' >/dev/null"
ok "skip.sh prints both docs-only stages after the policy skip is removed" "[ \"\$(cat '$T/skip-out-policy-removed')\" = \$'triage\\nspec' ]"

echo "--- removing a policy skip with a failed Linear read keeps docs-only entries"
update "$P" '.stages.skip=["spec"] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-40 >/dev/null 2>&1
"$B/claimctl.sh" skip ENG-40
ok "a mixed docs-only claim records the old decision before the read fails" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"policy\"}' '$SFT/state/claims/test-app/ENG-40/state.json' >/dev/null"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-bad"
"$B/skip.sh" ENG-40 > "$T/skip-out-policy-removed-unreadable"
ok "removing the policy skip with an unreadable issue keeps both stages docs-only because the claim showed docs-only" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-40/state.json' >/dev/null"
ok "skip.sh prints both docs-only stages when the policy skip is removed and the issue is unreadable" "[ \"\$(cat '$T/skip-out-policy-removed-unreadable')\" = \$'triage\\nspec' ]"

echo "--- removing a policy skip with the label gone keeps docs-only entries"
update "$P" '.stages.skip=["spec"] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-docs"
"$B/claimctl.sh" claim ENG-41 >/dev/null 2>&1
"$B/claimctl.sh" skip ENG-41
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
export STUB_ISSUE="$T/issue-code"
"$B/claimctl.sh" skip ENG-41
ok "removing the policy skip with the label gone keeps both stages docs-only because the claim showed docs-only" "jq -e '.skipped==[\"triage\",\"spec\"] and .skipReasons=={\"triage\":\"docs-only\",\"spec\":\"docs-only\"}' '$SFT/state/claims/test-app/ENG-41/state.json' >/dev/null"

echo "--- merge covers every old reason, fresh policy and fresh label combination"
"$B/claimctl.sh" claim ENG-42 >/dev/null 2>&1
MF="$SFT/state/claims/test-app/ENG-42/state.json"
matrix_bad=""
for tr in "" policy docs-only; do
  for sr in "" policy docs-only; do
    for pt in 0 1; do
      for ps in 0 1; do
        for fl in 0 1; do
          jq --arg tr "$tr" --arg sr "$sr" '
            .skipped = ((if $tr=="" then [] else ["triage"] end) + (if $sr=="" then [] else ["spec"] end))
            | .skipReasons = {}
            | (if $tr!="" then .skipReasons.triage=$tr else . end)
            | (if $sr!="" then .skipReasons.spec=$sr else . end)
          ' "$MF" > "$MF.tmp" && mv "$MF.tmp" "$MF"
          jq --argjson pt "$pt" --argjson ps "$ps" '
            .stages.skip = ((if $pt==1 then ["triage"] else [] end) + (if $ps==1 then ["spec"] else [] end))
            | .stages.docsOnlyLabel="docs-only"
          ' "$P" > "$T/edit" && mv "$T/edit" "$P"
          if [ "$fl" = 1 ]; then export STUB_ISSUE="$T/issue-docs"; else export STUB_ISSUE="$T/issue-code"; fi
          "$B/claimctl.sh" skip ENG-42 >/dev/null
          exp=$(jq -cn --arg tr "$tr" --arg sr "$sr" --argjson pt "$pt" --argjson ps "$ps" --argjson fl "$fl" '
            (if $tr=="docs-only" or $sr=="docs-only" then 1 else 0 end) as $old_docs
            | [ {stage:"triage", p:$pt}, {stage:"spec", p:$ps} ]
            | map(. as $x | .reason = (if $x.p==1 then "policy" elif $old_docs==1 then "docs-only" else "" end))
            | map(select(.reason != ""))
            | {skipped: map(.stage), skipReasons: (map({(.stage): .reason}) | add // {})}
          ')
          if ! jq -e --argjson exp "$exp" '.skipped==$exp.skipped and .skipReasons==$exp.skipReasons' "$MF" >/dev/null; then
            matrix_bad+=" old=($tr,$sr) policy=($pt,$ps) label=$fl;"
          fi
        done
      done
    done
  done
done
if [ -n "$matrix_bad" ]; then echo "  matrix failures:$matrix_bad"; fi
ok "merge keeps the docs-only decision for every old reason, fresh policy and fresh label combination" "[ -z \"\$matrix_bad\" ]"
export STUB_ISSUE="$T/issue-docs"
update "$P" '.stages.skip=[] | .stages.docsOnlyLabel="docs-only"'
for k in ENG-39 ENG-40 ENG-41 ENG-42; do "$B/claimctl.sh" release "$k" released; done

# PR skip line and unchanged intake gates.
cat > "$T/stub/git" <<'EOF'
#!/bin/bash
echo "git $*" >> "$STUB_LOG"
case " $* " in *" push "*) exit 0;; esac
exec /usr/bin/git "$@"
EOF
chmod +x "$T/stub/git"
export STUB_PR_BODY="$T/log/pr-body"
export STUB_RELATIONS="" STUB_ISSUES=""
mkdir -p "$HOME/orca/workspaces/test-app/eng-1-test"

skip_above_ai() {
  awk '
    BEGIN { s=0; a=0; t="Skipped stages: triage, spec (the policy asked for it)." }
    $0==t { s=NR }
    $0=="Authored by AI" { a=NR }
    END { exit !(s>0 && a>0 && s<a) }
  ' "$1"
}

update "$P" '.stages.skip=["triage","spec"]'
"$B/claimctl.sh" skip ENG-1
printf 'Summary\n\nAuthored by AI\n' > "$T/body"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: x (ENG-1)" "$T/body" > "$T/pr-out" 2>&1 || rc=$?
ok "pr.sh adds the recorded skip line above Authored by AI" "[ $rc = 0 ] && grep -qxF 'Skipped stages: triage, spec (the policy asked for it).' '$STUB_PR_BODY' && skip_above_ai '$STUB_PR_BODY'"
ok "pr.sh leaves the original body file unchanged" "grep -qxF 'Authored by AI' '$T/body' && ! grep -q 'Skipped stages' '$T/body'"

jq 'del(.skipped)' "$SFT/state/claims/test-app/ENG-1/state.json" > "$T/state" && mv "$T/state" "$SFT/state/claims/test-app/ENG-1/state.json"
printf 'Summary\n\nAuthored by AI\n' > "$T/body2"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: x (ENG-1)" "$T/body2" > "$T/pr-out2" 2>&1 || rc=$?
ok "with no skipped field, pr.sh adds no skip line and still ends in Authored by AI" "[ $rc = 0 ] && ! grep -q 'Skipped stages' '$STUB_PR_BODY' && [ \"\$(tail -1 '$STUB_PR_BODY')\" = 'Authored by AI' ]"

jq '.skipped=[]' "$SFT/state/claims/test-app/ENG-1/state.json" > "$T/state" && mv "$T/state" "$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: x (ENG-1)" "$T/body2" > "$T/pr-out3" 2>&1 || rc=$?
ok "with an empty skipped field, pr.sh adds no skip line and still ends in Authored by AI" "[ $rc = 0 ] && ! grep -q 'Skipped stages' '$STUB_PR_BODY' && [ \"\$(tail -1 '$STUB_PR_BODY')\" = 'Authored by AI' ]"

skip_line_above_ai() {
  awk -v t="$2" 'BEGIN { s=0; a=0 } $0==t { s=NR } $0=="Authored by AI" { a=NR } END { exit !(s>0 && a>0 && s<a) }' "$1"
}
mkdir -p "$HOME/orca/workspaces/test-app/eng-30-test" "$HOME/orca/workspaces/test-app/eng-31-test" "$HOME/orca/workspaces/test-app/eng-36-test"
printf 'Summary\n\nAuthored by AI\n' > "$T/body-docs"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-36 "docs: x (ENG-36)" "$T/body-docs" > "$T/pr-out-docs" 2>&1 || rc=$?
ok "pr.sh docs-only skip line names docs-only label" "[ $rc = 0 ] && grep -qxF 'Skipped stages: triage, spec (docs-only label).' '$STUB_PR_BODY'"
ok "pr.sh docs-only skip line sits above Authored by AI" "skip_line_above_ai '$STUB_PR_BODY' 'Skipped stages: triage, spec (docs-only label).'"
ok "pr.sh leaves the original docs-only body file unchanged" "grep -qxF 'Authored by AI' '$T/body-docs' && ! grep -q 'Skipped stages' '$T/body-docs'"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-31 "docs: y (ENG-31)" "$T/body-docs" > "$T/pr-out-mixed" 2>&1 || rc=$?
ok "pr.sh mixed reasons are shown per stage in stage order" "[ $rc = 0 ] && grep -qxF 'Skipped stages: triage (docs-only label), spec (the policy asked for it).' '$STUB_PR_BODY'"
ok "pr.sh mixed skip line sits above Authored by AI" "skip_line_above_ai '$STUB_PR_BODY' 'Skipped stages: triage (docs-only label), spec (the policy asked for it).'"
jq '.skipped=["triage","spec"] | del(.skipReasons)' "$SFT/state/claims/test-app/ENG-30/state.json" > "$T/state" && mv "$T/state" "$SFT/state/claims/test-app/ENG-30/state.json"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-30 "docs: z (ENG-30)" "$T/body-docs" > "$T/pr-out-legacy" 2>&1 || rc=$?
ok "a claim without skipReasons keeps the policy wording" "[ $rc = 0 ] && grep -qxF 'Skipped stages: triage, spec (the policy asked for it).' '$STUB_PR_BODY'"
ok "a claim without skipReasons still puts the line above Authored by AI" "skip_line_above_ai '$STUB_PR_BODY' 'Skipped stages: triage, spec (the policy asked for it).'"
for k in ENG-30 ENG-31 ENG-32 ENG-33 ENG-36; do "$B/claimctl.sh" release "$k" released; done

# pr.sh must exit 5 (busy), not 0 (opened), when the per-ticket claim lock is held.
echo "--- pr exits 5 when the per-ticket claim lock is busy"
"$B/claimctl.sh" lock ENG-1
CLOCK="$SFT/state/locks/claim-test-app-ENG-1"
BEFORE=$(grep -c '^gh pr create' "$STUB_LOG" 2>/dev/null || echo 0)
rc=0; "$B/pr.sh" ENG-1 "feat: x (ENG-1)" "$T/body2" > "$T/pr-busy.out" 2>&1 || rc=$?
AFTER=$(grep -c '^gh pr create' "$STUB_LOG" 2>/dev/null || echo 0)
ok "pr.sh with the claim lock held exits 5" "[ $rc = 5 ]"
ok "pr.sh with the claim lock held reports claim busy" "grep -q 'claim busy' '$T/pr-busy.out'"
ok "pr.sh with the claim lock held opens no PR" "[ $BEFORE = $AFTER ]"
ok "pr.sh leaves the held claim lock in place" "[ -d '$CLOCK' ]"
"$B/claimctl.sh" unlock ENG-1

# pr.sh must fail loudly, not silently drop the skip line, when the claim cannot be read.
mkdir -p "$HOME/orca/workspaces/test-app/eng-404-test"
BEFORE=$(grep -c '^gh pr create' "$STUB_LOG" 2>/dev/null || echo 0)
rc=0; "$B/pr.sh" ENG-404 "feat: x (ENG-404)" "$T/body2" > "$T/pr-out4" 2> "$T/pr-err4" || rc=$?
AFTER=$(grep -c '^gh pr create' "$STUB_LOG" 2>/dev/null || echo 0)
ok "pr.sh fails loudly when the claim cannot be read" "[ $rc != 0 ] && grep -q 'cannot read claim ENG-404' '$T/pr-err4'"
ok "pr.sh with an unreadable claim does not open a PR" "[ $BEFORE = $AFTER ]"

cat > "$T/relations-blocked" <<'EOF'
{"result":{"relations":[{"id":"r1","direction":"inbound","type":"blocks","relatedIssue":{"identifier":"ENG-9","state":{"name":"In Progress"}}}],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":1,"cap":100,"capReached":false,"hasMore":false}}}}}
EOF
cat > "$T/issues-none" <<'EOF'
{"result":{"issues":[
  {"identifier":"ENG-10","title":"Excluded label work","labels":[{"name":"needs-human"}]},
  {"identifier":"ENG-11","title":"[TEST] throwaway","labels":[]},
  {"identifier":"ENG-12","title":"Blocked work","labels":[]}
]}}
EOF
update "$P" '.stages.skip=["triage"] | .linear.excludedLabels=["needs-human"] | .linear.excludedTitlePrefixes=["[TEST]"] | .linear.onlyIssues=[]'
export STUB_RELATIONS="$T/relations-blocked"
: > "$SFT/logs/factory.jsonl"
rc=0; "$B/claimctl.sh" claim ENG-2 > "$T/claim-out" 2>&1 || rc=$?
ok "with triage off, claim still refuses a blocked ticket" "[ $rc = 1 ] && [ ! -d '$SFT/state/claims/test-app/ENG-2' ] && grep -q 'skip: blocked by ENG-9 (In Progress)' '$SFT/logs/factory.jsonl'"

export STUB_ISSUES="$T/issues-none"
: > "$STUB_LOG"
rc=0; "$SFT/precheck-intake.sh" > "$T/pre-out" 2> "$T/pre-err" || rc=$?
ok "with triage off, precheck still exits 1 when no ticket passes the label, team, project, assignee and blocker filters" "[ $rc = 1 ] && grep -q 'orca linear list-issues --team ENG --project Test App --state Todo --label agent-ready --assignee me --json' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
