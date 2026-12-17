#!/bin/bash
# tests/recover-suite.sh [REPO_DIR]
# Stub test for bin/recover.sh. It uses a fake HOME, a local bare remote and stub gh and orca that record every call.
# A claim sits in the dev stage with no dispatch and no worktree, so recover.sh must create the worktree and then
# immediately clear the parent that Orca records when the create runs from a bot chat. Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-recover-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Recover the claim","description":"A worktree must exist before the dev worker starts."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "worktree create") mkdir -p "$HOME/orca/workspaces/test-app/eng-1-recovered";;
  "orchestration worker-start") echo '{"ok":true,"result":{"dispatchId":"disp-1"}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

# A real checkout with a local bare origin so recover.sh's fetch succeeds without the network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
[ ! -e "$HOME/orca/workspaces/test-app/eng-1-recovered" ]

: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/recover" 2>&1; rc=$?
ok "recover.sh resumes the dev claim with no live worker and no worktree" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover'"
ok "the missing worktree is created on branch factory/ENG-1" "grep -q '^orca worktree create .*--branch factory/ENG-1' '$STUB_LOG'"
ok "worktree set --no-parent follows the create immediately" "awk '/^orca worktree create /{c=NR} /^orca worktree set .*--no-parent/{s=NR} END{exit !(c && s && s==c+1)}' '$STUB_LOG'"
ok "the set command names the worktree that was just created" "grep -qx 'orca worktree set --worktree path:$HOME/orca/workspaces/test-app/eng-1-recovered --no-parent' '$STUB_LOG'"
ok "starting the stage worker only reuses the worktree, no create flags" "grep -q '^orca orchestration worker-start --worktree path:$HOME/orca/workspaces/test-app/eng-1-recovered ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start .*--repo' '$STUB_LOG'"
ok "PLAYBOOK tells the lead to clear the parent after the manual create" "grep -q 'orca worktree set --worktree path:' '$D/docs/PLAYBOOK.md'"
ok "GUIDE explains why the set command is needed" "grep -q 'orca worktree set --worktree path:' '$D/docs/GUIDE.md'"

jq '.stages.skip=["spec","review"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" set-stage ENG-1 spec
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-skip" 2>&1; rc=$?
ok "recover.sh resumes past the skipped spec stage" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-skip'"
ok "the resumed claim's stage is dev, never spec" "jq -e '.stage==\"dev\"' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "the log says spec was skipped because the policy asked for it" "grep -q 'skipped: policy asked for it' '$SFT/logs/factory.jsonl'"
ok "recover logs the skipped stage once" "[ \$(grep -c 'skipped: policy asked for it' '$SFT/logs/factory.jsonl') = 1 ]"
ok "recover logs the ignored protected name" "grep -q 'ignored skip name: review' '$SFT/logs/factory.jsonl'"

echo "--- DEV-255: recover leaves a review-wait claim to watchdog.sh"
RF="$SFT/state/claims/test-app/ENG-1/state.json"
NOW_S=$(date -u +%s); RW_FUTURE=$((NOW_S+600)); RW_PAST=$((NOW_S-600))
for ru in "$RW_FUTURE" "$RW_PAST"; do
  jq -n --arg k ENG-1 --arg r acme/test-app --arg u "$ru" \
    '{issue:$k,repo:$r,owner:"factory-lead",startedAt:"2020-01-01T00:00:00Z",attempts:0,stage:"ci-wait",stageStartedAt:"2020-01-01T00:00:00Z",updatedAt:"2020-01-01T00:00:00Z",reviewWaitUntil:$u,prNumber:5,mergeSubject:"Test (#5)"}' > "$RF"
  : > "$STUB_LOG"
  "$SFT/bin/recover.sh" > "$T/log/recover-rw" 2>&1; rc=$?
  ok "reviewWait $([ "$ru" = "$RW_FUTURE" ] && echo future || echo past): recover skips with no attempt and no merge rerun" "[ $rc = 0 ] && grep -q 'skip ENG-1: waiting for automated reviews' '$T/log/recover-rw' && ! grep -q 'restarted merge' '$T/log/recover-rw' && jq -e '.attempts==0 and .stage==\"ci-wait\"' '$RF' >/dev/null"
  ok "reviewWait $([ "$ru" = "$RW_FUTURE" ] && echo future || echo past): recover made no forge call" "[ ! -s '$STUB_LOG' ]"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
