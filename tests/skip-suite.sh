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
