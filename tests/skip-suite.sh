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
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*"--relations --json") echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
