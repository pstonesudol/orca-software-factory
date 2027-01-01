#!/bin/bash
# tests/recover-suite.sh [REPO_DIR]
# Stub test for bin/recover.sh. It uses a fake HOME, a local bare remote and stub gh and orca that record every call.
# A claim sits in the dev stage with no dispatch and no worktree, so recover.sh must create the worktree and then
# immediately clear the parent that Orca records when the create runs from a bot chat. Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-recover-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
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
  "pr list "*)
    [ "${STUB_PR_LIST_EMPTY:-0}" = 1 ] && { printf '[]\n'; exit 0; }
    printf '[{"number":5,"state":"%s","title":"%s","headBranch":"factory/ENG-1","labels":%s,"headSha":"%s","mergeable":"%s"}]\n' "${STUB_PR_STATE:-open}" "${STUB_PR_TITLE-fix: recover}" "${STUB_PR_LABELS_JSON:-[]}" "${STUB_PR_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" "${STUB_PR_MERGEABLE:-clean}"; exit 0;;
  "api graphql"*)
    [ "${STUB_THREADS_FAIL:-0}" = 1 ] && { echo "gh: simulated graphql failure" >&2; exit 1; }
    echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api "*"/pulls/"*"/reviews "*)
    [ "${STUB_REVIEWS_FAIL:-0}" = 1 ] && { echo "gh: simulated reviews failure" >&2; exit 1; }
    if [ -n "${STUB_LATEST_REVIEWS_JSON:-}" ]; then
      printf '%s' "$STUB_LATEST_REVIEWS_JSON" | jq -c '.[] | {login, state, at: (.at // "2026-01-01T00:00:00Z")}'
    fi
    exit 0;;
  *"statusCheckRollup"*)
    printf '%s\n' "${STUB_CHECKS_JSON:-[]}"; exit 0;;
  api\ repos/*activity*)
    printf '%s\n' "${STUB_PUSHED_AT:-}"; exit 0;;
  "pr view "*"--json labels"*)
    if [ "${STUB_APPROVED:-0}" = 1 ]; then printf '{"labels":["merge-approved"]}\n'; else printf '{"labels":[]}\n'; fi; exit 0;;
  "api user "*)
    echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "api -H"*"compare/"*)
    if [ "${STUB_COMPARE_FAIL:-0}" = 1 ]; then echo "stub compare failure" >&2; exit 1; fi
    case "$*" in
      *"compare/main...${STUB_GREEN_HEAD:-greenhead}"*) printf '%s\n' "${STUB_OLD_DIFF:-diff --git a b}";;
      *"compare/main...${STUB_NEW_HEAD:-newhead}"*) printf '%s\n' "${STUB_NEW_DIFF:-diff --git a b}";;
      *) printf 'diff --git a b\n';;
    esac; exit 0;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    [ "${STUB_MERGE_BASE_FAIL:-0}" = 1 ] && { echo "stub merge base failure" >&2; exit 1; }
    case "$*" in
      *"compare/main...${STUB_GREEN_HEAD:-greenhead}"*) printf '%s\n' "${STUB_GREEN_MB-greenmb}";;
      *"compare/main...${STUB_NEW_HEAD:-newhead}"*) printf '%s\n' "${STUB_NEW_MB-newmb}";;
      *) printf '%s\n' "${STUB_MERGE_BASE:-mb}";;
    esac; exit 0;;
  "pr view "*"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  "pr view "*)
    printf '{"state":"%s","headSha":"%s"}\n' "${STUB_PR_STATE:-open}" "${STUB_PR_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    [ "${STUB_LINEAR_FAIL:-0}" = 1 ] && exit 1
    LBL=$(cat "${STUB_LINEAR_LABELS_FILE:-/dev/null}" 2>/dev/null) || LBL=""
    [ -n "$LBL" ] || LBL='[]'
    ST="${STUB_LINEAR_STATE-In Progress}"
    STATE_JSON=",\"state\":{\"name\":\"$ST\"}"
    case "${STUB_LINEAR_STATE_MISSING:-0}" in
      1) STATE_JSON=',"state":null';;
      missing) STATE_JSON="";;
    esac
    printf '{"result":{"issue":{"identifier":"ENG-1","title":"Recover the claim","description":"A worktree must exist before the dev worker starts.","labels":%s%s},"comments":[],"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false},"comments":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}\n' "$LBL" "$STATE_JSON";;
  "linear status set") echo "Set $4 to ${6:-Done}";;
  "linear label")
    [ "${STUB_LINEAR_LABEL_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "linear comment")
    [ "${STUB_LINEAR_COMMENT_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "worktree create") mkdir -p "$HOME/orca/workspaces/test-app/eng-1-recovered";;
  "orchestration worker-show")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    case " ${STUB_WORKER_SHOW_FAIL_IDS:-} " in *" $d "*) echo "simulated worker-show failure for $d" >&2; exit 1;; esac
    [ "${STUB_WORKER_SHOW_FAIL:-0}" = 1 ] && exit 1
    for pair in ${STUB_HANDOVER_MAP:-}; do
      if [ "${pair%%=*}" = "$d" ]; then
        to=${pair#*=}
        printf '{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"},"liveness":{"verdict":"exited"}},"handedOnTo":"%s"}}\n' "$to"
        exit 0
      fi
    done
    case " ${STUB_HANDOVER_LIVE:-} " in
      *" $d "*)
        now_ms=$(( $(date +%s) * 1000 ))
        printf '{"ok":true,"result":{"stage":"running","dispatch":{"status":"dispatched"},"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running","activity":"working"},"liveness":{"verdict":"live"},"evidence":{"lastObservedAt":%s}}}}\n' "$now_ms"
        exit 0;;
    esac
    echo '{"ok":true,"result":{"stage":"settled"}}';;
  "orchestration worker-start") echo '{"ok":true,"result":{"dispatchId":"disp-1"}}';;
  "orchestration worker-list")
    echo "worker-list-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
    echo "worker-list-term ${ORCA_TERMINAL_HANDLE:-unset}" >> "$STUB_LOG"
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    [ "${STUB_WORKER_LIST_EMPTY:-0}" = 1 ] && exit 0
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls" STUB_LINEAR_LABELS_FILE="$T/linear-labels.json"

# A real checkout with a local bare origin so recover.sh's fetch succeeds without the network.
git_init_fast "$T/co"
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
ok "playbook pipeline tells the lead to clear the parent after the manual create" "grep -q 'orca worktree set --worktree path:' '$D/docs/playbook/pipeline.md'"
ok "guide how-it-runs explains why the set command is needed" "grep -q 'orca worktree set --worktree path:' '$D/docs/guide/how-it-runs.md'"

jq '.stages.skip=["spec","review"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" set-stage ENG-1 spec
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-skip" 2>&1; rc=$?
ok "recover.sh resumes past the skipped spec stage" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-skip'"
ok "the resumed claim's stage is dev, never spec" "jq -e '.stage==\"dev\"' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "the log says spec was skipped because the policy asked for it" "grep -q 'skipped: policy asked for it' '$SFT/logs/factory.jsonl'"
ok "recover logs the skipped stage once" "[ \$(grep -c 'skipped: policy asked for it' '$SFT/logs/factory.jsonl') = 1 ]"
ok "recover logs the ignored protected name" "grep -q 'ignored skip name: review' '$SFT/logs/factory.jsonl'"

echo "--- docs-only recorded reason on the claim"
jq '.stages.skip=[]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" set-stage ENG-1 spec
jq '.skipped=["spec"] | .skipReasons={"spec":"docs-only"} | .stage="spec"' "$SFT/state/claims/test-app/ENG-1/state.json" > "$T/state" && mv "$T/state" "$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-docs-only-dry" 2>&1; rc=$?
ok "recover --dry advances past the recorded docs-only skip" "[ $rc = 0 ] && grep -q 'WOULD advance ENG-1 past skipped stage spec to dev' '$T/log/recover-docs-only-dry'"
ok "recover --dry reads the Linear ticket once for the finished-ticket gate" "[ \$(grep -c '^orca linear issue ' '$STUB_LOG') = 1 ]"
"$SFT/bin/recover.sh" > "$T/log/recover-docs-only" 2>&1; rc=$?
ok "recover.sh resumes past the skipped docs-only stage" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-docs-only'"
ok "the resumed claim's stage is dev for the docs-only skip" "jq -e '.stage==\"dev\"' '$SFT/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "recover logs the recorded docs-only reason and the next stage" "grep -q 'skipped: docs-only label, resuming at dev' '$SFT/logs/factory.jsonl'"
ok "recover logs the docs-only skipped stage once" "[ \$(grep -c 'skipped: docs-only label' '$SFT/logs/factory.jsonl') = 1 ]"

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
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewWaitUntil null
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewWaitHead null

# Race: claim at the attempts cap in stage merging while bin/merge.sh holds the per-PR lock.
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
jq '.attempts=3' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-1" 90
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-merge" 2>&1; rc=$?
ok "recover.sh skips a claim whose PR lock is held at the attempts cap" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation' '$T/log/recover-merge'"
ok "recover.sh does not release the held claim" "! grep -q 'released ENG-1' '$T/log/recover-merge'"
ok "the held claim keeps its stage and attempts" "jq -e '.stage==\"merging\" and .attempts==3' '$F' >/dev/null"
ok "no redundant merge is started while the lock is held" "! grep -q 'restarted merge' '$T/log/recover-merge' && ! grep -q 'merge.sh' '$STUB_LOG'"

"$SFT/bin/lock.sh" release pr-5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-merge-free" 2>&1; rc=$?
ok "once the lock is released, recover.sh releases at the cap" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-merge-free'"
ok "recover.sh records the factory release reason on the claim" "jq -e '(.factoryReleaseReason // \"\") != \"\"' '$F' >/dev/null"

# show() directly: missing lock, owned fresh/stale lock, and ownerless fresh/stale directory.
out=$("$SFT/bin/lock.sh" show pr-7 2>&1); rc=$?
ok "show reports a missing lock as not held" "[ $rc = 1 ] && [ -z \"\$out\" ]"
"$SFT/bin/lock.sh" acquire pr-7 "merge-ENG-1" 90
out=$("$SFT/bin/lock.sh" show pr-7 2>&1); rc=$?
ok "show reports a fresh owned lock as held by its owner" "[ $rc = 0 ] && [ \"\$out\" = merge-ENG-1 ]"
jq '.since="2000-01-01T00:00:00Z"' "$SFT/state/locks/pr-test-app-7/owner.json" > "$T/owner.tmp" && mv "$T/owner.tmp" "$SFT/state/locks/pr-test-app-7/owner.json"
if "$SFT/bin/lock.sh" show pr-7 >/dev/null 2>&1; then ok "show reports a stale owned lock as not held" "false"; else ok "show reports a stale owned lock as not held" "true"; fi
"$SFT/bin/lock.sh" release pr-7

# Race: acquire has made the lock directory but has not written owner.json yet.
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
jq '.attempts=3' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-1" 90
rm -f "$SFT/state/locks/pr-test-app-5/owner.json"
out=$("$SFT/bin/lock.sh" show pr-5 2>&1); rc=$?
ok "show reports an ownerless fresh lock directory as held by unknown" "[ $rc = 0 ] && [ \"\$out\" = unknown ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-ownerless" 2>&1; rc=$?
ok "recover.sh skips a claim while its PR lock directory has no owner.json yet" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation' '$T/log/recover-ownerless'"
ok "recover.sh does not release the claim during the owner.json write window" "! grep -q 'released ENG-1' '$T/log/recover-ownerless' && jq -e '.stage==\"merging\" and .attempts==3' '$F' >/dev/null"
if ACQUIRE_GRACE_SEC=0 "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1; then ok "ACQUIRE_GRACE_SEC overrides the ownerless grace period" "false"; else ok "ACQUIRE_GRACE_SEC overrides the ownerless grace period" "true"; fi

# acquire must agree with show(): a second acquire against the same fresh ownerless lock
# directory (mkdir done, owner.json not yet written) must fail rather than steal the lock
# while within the grace period, and must take it over once that period has passed.
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-2" 90 >/dev/null 2>&1; rc=$?
ok "acquire fails against a fresh ownerless lock directory within the grace period" "[ $rc = 1 ]"
ok "the fresh ownerless lock directory is not stolen" "[ ! -f '$SFT/state/locks/pr-test-app-5/owner.json' ]"
ACQUIRE_GRACE_SEC=0 "$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-2" 90 >/dev/null 2>&1; rc=$?
ok "acquire takes over the ownerless lock directory once past the grace period" "[ $rc = 0 ]"
ok "the lock is now owned by the second acquirer" "[ \"\$(jq -r .owner '$SFT/state/locks/pr-test-app-5/owner.json')\" = merge-ENG-2 ]"

# Race: acquire has written owner.json but the content has not landed yet, so a reader
# sees it empty (the write is no longer truncate-in-place, but the grace check must still
# cover a since that cannot be read at all, from this or any other cause).
: > "$SFT/state/locks/pr-test-app-5/owner.json"
out=$("$SFT/bin/lock.sh" show pr-5 2>&1); rc=$?
ok "show treats an empty owner.json as the ownerless grace case, not immediately stale" "[ $rc = 0 ] && [ \"\$out\" = unknown ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-empty-owner" 2>&1; rc=$?
ok "recover.sh skips a claim while owner.json is empty mid-write" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation' '$T/log/recover-empty-owner'"
ok "recover.sh does not release the claim during the empty owner.json window" "! grep -q 'released ENG-1' '$T/log/recover-empty-owner' && jq -e '.stage==\"merging\" and .attempts==3' '$F' >/dev/null"

# A stale ownerless directory is an abandoned acquisition, not a live lock.
touch -t 200001010000 "$SFT/state/locks/pr-test-app-5"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
out=$("$SFT/bin/lock.sh" show pr-5 2>&1); rc=$?
ok "show reports a stale ownerless lock directory as not held" "[ $rc = 1 ] && [ -z \"\$out\" ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-abandoned" 2>&1; rc=$?
ok "recover.sh releases at the cap when the ownerless lock directory is past its grace period" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-abandoned'"
rm -rf "$SFT/state/locks/pr-test-app-5"

# A claim parked on an owner decision (onHold true) is skipped, not relaunched.
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
"$SFT/bin/claimctl.sh" set-field ENG-1 onHold true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-on-hold" 2>&1; rc=$?
ok "recover.sh skips a claim parked on an owner decision" "[ $rc = 0 ] && grep -q 'skip ENG-1: parked on owner decision (no recovery)' '$T/log/recover-on-hold'"
ok "recover.sh does not relaunch an onHold claim" "! grep -q 'resumed ENG-1 at dev' '$T/log/recover-on-hold' && ! grep -q 'worker-start' '$STUB_LOG'"

"$SFT/bin/claimctl.sh" set-field ENG-1 blockerIssue DEV-9
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-blocker-hold" 2>&1; rc=$?
ok "recover.sh names the blocker for a blocker hold" "[ $rc = 0 ] && grep -q 'skip ENG-1: waiting for DEV-9 (bin/release-holds.sh handles it)' '$T/log/recover-blocker-hold'"
ok "recover.sh does not relaunch a blocker-held claim" "! grep -q 'resumed ENG-1' '$T/log/recover-blocker-hold' && ! grep -q 'worker-start' '$STUB_LOG'"

"$SFT/bin/claimctl.sh" set-field ENG-1 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-1 waitingForPr 144
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-wait-pr" 2>&1; rc=$?
ok "recover.sh names a recorded PR wait with no recovery and no automatic release" "[ $rc = 0 ] && grep -q 'skip ENG-1: parked waiting for PR 144 (no recovery, no automatic release)' '$T/log/recover-wait-pr' && ! grep -q 'bin/release-holds.sh handles it' '$T/log/recover-wait-pr'"
ok "recover.sh does not relaunch a recorded PR wait" "! grep -q 'resumed ENG-1' '$T/log/recover-wait-pr' && ! grep -q 'worker-start' '$STUB_LOG'"

"$SFT/bin/claimctl.sh" set-field ENG-1 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-1 waitingForIssue DEV-9
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-wait-issue" 2>&1; rc=$?
ok "recover.sh names a recorded ticket wait with no recovery and no automatic release" "[ $rc = 0 ] && grep -q 'skip ENG-1: parked waiting for DEV-9 (no recovery, no automatic release)' '$T/log/recover-wait-issue' && ! grep -q 'bin/release-holds.sh handles it' '$T/log/recover-wait-issue'"
ok "recover.sh does not relaunch a recorded ticket wait" "! grep -q 'resumed ENG-1' '$T/log/recover-wait-issue' && ! grep -q 'worker-start' '$STUB_LOG'"

# Clearing onHold after a 120 minute park (default 45 minute limit) refreshes progress at the same time.
OLD=$(utc_ago 120 M)
jq --arg o "$OLD" '.stage="dev" | .stageStartedAt=$o | .updatedAt=$o | .startedAt=$o | .onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-field ENG-1 onHold false
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
watchdog_out=$("$SFT/bin/watchdog.sh" --dry 2>&1); rc=$?
ok "clearing onHold refreshes the claim's progress timestamp" "jq -e --arg o '$OLD' '.onHold==false and .stageStartedAt != \$o' '$F' >/dev/null"
ok "watchdog does not release a claim resumed by clearing onHold" "[ $rc = 0 ] && echo \"\$watchdog_out\" | grep -q 'ok ENG-1: stage dev, .*m of 45m' && ! echo \"\$watchdog_out\" | grep -q 'WOULD release ENG-1'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-resumed" 2>&1; rc=$?
ok "recover.sh --dry does not refuse a claim resumed by clearing onHold as stale" "[ $rc = 0 ] && ! grep -q 'skip ENG-1: idle .*the watchdog handles it' '$T/log/recover-resumed' && grep -q 'WOULD resume ENG-1: relaunch stage dev' '$T/log/recover-resumed'"

# Recovery against merge: a live merge.sh holds the per-ticket claim lock at the attempts cap.
echo "--- per-ticket claim lock held during a merge"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
CLOCK="$SFT/state/locks/claim-test-app-ENG-1"
OWNER_BEFORE=$(cat "$CLOCK/owner.json")
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-claim-busy" 2>&1; rc=$?
ok "recover.sh skips a claim whose per-ticket lock is held at the attempts cap" "[ $rc = 0 ] && grep -q 'skip ENG-1: claim busy' '$T/log/recover-claim-busy'"
ok "recover.sh leaves the held per-ticket claim lock in place" "[ -d '$CLOCK' ] && [ \"\$(cat '$CLOCK/owner.json')\" = '$OWNER_BEFORE' ]"
ok "recover.sh does not release the held claim" "! grep -q 'released ENG-1' '$T/log/recover-claim-busy'"
ok "the held claim keeps its stage and attempts" "jq -e '.stage==\"merging\" and .attempts==3' '$F' >/dev/null"
ok "no redundant merge is started while the per-ticket lock is held" "! grep -q 'restarted merge' '$T/log/recover-claim-busy' && ! grep -q 'merge.sh' '$STUB_LOG'"
"$SFT/bin/claimctl.sh" unlock ENG-1

# A stale per-ticket claim lock is still taken over and recovery resumes.
echo "--- stale per-ticket claim lock recovery"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
jq '.since="2000-01-01T00:00:00Z"' "$CLOCK/owner.json" > "$T/owner.tmp" && mv "$T/owner.tmp" "$CLOCK/owner.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-claim-stale" 2>&1; rc=$?
ok "recover.sh takes over a stale per-ticket claim lock and resumes the stage" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-claim-stale'"
ok "the stale per-ticket claim lock takeover is logged" "grep -q 'stale lock claim-test-app-ENG-1' '$SFT/logs/factory.jsonl'"
ok "the recovered worker starts once and the stale claim lock is gone" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ ! -d '$CLOCK' ]"

# run.sh returning 5 (busy) must burn no attempt and print no "resumed".
echo "--- run.sh busy exit 5 burns no attempt"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$SFT/bin/run.sh" "$T/real-run.sh"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
echo "run.sh stub busy" >&2
exit 5
EOS
chmod +x "$SFT/bin/run.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-run-busy" 2>&1; rc=$?
cp "$T/real-run.sh" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "recover.sh treats run.sh exit 5 as busy and retries next sweep" "[ $rc = 0 ] && grep -q 'skip ENG-1: stage dev busy' '$T/log/recover-run-busy'"
ok "recover.sh prints no resumed when run.sh is busy" "! grep -q 'resumed ENG-1' '$T/log/recover-run-busy'"
ok "recover.sh burns no attempt when run.sh is busy" "jq -e '.attempts==0 and .stage==\"dev\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
ok "recover.sh starts no worker when run.sh is busy" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

echo "--- run.sh unknown exit 7 is not reported as resumed or as a clean failure"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$SFT/bin/run.sh" "$T/real-run.sh"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" set-stage "$1" "$2" "disp-unknown-1"
exit 7
EOS
chmod +x "$SFT/bin/run.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-run-unknown" 2>&1; rc=$?
cp "$T/real-run.sh" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "recover.sh treats run.sh exit 7 as unknown and leaves the claim active" "[ $rc = 0 ] && grep -q 'start result unknown' '$T/log/recover-run-unknown' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-unknown-1\" and .attempts==1 and (has(\"releasedAt\")|not)' '$F' >/dev/null"
ok "recover.sh does not report an unknown start as resumed or as a clean failure" "! grep -q 'resumed ENG-1' '$T/log/recover-run-unknown' && ! grep -q 'resume of ENG-1 failed' '$T/log/recover-run-unknown'"

echo "--- run.sh killed by a signal (exit 143) is also an unknown start result"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$SFT/bin/run.sh" "$T/real-run.sh"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" set-stage "$1" "$2" "disp-unknown-sig"
exit 143
EOS
chmod +x "$SFT/bin/run.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-run-signal" 2>&1; rc=$?
cp "$T/real-run.sh" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "recover.sh treats run.sh exit 143 as unknown and leaves the claim active with one attempt" "[ $rc = 0 ] && grep -q 'start result unknown' '$T/log/recover-run-signal' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-unknown-sig\" and .attempts==1 and (has(\"releasedAt\")|not)' '$F' >/dev/null"
ok "recover.sh names the signal exit and a possibly running worker in the output and log" "grep -q 'killed by signal, exit 143; worker may be running' '$T/log/recover-run-signal' && grep -q 'killed by signal, exit 143; worker may be running' '$SFT/logs/factory.jsonl'"
ok "recover.sh does not report a signal-killed start as resumed or as a clean failure" "! grep -q 'resumed ENG-1' '$T/log/recover-run-signal' && ! grep -q 'resume of ENG-1 failed' '$T/log/recover-run-signal'"

echo "--- DEV-582: shared stage_role maps the fix stage to pr-maintenance"
rc=0
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
ROLE=$( cd "$SFT/bin" && bash -c '. ./lib.sh; stage_role fix' ) || rc=$?
ok "stage_role maps fix to pr-maintenance" "[ $rc = 0 ] && [ \"\$ROLE\" = pr-maintenance ]"
ok "recover.sh resolves the stage role through the shared stage_role map" "grep -qF 'role_of() { stage_role \"\$1\"; }' '$D/bin/recover.sh'"

echo "--- DEV-582: recovery relaunches a claude/ review worker in Claude Code"
jq '.enabled=true | .models["code-reviewer"]=["claude/claude-sonnet-5-6","claude/claude-opus-5-6"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-claude" 2>&1; rc=$?
ok "claude recovery: recover.sh resumes the review claim" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-claude'"
ok "claude recovery: the recorded worker-start uses --agent claude --model claude-sonnet-5-6" "grep -q '^orca orchestration worker-start .* --agent claude --model claude-sonnet-5-6 ' '$STUB_LOG'"
ok "claude recovery: the recorded worker-start uses no --agent opencode" "! grep -q '^orca orchestration worker-start .*--agent opencode' '$STUB_LOG'"
ok "claude recovery: records the dispatch on the claim" "jq -e '.dispatchId==\"disp-1\" and .stage==\"review\"' '$F' >/dev/null"

echo "--- DEV-241: an approved review defers to the merge queue"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
NOW_S=$(date -u +%FT%TZ)
jq --arg n "$NOW_S" '.reviewRoute="bot" | .botSentAt=$n | .botReplyAt=$n | .botVerdict="APPROVED" | .reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | .prNumber=5 | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-1" 90
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-approved-held" 2>&1; rc=$?
ok "approved review with held PR lock: recover.sh skips the claim" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation' '$T/log/recover-approved-held'"
ok "approved review with held PR lock: no review worker is relaunched" "! grep -q 'resumed ENG-1 at review' '$T/log/recover-approved-held' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG'"
ok "approved review with held PR lock: stage, attempts, approval and route are unchanged" "jq -e '.stage==\"review\" and .attempts==0 and .reviewApproved==true and .reviewRoute==\"bot\"' '$F' >/dev/null"

"$SFT/bin/lock.sh" release pr-5
cp "$F" "$T/approved-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-approved-dry" 2>&1; rc=$?
ok "approved review --dry would rerun the merge queue" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-approved-dry'"
ok "approved review --dry does not resume review or start a worker" "! grep -q 'WOULD resume ENG-1' '$T/log/recover-approved-dry' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG'"
ok "approved review --dry leaves the claim unchanged" "cmp -s '$T/approved-before-dry' '$F'"

cp "$F" "$T/approved-before-notitle"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_TITLE="" "$SFT/bin/recover.sh" > "$T/log/recover-approved-notitle" 2>&1; rc=$?
ok "approved review with an unreadable pull request title: skips instead of continuing the merge queue with nothing readable in the subject" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the title of PR 5, not continuing the merge queue' '$T/log/recover-approved-notitle' && ! grep -q 'restarted merge for ENG-1' '$T/log/recover-approved-notitle' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG'"
ok "approved review with an unreadable pull request title: the claim is unchanged" "cmp -s '$T/approved-before-notitle' '$F'"

jq '.botSentAt="2020-01-01T00:00:00Z" | del(.botReplyAt) | .reviewApproved=true | .reviewRoute="bot" | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/approved-past-window-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-approved-stale" 2>&1; rc=$?
ok "approved review past the bot reply window: recover.sh defers to the merge queue with no bot fallback" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-approved-stale' && ! grep -q 'WOULD fall back' '$T/log/recover-approved-stale' && ! grep -q 'WOULD resume' '$T/log/recover-approved-stale'"
ok "approved review past the bot reply window: no fallback is logged and route stays bot" "! grep -q 'falling back to the worker route' '$SFT/logs/factory.jsonl' && jq -e '.reviewRoute==\"bot\" and .reviewApproved==true' '$F' >/dev/null && ! grep -q 'orca orchestration worker-start' '$STUB_LOG'"
ok "approved review past the bot reply window: the claim is unchanged" "cmp -s '$T/approved-past-window-before-dry' '$F'"

jq --arg n "$NOW_S" '.botSentAt=$n | .botReplyAt=$n | .reviewApproved=true | .reviewPostedHead="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-stale-approval" 2>&1; rc=$?
ok "stale approval plus a new head in review: recover.sh ignores the stale approval and relaunches review" "[ $rc = 0 ] && grep -q 'stale review approval ignored' '$T/log/recover-stale-approval' && grep -q 'resumed ENG-1 at review' '$T/log/recover-stale-approval'"
ok "stale approval plus a new head in review: exactly one review worker starts and no merge is rerun" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'restarted merge' '$T/log/recover-stale-approval' && ! grep -q 'rerun merge queue' '$T/log/recover-stale-approval'"
ok "stale approval plus a new head in review: the new review request clears reviewApproved" "jq -e '.stage==\"review\" and .attempts==1 and .reviewApproved==false' '$F' >/dev/null"

jq --arg n "$NOW_S" '.botSentAt=$n | .botReplyAt=$n | .reviewApproved=false | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-unapproved" 2>&1; rc=$?
ok "unapproved review at stage review still resumes" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-unapproved'"
ok "unapproved review at stage review starts exactly one worker" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"

echo "--- DEV-241: an approved review with no PR takes the reset path"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg n "$NOW_S" '.reviewRoute="bot" | .botSentAt=$n | .botReplyAt=$n | .botVerdict="APPROVED" | .reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/approved-no-pr-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_LIST_EMPTY=1 "$SFT/bin/recover.sh" --dry > "$T/log/recover-approved-no-pr-dry" 2>&1; rc=$?
ok "approved review with no PR --dry would reset the claim" "[ $rc = 0 ] && grep -q 'WOULD reset ENG-1: stage review but no PR exists' '$T/log/recover-approved-no-pr-dry'"
ok "approved review with no PR --dry does not resume review" "! grep -q 'WOULD resume ENG-1' '$T/log/recover-approved-no-pr-dry'"
ok "approved review with no PR --dry leaves the claim unchanged" "cmp -s '$T/approved-no-pr-before-dry' '$F'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_LIST_EMPTY=1 "$SFT/bin/recover.sh" > "$T/log/recover-approved-no-pr" 2>&1; rc=$?
ok "approved review with no PR resets the claim and starts no review worker" "[ $rc = 0 ] && grep -q 'reset ENG-1' '$T/log/recover-approved-no-pr' && grep -q 'reset: stage review but no pull request exists' '$SFT/logs/factory.jsonl' && ! grep -q 'resumed ENG-1' '$T/log/recover-approved-no-pr' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG'"
ok "approved review with no PR releases the claim" "jq -e '.stage==\"released\"' '$F' >/dev/null"

echo "--- DEV-241: a stale approval still respects a held PR lock"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg n "$NOW_S" '.reviewRoute="bot" | .botSentAt=$n | .botReplyAt=$n | .botVerdict="APPROVED" | .reviewApproved=true | .reviewPostedHead="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" | .prNumber=5 | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-1" 90
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-stale-held" 2>&1; rc=$?
ok "stale approval with held PR lock: recover.sh skips the claim" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation (stage review)' '$T/log/recover-stale-held'"
ok "stale approval with held PR lock: no review worker is relaunched and no merge is rerun" "! grep -q 'resumed ENG-1 at review' '$T/log/recover-stale-held' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'restarted merge' '$T/log/recover-stale-held'"
ok "stale approval with held PR lock: stage, attempts, approval and route are unchanged" "jq -e '.stage==\"review\" and .attempts==0 and .reviewApproved==true and .reviewRoute==\"bot\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
echo "--- DEV-601: a handed-back claim at the attempt limit is not released with needs-human"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskBlocker "1 unresolved review thread(s)"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskCommentPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 factoryReleaseReason "stage review made no progress"
F="$SFT/state/claims/test-app/ENG-1/state.json"
mkdir -p "$SFT/state/claims/test-app/ENG-1/pending-updates"
printf '{"attemptsDelta":1}\n' > "$SFT/state/claims/test-app/ENG-1/pending-updates/update-old.json"
rm -f "$STUB_LINEAR_LABELS_FILE"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-handback" 2>&1; rc=$?
ok "recover.sh does not release a handed-back claim at the attempt limit with needs-human" "[ $rc = 0 ] && ! grep -q 'released ENG-1 (needs-human)' '$T/log/recover-handback' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
ok "recover.sh clears the owner ask fields and resets attempts to 0" "jq -e '.attempts==0 and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"factoryReleaseReason\")|not) and .stage!=\"released\"' '$F' >/dev/null"
ok "recover.sh removes the hand-back pending-updates journal so attempts stays reset" "[ ! -d '$SFT/state/claims/test-app/ENG-1/pending-updates' ]"

echo "--- DEV-601: a claim still carrying needs-human is released at the attempt limit as today"
# Stage merging, not stage fix: a stage fix claim with a readable open PR is now handed to bin/remediate.sh
# before the attempt limit, so this keeps the owner-held release check on a merge-stage claim.
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
F="$SFT/state/claims/test-app/ENG-1/state.json"
printf '[{"name":"needs-human"}]\n' > "$STUB_LINEAR_LABELS_FILE"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-owner-held" 2>&1; rc=$?
ok "recover.sh releases a claim still carrying needs-human at the attempt limit" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-owner-held' && grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
ok "the released claim records the factory release reason" "jq -e '.stage==\"released\" and (.factoryReleaseReason // \"\") != \"\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- DEV-601: recover --dry reports a hand-back and changes nothing"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-handback-dry" 2>&1; rc=$?
ok "recover --dry prints WOULD resume for the hand-back" "[ $rc = 0 ] && grep -q 'WOULD resume ENG-1: handed back by the owner (needs-human removed)' '$T/log/recover-handback-dry' && ! grep -q 'WOULD release ENG-1' '$T/log/recover-handback-dry'"
ok "recover --dry leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"

echo "--- DEV-616: handback_check fails closed when an owner ask's ticket state is missing or null"
for shape in 1 missing; do
  shape_name=null; [ "$shape" = missing ] && shape_name=missing
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 fix
  "$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskBlocker "1 unresolved review thread(s)"
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskCommentPending false
  "$SFT/bin/claimctl.sh" set-field ENG-1 factoryReleaseReason "stage review made no progress"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  mkdir -p "$(dirname "$F")/pending-updates"
  printf '{"attemptsDelta":1,"set":{"probe":"kept"}}\n' > "$(dirname "$F")/pending-updates/update-probe.json"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  cp "$F" "$T/handback-missing-$shape.before"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_LINEAR_STATE_MISSING="$shape" "$SFT/bin/recover.sh" > "$T/log/recover-handback-missing-$shape" 2>&1; rc=$?
  ok "$shape_name state: a handed-back owner ask is skipped as unreadable, not resumed" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the Linear labels or state of ENG-1' '$T/log/recover-handback-missing-$shape'"
  ok "$shape_name state: the claim file is byte for byte unchanged" "cmp -s '$F' '$T/handback-missing-$shape.before'"
  ok "$shape_name state: pending-updates is still there" "[ -f '$(dirname "$F")/pending-updates/update-probe.json' ]"
  ok "$shape_name state: no worker, label or status change" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG'"

  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_LINEAR_STATE_MISSING="$shape" "$SFT/bin/recover.sh" --dry > "$T/log/recover-handback-missing-$shape-dry" 2>&1; rc=$?
  ok "$shape_name state --dry: the same unreadable skip" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the Linear labels or state of ENG-1' '$T/log/recover-handback-missing-$shape-dry'"
  ok "$shape_name state --dry: the claim file is byte for byte unchanged" "cmp -s '$F' '$T/handback-missing-$shape.before'"
  ok "$shape_name state --dry: pending-updates is still there" "[ -f '$(dirname "$F")/pending-updates/update-probe.json' ]"
  ok "$shape_name state --dry: no worker, label or status change" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG'"
done

rm -rf "$(dirname "$F")/pending-updates"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-handback-resolved" 2>&1; rc=$?
ok "once the ticket state is readable again the hand-back resumes" "[ $rc = 0 ] && grep -q 'resumed: handed back by the owner (needs-human removed), attempts reset to 0' '$SFT/logs/factory.jsonl'"
ok "the hand-back clears the owner ask fields and resets attempts" "jq -e '.attempts==0 and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null"

echo "--- DEV-616: recovery leaves a finished ticket alone"
for st in Done Canceled; do
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 fix
  "$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskBlocker "1 unresolved review thread(s)"
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
  "$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskCommentPending false
  "$SFT/bin/claimctl.sh" set-field ENG-1 factoryReleaseReason "stage review made no progress"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_LINEAR_STATE="$st" "$SFT/bin/recover.sh" > "$T/log/recover-finished-$st" 2>&1; rc=$?
  ok "$st handed-back owner ask at the attempt cap is skipped" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is $st, leaving the claim for cleanup/finish' '$T/log/recover-finished-$st'"
  ok "$st handed-back owner ask starts no worker, label or status change" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label add' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG'"
  ok "$st handed-back owner ask writes exactly one log line" "[ \$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ') = 1 ] && grep -q 'skip: ticket is $st, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl'"
  ok "$st handed-back owner ask keeps attempts, owner ask and stage" "jq -e '.attempts==3 and .ownerAskedAt==\"2026-01-02T03:04:05Z\" and .stage==\"fix\"' '$F' >/dev/null"
done

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/claim-finished-dev.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/recover.sh" > "$T/log/recover-finished-dev" 2>&1; rc=$?
ok "a finished ticket with no owner ask is skipped and starts no worker" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is Done, leaving the claim for cleanup/finish' '$T/log/recover-finished-dev' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "a finished ticket with no owner ask keeps its claim and makes no Linear write" "! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim-finished-dev.before'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/claim-finished-read.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_LINEAR_FAIL=1 "$SFT/bin/recover.sh" > "$T/log/recover-finished-read" 2>&1 || rc=$?
ok "a failed ticket read exits 0 and prints the state skip" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the Linear state of ENG-1' '$T/log/recover-finished-read'"
ok "a failed ticket read is logged and starts no worker or Linear write" "grep -q 'could not read the Linear state of ENG-1' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG'"
ok "a failed ticket read leaves the claim unchanged" "cmp -s '$F' '$T/claim-finished-read.before'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
rm -rf "$HOME/orca/workspaces/test-app/eng-1-recovered"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_PR_STATE=merged GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-finished-merged" 2>&1; rc=$?
ok "a merged Done ticket is not skipped as finished" "[ $rc = 0 ] && ! grep -q 'leaving the claim for cleanup/finish' '$T/log/recover-finished-merged'"
ok "a merged Done ticket is still finished by finish.sh" "grep -q 'ENG-1 done' '$T/log/recover-finished-merged' && grep -q '^orca linear status set ENG-1 --to Done' '$STUB_LOG' && jq -e '.stage==\"done\"' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/claim-finished-dry.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/recover.sh" --dry > "$T/log/recover-finished-dry" 2>&1; rc=$?
ok "recover --dry prints the finished-ticket skip and writes no log line" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is Done, leaving the claim for cleanup/finish' '$T/log/recover-finished-dry' && [ ! -s '$SFT/logs/factory.jsonl' ]"
ok "recover --dry leaves the finished ticket claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim-finished-dry.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-616: merged exception bypasses the attempt cap"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
rm -rf "$HOME/orca/workspaces/test-app/eng-1-recovered"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_PR_STATE=merged GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-merged-cap" 2>&1; rc=$?
ok "merged Done ticket at the attempt cap is still finished by finish.sh" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/log/recover-merged-cap' && grep -q '^orca linear status set ENG-1 --to Done' '$STUB_LOG'"
ok "merged Done ticket at the attempt cap adds no label, sets no Todo and posts no recovery comment" "! grep -q 'orca linear label add' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q 'Factory recovery:' '$STUB_LOG' && ! grep -q 'leaving the claim for cleanup/finish' '$T/log/recover-merged-cap'"
ok "merged Done ticket at the attempt cap ends done" "jq -e '.stage==\"done\"' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
cp "$F" "$T/merged-cap-dry.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_PR_STATE=merged "$SFT/bin/recover.sh" --dry > "$T/log/recover-merged-cap-dry" 2>&1; rc=$?
ok "merged Done ticket at the attempt cap --dry prints WOULD finish" "[ $rc = 0 ] && grep -q 'WOULD finish ENG-1: PR 5 already merged' '$T/log/recover-merged-cap-dry' && ! grep -q 'WOULD release' '$T/log/recover-merged-cap-dry' && ! grep -q 'leaving the claim for cleanup/finish' '$T/log/recover-merged-cap-dry'"
ok "merged Done ticket at the attempt cap --dry changes nothing" "cmp -s '$F' '$T/merged-cap-dry.before' && [ ! -s '$SFT/logs/factory.jsonl' ] && ! grep -q 'orca linear label add\|orca linear status set\|orca linear comment add\|^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-616: a missing or null ticket state fails closed"
for shape in 1 missing; do
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 dev
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  cp "$F" "$T/claim-finished-missing-$shape.before"
  shape_name=null; [ "$shape" = missing ] && shape_name=missing
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_LINEAR_STATE_MISSING="$shape" "$SFT/bin/recover.sh" > "$T/log/recover-finished-missing-$shape" 2>&1; rc=$?
  ok "$shape_name ticket state is skipped and logged" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the Linear state of ENG-1' '$T/log/recover-finished-missing-$shape' && [ \$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ') = 1 ] && grep -q 'could not read the Linear state of ENG-1, skipping' '$SFT/logs/factory.jsonl'"
  ok "$shape_name ticket state starts no worker and changes nothing" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim-finished-missing-$shape.before'"
done

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/claim-missing-dry.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE_MISSING=1 "$SFT/bin/recover.sh" --dry > "$T/log/recover-missing-dry" 2>&1; rc=$?
ok "recover --dry prints the unreadable state skip and writes no log line" "[ $rc = 0 ] && grep -q 'skip ENG-1: could not read the Linear state of ENG-1' '$T/log/recover-missing-dry' && [ ! -s '$SFT/logs/factory.jsonl' ]"
ok "recover --dry leaves the unreadable state claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim-missing-dry.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-616: a Canceled ticket with a merged pull request is still skipped"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Canceled STUB_PR_STATE=merged GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-canceled-merged" 2>&1; rc=$?
ok "a Canceled ticket with a merged pull request is skipped as finished" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is Canceled, leaving the claim for cleanup/finish' '$T/log/recover-canceled-merged'"
ok "a Canceled ticket with a merged pull request is not finished by finish.sh" "! grep -q 'ENG-1 done' '$T/log/recover-canceled-merged' && ! grep -q '^orca linear status set ENG-1 --to Done' '$STUB_LOG' && ! grep -q '^orca linear comment add' '$STUB_LOG' && jq -e '.stage==\"merging\"' '$F' >/dev/null"
ok "a Canceled ticket with a merged pull request logs exactly one skip line" "[ \$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ') = 1 ] && grep -q 'skip: ticket is Canceled, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl'"

echo "--- DEV-616: a finished ticket writes one log line and leaves the claim alone"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.reviewApproved=true | .reviewPostedHead="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" | .prNumber=5 | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/review-stale-finished.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/recover.sh" > "$T/log/recover-review-stale-finished" 2>&1; rc=$?
ok "a finished review with a stale approval is skipped and keeps the stale approval text" "[ $rc = 0 ] && grep -q 'stale review approval ignored' '$T/log/recover-review-stale-finished' && grep -q 'skip ENG-1: ticket is Done, leaving the claim for cleanup/finish' '$T/log/recover-review-stale-finished'"
ok "a finished review with a stale approval logs only the finished-ticket line and changes nothing" "[ \$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ') = 1 ] && grep -q 'skip: ticket is Done, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl' && ! grep -q 'stale review approval ignored' '$SFT/logs/factory.jsonl' && cmp -s '$F' '$T/review-stale-finished.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-616: a finished ticket keeps its CI wait fields"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
OLD=$(utc_ago 120 M); NOW_S=$(date -u +%FT%TZ)
jq --arg o "$OLD" --arg n "$NOW_S" '.stage="dev" | .stageStartedAt=$o | .updatedAt=$o | .startedAt=$o | .heartbeatAt=$n | .prNumber=5 | .attempts=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim-ci-finished.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$OLD" GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-ci-finished" 2>&1; rc=$?
ok "a finished ticket past the age bound is skipped as finished" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is Done, leaving the claim for cleanup/finish' '$T/log/recover-ci-finished' && [ \$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ') = 1 ]"
ok "a finished ticket keeps its CI wait fields untouched" "cmp -s '$F' '$T/claim-ci-finished.before' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-741: merge stage recovery counts a proven base clash round separately from real attempts"
# Replace merge.sh with a stub that only records its start so the increment assertions do not race the real merge.
cp "$SFT/bin/merge.sh" "$T/merge.real"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
merge_claim() { # ATTEMPTS CLASH [EXTRA_JQ]
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 merging
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq --argjson a "$1" --argjson c "$2" '.attempts=$a | .clashRounds=$c | .prNumber=5 |
    .awaitingSince="2026-01-01T00:00:00Z" | .awaitingHead="greenhead" | .checksGreenHead="greenhead" |
    .checksGreenAt="2026-01-01T00:00:00Z"'"${3:+ | }${3:-}" "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
}
RECOVER_ENV=(
  STUB_APPROVED=1 STUB_PR_HEAD=newhead STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=newhead
  'STUB_OLD_DIFF=diff --git a b' 'STUB_NEW_DIFF=diff --git a b'
  'STUB_CHECKS_JSON=[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]'
  GH_TRY_FAST=1
)
run_recover_env() {
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  env "${RECOVER_ENV[@]}" "$@" "$SFT/bin/recover.sh" > "$T/log/recover-741" 2>&1; rc=$?
}

merge_claim 3 0
run_recover_env
ok "a proven base clash at three used attempts restarts merge with no release" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'released ENG-1' '$T/log/recover-741'"
ok "the proven base clash round increments clashRounds and leaves attempts unchanged" "jq -e '.attempts==3 and .clashRounds==1 and .stage==\"merging\"' '$F' >/dev/null"
ok "a proven base clash does not add a needs-human label or recovery comment" "! grep -q 'orca linear label add' '$STUB_LOG' && ! grep -q 'orca linear comment add' '$STUB_LOG'"

merge_claim 0 0 '.checksGreenHead=null | del(.checksGreenHead)'
run_recover_env
ok "without a recorded checksGreenHead the merge rerun counts a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

merge_claim 0 0
run_recover_env 'STUB_NEW_DIFF=diff --git a c'
ok "when the pull request own change moved the merge rerun counts a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

merge_claim 0 0
run_recover_env STUB_COMPARE_FAIL=1
ok "when the base-only compare is unreadable the merge rerun counts a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

# A proven base clash still counts as real when the claim's review record holds an open blocking finding
# and its latest recorded round is not APPROVED.
set_review_rounds() { # PR FINDINGS_JSON ROUNDS_JSON
  jq --argjson pr "$1" --argjson f "$2" --argjson r "$3" \
    '.reviewRounds={pr:$pr,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
merge_claim 3 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
run_recover_env
ok "a proven base clash with an open blocking finding at three used attempts releases to the owner" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && ! grep -q 'restarted merge' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==3 and (.clashRounds // 0)==0 and ((.factoryReleaseReason // \"\") | contains(\"3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)\"))' '$F' >/dev/null"
ok "the open finding release posts one needs-human label and comment naming limits.maxRemediationAttempts" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1.*limits.maxRemediationAttempts' '$STUB_LOG'"
merge_claim 1 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
run_recover_env
ok "a proven base clash with an open blocking finding below the attempts limit increments attempts only" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
merge_claim 3 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"CHANGES_REQUESTED"},{"round":2,"verdict":"APPROVED"}]'
run_recover_env
ok "a latest APPROVED round with older open findings keeps the proven base clash clash-only" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'released ENG-1' '$T/log/recover-741' && jq -e '.attempts==3 and .clashRounds==1' '$F' >/dev/null && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG'"
merge_claim 3 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
cp "$F" "$T/open-finding-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run at three used attempts with an open blocking finding names limits.maxRemediationAttempts and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1 with needs-human: 3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && cmp -s '$T/open-finding-before-dry' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 3 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"CHANGES_REQUESTED"},{"round":2,"verdict":"APPROVED"}]'
cp "$F" "$T/approved-clash-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run with a latest APPROVED round would rerun merge as a clash round and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'WOULD release' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && cmp -s '$T/approved-clash-before-dry' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"

# A dead stage worker restart still counts an attempt, never a clash round.
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=0 | .clashRounds=0 | .awaitingHead="greenhead" | .checksGreenHead="greenhead" | .prNumber=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"
env "${RECOVER_ENV[@]}" "$SFT/bin/recover.sh" > "$T/log/recover-741-dev" 2>&1; rc=$?
ok "a dead stage worker restart still counts a real attempt and not a clash round" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-741-dev' && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

# The clash limit releases with needs-human and the reason names limits.maxClashRounds.
merge_claim 0 10
run_recover_env
ok "at the clash limit recover releases the claim with needs-human and names limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\") | contains(\"limits.maxClashRounds\"))' '$F' >/dev/null"
ok "the clash limit release posts one needs-human label and comment naming limits.maxClashRounds" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1.*limits.maxClashRounds' '$STUB_LOG'"
ok "the clash limit release starts no merge and adds no attempt" "! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==10' '$F' >/dev/null"

# F10: the real-problem limit release names the limit and the used count, also in the dry run.
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
run_recover_env
ok "at the attempts limit recover releases the claim with needs-human and names limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\") | contains(\"3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)\"))' '$F' >/dev/null"
ok "the attempts limit release comment and label name the limit and used count" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1.*3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$STUB_LOG'"
ok "the attempts limit release starts no merge" "! grep -q 'merge-stub' '$STUB_LOG'"
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
cp "$F" "$T/attempts-limit-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run at the attempts limit names limits.maxRemediationAttempts and the used count" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1 with needs-human: 3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$T/log/recover-741' && cmp -s '$T/attempts-limit-before-dry' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"

# F11: a round limit release records the same owner ask fields as ask_owner, only after the comment was posted.
merge_claim 0 10
run_recover_env
ok "the clash limit release records the owner ask fields once the comment was posted" "jq -e '.ownerAskLimitKey==\"limits.maxClashRounds\" and .ownerAskedAt != null and .ownerAskLabelPending==false and .ownerAskCommentPending==false and ((.ownerAskBlocker // \"\") | contains(\"limits.maxClashRounds\"))' '$F' >/dev/null"
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
run_recover_env
ok "the attempts limit release records the owner ask fields once the comment was posted" "jq -e '.ownerAskLimitKey==\"limits.maxRemediationAttempts\" and .ownerAskedAt != null and .ownerAskLabelPending==false and .ownerAskCommentPending==false and ((.ownerAskBlocker // \"\") | contains(\"limits.maxRemediationAttempts\"))' '$F' >/dev/null"
merge_claim 0 10
run_recover_env STUB_LINEAR_COMMENT_FAIL=1
ok "a failed needs-human comment leaves the owner ask fields unset" "[ $rc = 0 ] && jq -e '.stage==\"released\" and (.ownerAskedAt // \"\") == \"\" and (.ownerAskLimitKey // \"\") == \"\" and (.ownerAskLabelPending // null) == null and (.ownerAskCommentPending // null) == null' '$F' >/dev/null"

for lim in clash attempts; do
  lim_name=$lim
  rm -f "$STUB_LINEAR_LABELS_FILE"
  if [ "$lim" = clash ]; then
    merge_claim 0 10
  else
    merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
  fi
  run_recover_env
  echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
  STUB_PR_MERGEABLE=conflict STUB_UNRESOLVED_THREADS=0 STUB_PR_STATE=open GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/remediate-741" 2>&1; rrc=$?
  ok "after the $lim_name limit release remediate on a conflict asks the owner no second time" "[ $rrc = 0 ] && grep -q 'already with the owner' '$T/log/remediate-741' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  STUB_PR_MERGEABLE=clean STUB_UNRESOLVED_THREADS=0 STUB_PR_STATE=open GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/remediate-handback-741" 2>&1; rrc=$?
  ok "after the owner removes needs-human for the $lim_name limit the counters and ask fields clear as today" "[ $rrc = 0 ] && grep -q 'no fixable blocker' '$T/log/remediate-handback-741' && jq -e '.attempts==0 and .clashRounds==0 and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"ownerAskLimitKey\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null"
done

# F12: the forge blockers bin/remediate.sh acts on make a proven base clash round a real-problem round.
merge_claim 3 0
run_recover_env STUB_UNRESOLVED_THREADS=1
ok "a proven base clash with an unresolved review thread at three used attempts releases to the owner" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && ! grep -q 'restarted merge' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==3 and .clashRounds==0 and ((.factoryReleaseReason // \"\") | contains(\"3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)\"))' '$F' >/dev/null"
ok "the unresolved thread release posts one needs-human label and comment and starts no merge" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && ! grep -q 'merge-stub' '$STUB_LOG'"
merge_claim 1 0
run_recover_env STUB_UNRESOLVED_THREADS=1
ok "a proven base clash with an unresolved review thread below the attempts limit increments attempts only" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==2 and .clashRounds==0 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 3 0
run_recover_env STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot
ok "a proven base clash with a changes-requested review at three used attempts releases to the owner" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && ! grep -q 'restarted merge' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==3 and .clashRounds==0 and ((.factoryReleaseReason // \"\") | contains(\"limits.maxRemediationAttempts\"))' '$F' >/dev/null"
merge_claim 1 0
run_recover_env STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot
ok "a proven base clash with a changes-requested review below the attempts limit increments attempts only" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==2 and .clashRounds==0 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 0 0
cp "$F" "$T/thread-read-before"
run_recover_env STUB_THREADS_FAIL=1
ok "a failed unresolved review thread read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the unresolved review threads' '$T/log/recover-741' && grep -q 'could not read the unresolved review threads of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG' && cmp -s '$T/thread-read-before' '$F'"
merge_claim 0 0
cp "$F" "$T/reviews-read-before"
run_recover_env STUB_REVIEWS_FAIL=1
ok "a failed changes-requested review read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the changes-requested reviews' '$T/log/recover-741' && grep -q 'could not read the changes-requested reviews of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG' && cmp -s '$T/reviews-read-before' '$F'"
merge_claim 1 0
run_recover_env STUB_UNRESOLVED_THREADS=0
ok "a proven base clash with no thread and no review stays clash-only" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==1 and .clashRounds==1 and .stage==\"merging\"' '$F' >/dev/null"

merge_claim 3 0
cp "$F" "$T/thread-dry-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_UNRESOLVED_THREADS=1 "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run at three used attempts with an unresolved review thread names limits.maxRemediationAttempts and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1 with needs-human: 3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && cmp -s '$T/thread-dry-before' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 3 0
cp "$F" "$T/review-dry-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run at three used attempts with a changes-requested review names limits.maxRemediationAttempts and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1 with needs-human: 3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && cmp -s '$T/review-dry-before' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 1 0
cp "$F" "$T/thread-below-dry-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_UNRESOLVED_THREADS=1 "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run below the attempts limit with an unresolved review thread would rerun merge and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && cmp -s '$T/thread-below-dry-before' '$F' && [ ! -s '$SFT/logs/factory.jsonl' ]"

# F1: a conflicting pull request is left to remediate.sh, which applies the clash limit and asks the owner.
merge_claim 3 0
run_recover_env STUB_PR_MERGEABLE=conflict
ok "a conflicting pull request at three used attempts is left to remediate.sh with no counter change and no release" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && grep -q 'PR 5 conflicts with the base branch, remediate.sh handles the conflict' '$SFT/logs/factory.jsonl' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==0 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 0 0
run_recover_env STUB_PR_MERGEABLE=conflict
ok "a conflicting pull request below the attempt limit is left to remediate.sh with no counter change" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==0 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 0 10
run_recover_env STUB_PR_MERGEABLE=conflict
ok "a conflicting pull request at the clash limit is not released by recover" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && ! grep -q 'released' '$T/log/recover-741' && jq -e '.stage==\"merging\" and .clashRounds==10' '$F' >/dev/null"
merge_claim 3 0
cp "$F" "$T/conflict-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_PR_MERGEABLE=conflict "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "a dry run on a conflicting pull request prints the remediate skip and changes nothing" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && cmp -s '$T/conflict-before-dry' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && [ ! -s '$SFT/logs/factory.jsonl' ]"
# F1: an approved claim still at stage review with a conflicting PR is also left to remediate.sh.
review_conflict_claim() { # ATTEMPTS
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 review
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq --argjson a "$1" '.reviewApproved=true | .reviewPostedHead="newhead" | .prNumber=5 | .attempts=$a | .clashRounds=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
}
review_conflict_claim 3
run_recover_env STUB_PR_MERGEABLE=conflict
ok "a stage review approved claim with a conflict at three used attempts is left to remediate.sh with no counter change and no release" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && grep -q 'PR 5 conflicts with the base branch, remediate.sh handles the conflict' '$SFT/logs/factory.jsonl' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==0 and .stage==\"review\"' '$F' >/dev/null"
review_conflict_claim 0
run_recover_env STUB_PR_MERGEABLE=conflict
ok "a stage review approved claim with a conflict below the attempt limit is left to remediate.sh with no counter change" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==0 and .stage==\"review\"' '$F' >/dev/null"
review_conflict_claim 3
cp "$F" "$T/review-conflict-before-dry"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_PR_MERGEABLE=conflict "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "a dry run on a stage review approved conflicting claim prints the remediate skip and changes nothing" "[ $rc = 0 ] && grep -q 'remediate.sh handles the conflict' '$T/log/recover-741' && cmp -s '$T/review-conflict-before-dry' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 0 0
run_recover_env STUB_PR_MERGEABLE=unknown
ok "an unknown mergeable state keeps the proven clash path" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null"

# F3: a proven red check head counts one clash round at most once; a new head may count again.
merge_claim 0 0
run_recover_env
ok "the first proven red check sweep counts the head once and starts merge" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.clashRounds==1 and .clashCountedHead==\"newhead\"' '$F' >/dev/null"
run_recover_env
ok "a later sweep on the same still-red head does not count again or restart merge" "[ $rc = 0 ] && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.clashRounds==1 and .attempts==0' '$F' >/dev/null"
ok "the same-head sweep prints and logs that this head needs a fix round with bin/run.sh ENG-1 fix" "grep -q 'needs a fix round with bin/run.sh ENG-1 fix' '$T/log/recover-741' && grep -q 'needs a fix round with bin/run.sh ENG-1 fix' '$SFT/logs/factory.jsonl'"
run_recover_env STUB_PR_HEAD=thirdhead STUB_NEW_HEAD=thirdhead
ok "a new head may count a clash round again" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.clashRounds==2 and .clashCountedHead==\"thirdhead\"' '$F' >/dev/null"

# F4: the merge base with the base branch must differ between the green head and the current head.
merge_claim 0 0
run_recover_env STUB_GREEN_MB=mb STUB_NEW_MB=mb
ok "an unmoved base with a failed check counts as a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
merge_claim 0 0
run_recover_env STUB_NEW_MB=
ok "an empty merge base counts as a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
merge_claim 0 0
run_recover_env STUB_MERGE_BASE_FAIL=1
ok "an unreadable merge base counts as a real attempt" "[ $rc = 0 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

echo "--- DEV-757: an unknown merge state waits instead of releasing"
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
cp "$F" "$T/unknown-limit-before"
run_recover_env STUB_PR_MERGEABLE=unknown
ok "with mergeable unknown at the attempts limit recover skips without releasing, counting or starting merge" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 merge state is not known yet, not released at 3 of 3 rounds (limits.maxRemediationAttempts); retry next sweep' '$T/log/recover-741' && cmp -s '$T/unknown-limit-before' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG'"
ok "the unknown merge state skip is logged with the reason" "grep -q 'PR 5 merge state is not known yet, not released at 3 of 3 rounds (limits.maxRemediationAttempts); retry next sweep' '$SFT/logs/factory.jsonl'"
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
cp "$F" "$T/unknown-limit-dry-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_PR_MERGEABLE=unknown "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the unknown merge state dry run prints the same skip and changes nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 merge state is not known yet, not released at 3 of 3 rounds (limits.maxRemediationAttempts); retry next sweep' '$T/log/recover-741' && ! grep -q 'WOULD release' '$T/log/recover-741' && cmp -s '$T/unknown-limit-dry-before' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 3 0 '.checksGreenHead=null | del(.checksGreenHead)'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" STUB_PR_MERGEABLE=unknown "$SFT/bin/recover.sh" > "$T/log/recover-741-a" 2>&1; rca=$?
env "${RECOVER_ENV[@]}" STUB_PR_MERGEABLE=unknown "$SFT/bin/recover.sh" > "$T/log/recover-741-b" 2>&1; rcb=$?
ok "a state that stays unknown prints and logs its skip on every sweep" "[ $rca = 0 ] && [ $rcb = 0 ] && grep -q 'merge state is not known yet' '$T/log/recover-741-a' && grep -q 'merge state is not known yet' '$T/log/recover-741-b' && [ \$(grep -c 'merge state is not known yet' '$SFT/logs/factory.jsonl') = 2 ]"
merge_claim 0 10
cp "$F" "$T/unknown-clash-before"
run_recover_env STUB_PR_MERGEABLE=unknown
ok "with mergeable unknown at the clash limit recover skips and leaves clashRounds at 10" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 merge state is not known yet, not released at 10 of 10 rounds (limits.maxClashRounds); retry next sweep' '$T/log/recover-741' && ! grep -q 'released ENG-1' '$T/log/recover-741' && cmp -s '$T/unknown-clash-before' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.clashRounds==10 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 0 0
run_recover_env STUB_PR_MERGEABLE=unknown
ok "below the limit with mergeable unknown the merge rerun still happens and counts a clash round" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .clashRounds=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
run_recover_env STUB_PR_MERGEABLE=unknown
ok "a stage dev claim at the attempts limit with mergeable unknown is still released" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && jq -e '.stage==\"released\"' '$F' >/dev/null"

echo "--- DEV-757: only the rerun that continues a clash repair counts in clashRounds"
GREEN_CHECKS='STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]'
merge_claim 0 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .dispatchId="disp-clash-done" | .dispatchStage="fix"'
run_recover_env "$GREEN_CHECKS"
ok "the rerun that continues a clash repair counts one clash round and spends the fix round record" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"
run_recover_env "$GREEN_CHECKS"
ok "a later merge rerun with another cause charges attempts and keeps clashRounds at 2" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .clashRounds==2' '$F' >/dev/null"
merge_claim 0 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .dispatchId="disp-clash-done" | .dispatchStage="fix"'
run_recover_env "$GREEN_CHECKS" STUB_PR_TITLE=
ok "a sweep that skips before the rerun leaves the clash fix round record in place" "[ $rc = 0 ] && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-clash-done\"' '$F' >/dev/null"

merge_claim 0 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .clashCountedHead="newhead" | .checksGreenHead=null | del(.checksGreenHead)'
run_recover_env
ok "a real merge rerun on the recorded head spends the clash fix record and keeps clashCountedHead" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and .clashCountedHead==\"newhead\"' '$F' >/dev/null"

echo "--- DEV-757 review round 2 F2: a real merge rerun keeps clashCountedHead only on the recorded head"
merge_claim 0 0
run_recover_env
ok "F2 setup: a proven red check records the head in clashCountedHead" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && jq -e '.attempts==0 and .clashRounds==1 and .clashCountedHead==\"newhead\"' '$F' >/dev/null"
run_recover_env STUB_COMPARE_FAIL=1
ok "F2: a real merge rerun on the head recorded in clashCountedHead keeps the proof" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .clashRounds==1 and .clashCountedHead==\"newhead\"' '$F' >/dev/null"
run_recover_env STUB_COMPARE_FAIL=1 STUB_PR_HEAD=nexthead STUB_NEW_HEAD=nexthead
ok "F2: a real merge rerun on any other head removes clashCountedHead" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==2 and .clashRounds==1 and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

# F6: approval-diff.sh temporary files are removed on every recover.sh exit.
ok "no approval-diff temporary files are left in the factory tmp folder" "[ -z \"\$(find '$SFT/tmp' -maxdepth 1 \\( -name 'ghtry-*' -o -name 'cmp-*' \\) 2>/dev/null)\" ]"

cp "$T/merge.real" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"

echo "--- DEV-658: start_rc_unknown covers exit 7, signal exits 128 and above, and rejects other values"
for v in 0 1 5 7 128 143 junk; do
  rc=0
  ( cd "$SFT/bin" && bash -c ". ./lib.sh; start_rc_unknown $v" ) >/dev/null 2>&1 || rc=$?
  case "$v" in 7|128|143) exp=0;; *) exp=1;; esac
  ok "start_rc_unknown $v returns $exp" "[ \$rc = $exp ]"
done

echo "--- DEV-658: a fix claim with an open PR is handed to bin/remediate.sh"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open "$SFT/bin/recover.sh" > "$T/log/recover-fix-open" 2>&1; rc=$?
ok "fix with an open PR prints and logs the handoff to bin/remediate.sh" "[ $rc = 0 ] && grep -q 'skip ENG-1: stage fix, PR 5 is owned by bin/remediate.sh (it decides the next step' '$T/log/recover-fix-open' && grep -q 'stage fix, PR 5 handed to bin/remediate.sh (it decides the next step)' '$SFT/logs/factory.jsonl'"
ok "fix handoff starts no worker, reruns no merge and charges no attempt" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q 'merge.sh' '$STUB_LOG' && jq -e '.stage==\"fix\" and .attempts==0 and (has(\"dispatchId\")|not)' '$F' >/dev/null"
ok "fix with an open PR never reports unknown stage fix" "! grep -q 'unknown stage fix' '$T/log/recover-fix-open'"

cp "$F" "$T/fix-open.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open "$SFT/bin/recover.sh" --dry > "$T/log/recover-fix-open-dry" 2>&1; rc=$?
ok "fix --dry prints the WOULD hand line to bin/remediate.sh and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD hand ENG-1 at stage fix to bin/remediate.sh (PR 5)' '$T/log/recover-fix-open-dry' && cmp -s '$F' '$T/fix-open.before' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "fix --dry never reports unknown stage fix" "! grep -q 'unknown stage fix' '$T/log/recover-fix-open-dry'"

echo "--- DEV-658: a fix claim whose pr-5 lock is held is skipped without starting anything"
"$SFT/bin/lock.sh" acquire pr-5 "fix-ENG-1" 90
cp "$F" "$T/fix-held.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open "$SFT/bin/recover.sh" > "$T/log/recover-fix-held" 2>&1; rc=$?
"$SFT/bin/lock.sh" release pr-5
ok "held pr-5 lock skips the fix claim with the held-lock message" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation (stage fix)' '$T/log/recover-fix-held'"
ok "held pr-5 lock starts no worker and leaves the fix claim unchanged" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && cmp -s '$F' '$T/fix-held.before'"

echo "--- DEV-658: a fix claim with a merged PR is finished"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
F="$SFT/state/claims/test-app/ENG-1/state.json"
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
rm -rf "$HOME/orca/workspaces/test-app/eng-1-recovered"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_PR_STATE=merged GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-fix-merged" 2>&1; rc=$?
ok "merged fix claim reaches bin/finish.sh" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/log/recover-fix-merged' && jq -e '.stage==\"done\"' '$F' >/dev/null"

echo "--- DEV-658: a fix claim with no PR is reset"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_LIST_EMPTY=1 "$SFT/bin/recover.sh" > "$T/log/recover-fix-no-pr" 2>&1; rc=$?
ok "fix claim with no PR is reset and starts no worker" "[ $rc = 0 ] && grep -q 'reset ENG-1' '$T/log/recover-fix-no-pr' && grep -q 'reset: stage fix but no pull request exists' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

echo "--- DEV-658: a killed start with a live worker is adopted on the next sweep"
WT="$HOME/orca/workspaces/test-app/eng-1-recovered"
mkdir -p "$WT"
marker_row() { # WORKSPACE LIVENESS DISPATCH
  jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'
}
marker_list() { # ROWS_JSON [SCOPE] [NEXTCURSOR_JSON]
  jq -nc --argjson rows "$1" --arg scope "${2:-all}" --argjson next "${3:-null}" \
    '{ok:true,result:{workers:$rows,scope:{source:$scope},nextCursor:$next}}'
}
sweep1_signal() { # SIGNAL
  local sig=$1
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 dev
  mkdir -p "$WT"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  "$SFT/bin/recover.sh" > "$T/log/sweep1" 2>&1 || true
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}
for sig in TERM KILL; do
  sweep1_signal "$sig"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  ok "signal $sig sweep 1: keeps the mark and stage with one attempt and no dispatch" "jq -e '.stage==\"dev\" and .attempts==1 and .startInProgress.stage==\"dev\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live "disp-adopt-$sig")]")"
  export STUB_WORKER_LIST
  ORCA_AGENT_SESSION_ID="bound-chat" "$SFT/bin/recover.sh" > "$T/log/live-$sig" 2>&1; rc=$?
  unset STUB_WORKER_LIST
  ok "$sig live sweep 2: adopts the dispatch, clears the mark and charges no attempt" "[ $rc = 0 ] && jq -e '.stage==\"dev\" and .dispatchId==\"disp-adopt-$sig\" and .attempts==1 and (has(\"startInProgress\")|not)' '$F' >/dev/null"
  ok "$sig live sweep 2: no second worker-start and no worker_start event" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"
  ok "$sig live sweep 2: the adopt line is printed and logged once" "[ \$(grep -c '^skip ENG-1: adopted dispatch disp-adopt-$sig for stage dev start in progress; no second worker started' '$T/log/live-$sig') = 1 ] && [ \$(grep -c 'adopted dispatch disp-adopt-$sig for stage dev start in progress; no second worker started' '$SFT/logs/factory.jsonl') = 1 ]"
  ok "$sig live sweep 2: worker-list ran without ORCA_AGENT_SESSION_ID" "grep -qx 'worker-list-env unset' '$STUB_LOG' && ! grep -q 'worker-list-env bound-chat' '$STUB_LOG'"
done

echo "--- DEV-658: a killed start with no live worker relaunches exactly once"
for variant in absent exited; do
  sweep1_signal TERM
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  if [ "$variant" = absent ]; then ROWS="[]"; else ROWS="[$(marker_row "repo-id::${WT}" exited disp-old)]"; fi
  STUB_WORKER_LIST="$(marker_list "$ROWS")"
  export STUB_WORKER_LIST
  "$SFT/bin/recover.sh" > "$T/log/gone-$variant" 2>&1; rc=$?
  unset STUB_WORKER_LIST
  ok "worker gone ($variant): one relaunch, mark cleared, attempts+1, resumed ENG-1 at dev" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at dev' '$T/log/gone-$variant' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"dev\" and .attempts==2 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
done

echo "--- DEV-658: an unreadable Orca list starts nothing and keeps the mark"
for variant in nonzero empty okfalse nonjson scope nextcursor nonlive; do
  sweep1_signal TERM
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  cp "$F" "$T/unreadable-$variant.before"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  unset STUB_WORKER_LIST_FAIL STUB_WORKER_LIST_EMPTY STUB_WORKER_LIST_RAW
  case "$variant" in
    nonzero) export STUB_WORKER_LIST_FAIL=1;;
    empty) export STUB_WORKER_LIST_EMPTY=1;;
    okfalse) export STUB_WORKER_LIST_RAW='{"ok":false}';;
    nonjson) export STUB_WORKER_LIST_RAW='not json';;
    scope) STUB_WORKER_LIST_RAW="$(marker_list '[]' bound)"; export STUB_WORKER_LIST_RAW;;
    nextcursor) STUB_WORKER_LIST_RAW="$(marker_list '[]' all '"cur"')"; export STUB_WORKER_LIST_RAW;;
    nonlive) STUB_WORKER_LIST_RAW="$(marker_list "[$(marker_row "repo-id::${WT}" pending disp-pending)]")"; export STUB_WORKER_LIST_RAW;;
  esac
  "$SFT/bin/recover.sh" > "$T/log/unreadable-$variant" 2>&1; rc=$?
  unset STUB_WORKER_LIST_FAIL STUB_WORKER_LIST_EMPTY STUB_WORKER_LIST_RAW
  ok "unreadable ($variant): no worker-start, mark kept, attempts unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && cmp -s '$F' '$T/unreadable-$variant.before' && jq -e '.stage==\"dev\" and .attempts==1 and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
  ok "unreadable ($variant): one skip line printed and logged" "[ \$(grep -c '^skip ENG-1: start in progress at stage dev and Orca could not be read; starting nothing$' '$T/log/unreadable-$variant') = 1 ] && [ \$(grep -c 'start in progress at stage dev and Orca could not be read; starting nothing' '$SFT/logs/factory.jsonl') = 1 ]"
done

echo "--- DEV-658: a live row for another worktree does not block this claim"
sweep1_signal TERM
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "$HOME/orca/workspaces/test-app/other-wt" live disp-other)]")"
 export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/other-worktree" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "other worktree live row: one relaunch happens and the other dispatch is not adopted" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at dev' '$T/log/other-worktree' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.dispatchId==\"disp-1\" and .attempts==2 and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658: a claim with no mark makes no worker-list call and relaunches as today"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
mkdir -p "$WT"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export STUB_WORKER_LIST_RAW='not json'
"$SFT/bin/recover.sh" > "$T/log/no-mark" 2>&1; rc=$?
unset STUB_WORKER_LIST_RAW
ok "no mark: relaunches with one worker-start and no worker-list call" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at dev' '$T/log/no-mark' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && ! grep -q '^worker-list-env' '$STUB_LOG'"
ok "no mark: the claim ends with the dispatch and no startInProgress field" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' "$SFT/state/claims/test-app/ENG-1/state.json" >/dev/null"

echo "--- DEV-658: an ageing marked claim with an unreadable list is left to the watchdog"
sweep1_signal TERM
F="$SFT/state/claims/test-app/ENG-1/state.json"
OLDAGE=$(utc_ago 120 M)
jq --arg o "$OLDAGE" '.stageStartedAt=$o | .updatedAt=$o | .startedAt=$o | del(.heartbeatAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/aged-mark.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export STUB_WORKER_LIST_RAW='not json'
"$SFT/bin/recover.sh" > "$T/log/aged-mark" 2>&1; rc=$?
unset STUB_WORKER_LIST_RAW
ok "ageing marked claim: left to the watchdog with today's message and nothing started" "[ $rc = 0 ] && grep -q 'skip ENG-1: idle [0-9]*m, the watchdog handles it' '$T/log/aged-mark' && cmp -s '$F' '$T/aged-mark.before' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

echo "--- DEV-658: --dry prints WOULD for live, unreadable and none and writes nothing"
for outcome in live unreadable none; do
  sweep1_signal TERM
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  cp "$F" "$T/dry-$outcome.before"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  unset STUB_WORKER_LIST STUB_WORKER_LIST_RAW STUB_WORKER_LIST_FAIL
  case "$outcome" in
    live)
      STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-dry)]")"
      export STUB_WORKER_LIST
      expected='WOULD adopt ENG-1 at dev: live dispatch disp-dry found for a start in progress';;
    unreadable)
      export STUB_WORKER_LIST_RAW='not json'
      expected='WOULD keep ENG-1 at dev: start in progress and Orca could not be read';;
    none)
      STUB_WORKER_LIST="$(marker_list '[]')"
      export STUB_WORKER_LIST
      expected='WOULD resume ENG-1: relaunch stage dev with stub/a';;
  esac
  "$SFT/bin/recover.sh" --dry > "$T/log/dry-$outcome" 2>&1; rc=$?
  unset STUB_WORKER_LIST STUB_WORKER_LIST_RAW STUB_WORKER_LIST_FAIL
  ok "$outcome --dry: prints the WOULD line, leaves the claim byte-for-byte unchanged and starts nothing" "[ $rc = 0 ] && grep -qF '$expected' '$T/log/dry-$outcome' && cmp -s '$F' '$T/dry-$outcome.before' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && [ ! -s '$SFT/logs/factory.jsonl' ]"
done

echo "--- DEV-658: a mark stage that differs from the claim stage is adopted under the mark's stage"
recover_mismatch_signal() { # SIGNAL CLAIM_STAGE MARK_STAGE
  local sig=$1 cstage=$2 mstage=$3
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 "$cstage"
  mkdir -p "$WT"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "$mstage" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  "$SFT/bin/run.sh" ENG-1 "$mstage" stub/a >/dev/null 2>&1 || true
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}
recover_mismatch_signal TERM dev qa
F="$SFT/state/claims/test-app/ENG-1/state.json"
ok "mismatch setup: claim stays at dev with a qa mark and no dispatch" "jq -e '.stage==\"dev\" and .startInProgress.stage==\"qa\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-mismatch-live)]")"
export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/mismatch-live" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "mismatch live: adopts under stage qa, not dev, charges no attempt and starts nothing" "[ $rc = 0 ] && jq -e '.stage==\"qa\" and .dispatchId==\"disp-mismatch-live\" and .attempts==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "mismatch live: the adopt line names stage qa" "grep -q 'adopted dispatch disp-mismatch-live for stage qa start in progress' '$T/log/mismatch-live'"

recover_mismatch_signal TERM dev qa
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":true,"pendingStaleReviewHead":"deadbeef","pendingStaleReviewPr":"5"}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-mismatch-stale)]")"
export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/mismatch-stale-field" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "DEV-658 (review round 3): a leftover fixStartPending is dropped, not applied, when a non-fix stage is adopted" "[ $rc = 0 ] && jq -e '.stage==\"qa\" and .dispatchId==\"disp-mismatch-stale\" and .attempts==0 and (has(\"fixStartPending\")|not) and (has(\"staleReviewPending\")|not) and (has(\"pendingStaleReviewHead\")|not)' '$F' >/dev/null"

recover_mismatch_signal TERM dev qa
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list '[]')"
export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/mismatch-none" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "mismatch none: relaunches the marked stage qa, not the claim's dev, with one worker-start" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/mismatch-none' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"qa\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (F3): recover.sh probes the mark before acting on a merge stage or a closed pull request"
seed_merge_marked() { # CLAIM_STAGE MARK_STAGE
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 "$1"
  mkdir -p "$WT"
  "$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s "$2" --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
}
F="$SFT/state/claims/test-app/ENG-1/state.json"
seed_merge_marked ci-wait fix
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-merge-live)]")"
export STUB_WORKER_LIST
STUB_PR_STATE=open "$SFT/bin/recover.sh" > "$T/log/f3-merge-live" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "F3 merge stage (ci-wait) with a live mark: adopts under fix, no merge rerun" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-merge-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q 'restarted merge' '$T/log/f3-merge-live' && ! grep -q 'merge.sh' '$STUB_LOG'"

seed_merge_marked ci-wait fix
cp "$F" "$T/f3-merge-unreadable.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_RAW='not json'
export STUB_WORKER_LIST_RAW
STUB_PR_STATE=open "$SFT/bin/recover.sh" > "$T/log/f3-merge-unreadable" 2>&1; rc=$?
unset STUB_WORKER_LIST_RAW
ok "F3 merge stage (ci-wait) with an unreadable mark: no merge rerun, claim unchanged" "[ $rc = 0 ] && cmp -s '$F' '$T/f3-merge-unreadable.before' && ! grep -q 'restarted merge' '$T/log/f3-merge-unreadable' && ! grep -q 'merge.sh' '$STUB_LOG'"

seed_merge_marked fix fix
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-closed-live)]")"
export STUB_WORKER_LIST
STUB_PR_STATE=closed "$SFT/bin/recover.sh" > "$T/log/f3-closed-live" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "F3 a closed pull request with a live mark: adopts, never reset" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-closed-live\" and (has(\"startInProgress\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null && ! grep -q 'reset ENG-1' '$T/log/f3-closed-live' && ! grep -q '^orca linear status set' '$STUB_LOG'"

echo "--- DEV-658 (F6): the mark is probed once per claim before the attempt cap can release it"
MAXA=$(jq -r '.limits.maxRemediationAttempts // 3' "$SFT/intake-policy.json")
f6_prime() { # bring the claim to attempts MAXA-1, stage dev, no mark
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 dev
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq --argjson a "$((MAXA-1))" '.attempts=$a' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}
f6_kill_sweep() { # SIGNAL: a relaunch killed by signal charges one attempt (reaching the cap) and leaves a mark
  local sig=$1
  mkdir -p "$WT"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  "$SFT/bin/recover.sh" > "$T/log/f6-sweep1" 2>&1 || true
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}
for variant in live unreadable none; do
  f6_prime
  f6_kill_sweep TERM
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  ok "F6 $variant: sweep 1 at attempts $((MAXA-1)) charges one attempt and leaves a mark, reaching the cap" "jq -e --argjson a $MAXA '.stage==\"dev\" and .attempts==\$a and .startInProgress.stage==\"dev\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  unset STUB_WORKER_LIST STUB_WORKER_LIST_RAW
  case "$variant" in
    live)
      STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-f6-live)]")"
      export STUB_WORKER_LIST;;
    unreadable)
      export STUB_WORKER_LIST_RAW='not json';;
    none)
      STUB_WORKER_LIST="$(marker_list '[]')"
      export STUB_WORKER_LIST;;
  esac
  "$SFT/bin/recover.sh" > "$T/log/f6-sweep2-$variant" 2>&1; rc=$?
  unset STUB_WORKER_LIST STUB_WORKER_LIST_RAW
  case "$variant" in
    live)
      ok "F6 live: sweep 2 at the cap adopts the live worker instead of releasing the claim" "[ $rc = 0 ] && jq -e --argjson a $MAXA '.stage==\"dev\" and .dispatchId==\"disp-f6-live\" and .attempts==\$a and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^released ENG-1' '$T/log/f6-sweep2-$variant' && ! grep -q '^orca linear label add' '$STUB_LOG'";;
    unreadable)
      ok "F6 unreadable: sweep 2 at the cap keeps the claim and the mark instead of releasing it" "[ $rc = 0 ] && jq -e --argjson a $MAXA '.stage==\"dev\" and .attempts==\$a and .startInProgress.stage==\"dev\" and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! grep -q '^released ENG-1' '$T/log/f6-sweep2-$variant' && ! grep -q '^orca linear label add' '$STUB_LOG'";;
    none)
      ok "F6 none: sweep 2 at the cap releases the claim needs-human, since no worker was ever found" "[ $rc = 0 ] && grep -q '^released ENG-1 (needs-human)' '$T/log/f6-sweep2-$variant' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && grep -q '^orca linear label add ENG-1 --label needs-human' '$STUB_LOG'";;
  esac
done

echo "--- DEV-658 (F8): a mark cleared while capacity blocks the relaunch still starts the marked stage next sweep"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
mkdir -p "$WT"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s qa --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.limits.maxConcurrentImplementations=0' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list '[]')"
export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/f8-sweep1" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "F8 sweep 1: capacity full blocks the relaunch but the mark's stage qa is already persisted" "[ $rc = 0 ] && grep -q '^skip ENG-1: over global implementation cap' '$T/log/f8-sweep1' && jq -e '.stage==\"qa\" and .attempts==0 and (has(\"startInProgress\")|not) and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

jq '.limits.maxConcurrentImplementations=5' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list '[]')"
export STUB_WORKER_LIST
"$SFT/bin/recover.sh" > "$T/log/f8-sweep2" 2>&1; rc=$?
unset STUB_WORKER_LIST
ok "F8 sweep 2: capacity available starts the marked stage qa, not the claim's old stage dev" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/f8-sweep2' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"qa\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
jq '.limits.maxConcurrentImplementations=3' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-658: direct start_mark_probe verdicts"
direct_probe() {
  ( cd "$SFT/bin" && bash -c '. ./lib.sh; start_mark_probe ENG-1; printf "%s|%s" "$SF_START_PROBE" "$SF_START_PROBE_DISPATCH"' )
}
seed_marked() { # WORKTREE STAGE AT
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 "${2:-dev}"
  "$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s "${2:-dev}" --arg w "$1" --arg at "${3:-2026-12-25T17:00:00Z}" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
}
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
: > "$STUB_LOG"
out=$(direct_probe)
ok "probe no mark: none with no Orca call" "[ \"\$out\" = 'none|' ] && [ ! -s '$STUB_LOG' ]"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress '{"stage":"dev","worktree":"/tmp/wt"}'
: > "$STUB_LOG"
out=$(direct_probe)
ok "probe mark without at: none with no Orca call" "[ \"\$out\" = 'none|' ] && [ ! -s '$STUB_LOG' ]"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress '{"stage":"dev","at":"2026-12-25T17:00:00Z"}'
: > "$STUB_LOG"
out=$(direct_probe)
ok "probe mark without worktree: none with no Orca call" "[ \"\$out\" = 'none|' ] && [ ! -s '$STUB_LOG' ]"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{worktree:$w,at:$at}')"
: > "$STUB_LOG"
out=$(direct_probe)
ok "probe mark without a usable stage: unreadable with no Orca call" "[ \"\$out\" = 'unreadable|' ] && [ ! -s '$STUB_LOG' ]"

seed_marked "$WT" dev
: > "$STUB_LOG"
LIST_NEW="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-new), $(marker_row "repo-id::${WT}" live disp-old), $(marker_row "repo-id::${WT}" exited disp-gone)]")"
out=$( export ORCA_AGENT_SESSION_ID=bound-chat STUB_WORKER_LIST="$LIST_NEW"; direct_probe )
ok "probe live: newest live row in the claim worktree wins and ORCA_AGENT_SESSION_ID is unset for the call" "[ \"\$out\" = 'live|disp-new' ] && grep -qx 'worker-list-env unset' '$STUB_LOG' && ! grep -q 'bound-chat' '$STUB_LOG' && grep -q 'orca orchestration worker-list --terminal-state active --json --limit 100' '$STUB_LOG'"
: > "$STUB_LOG"
out=$( export ORCA_TERMINAL_HANDLE=term_runner FACTORY_SCRIPT_START=1 STUB_WORKER_LIST="$LIST_NEW"; direct_probe )
ok "probe live from a script start: ORCA_TERMINAL_HANDLE is unset for the worker-list call too (DEV-816)" "[ \"\$out\" = 'live|disp-new' ] && grep -qx 'worker-list-term unset' '$STUB_LOG' && ! grep -q 'term_runner' '$STUB_LOG'"
LIST_BARE="$(marker_list "[$(marker_row "$WT" live disp-bare)]")"
out=$( export STUB_WORKER_LIST="$LIST_BARE"; direct_probe )
ok "probe live: bare path workspace matches too" "[ \"\$out\" = 'live|disp-bare' ]"
LIST_OTHER="$(marker_list "[$(marker_row "$HOME/orca/workspaces/test-app/other-wt" live disp-other)]")"
out=$( export STUB_WORKER_LIST="$LIST_OTHER"; direct_probe )
ok "probe: live row for another worktree gives none" "[ \"\$out\" = 'none|' ]"
LIST_EXITED="$(marker_list "[$(marker_row "repo-id::${WT}" exited disp-gone)]")"
out=$( export STUB_WORKER_LIST="$LIST_EXITED"; direct_probe )
ok "probe: exited row for the worktree gives none" "[ \"\$out\" = 'none|' ]"
LIST_PENDING="$(marker_list "[$(marker_row "repo-id::${WT}" pending disp-p)]")"
out=$( export STUB_WORKER_LIST="$LIST_PENDING"; direct_probe )
ok "probe: unknown liveness for the worktree gives unreadable" "[ \"\$out\" = 'unreadable|' ]"

echo "--- DEV-658 PR 153: the probe excludes dispatches the claim already names, even when they read live"
seed_marked "$WT" dev
"$SFT/bin/claimctl.sh" set-field ENG-1 dispatchId disp-recorded-known
: > "$STUB_LOG"
LIST_KNOWN_EXCLUDED="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-recorded-known), $(marker_row "repo-id::${WT}" live disp-new-unknown)]")"
out=$( export STUB_WORKER_LIST="$LIST_KNOWN_EXCLUDED"; direct_probe )
ok "probe excludes the claim's own recorded dispatchId even though it reads live, finds the other live row" "[ \"\$out\" = 'live|disp-new-unknown' ]"
LIST_KNOWN_EXCLUDED_REV="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-new-unknown2), $(marker_row "repo-id::${WT}" live disp-recorded-known)]")"
out=$( export STUB_WORKER_LIST="$LIST_KNOWN_EXCLUDED_REV"; direct_probe )
ok "probe excludes the recorded dispatchId by identity, not position, in the opposite row order" "[ \"\$out\" = 'live|disp-new-unknown2' ]"
LIST_KNOWN_ONLY="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-recorded-known)]")"
out=$( export STUB_WORKER_LIST="$LIST_KNOWN_ONLY"; direct_probe )
ok "probe: the recorded dispatchId as the only live row gives none, not live" "[ \"\$out\" = 'none|' ]"

seed_marked "$WT" dev
"$SFT/bin/claimctl.sh" set-json ENG-1 staleDispatchIds '["disp-stale-known"]'
: > "$STUB_LOG"
LIST_STALE_EXCLUDED="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-stale-known), $(marker_row "repo-id::${WT}" live disp-new-over-stale)]")"
out=$( export STUB_WORKER_LIST="$LIST_STALE_EXCLUDED"; direct_probe )
ok "probe excludes a staleDispatchIds entry even though it reads live, finds the other live row" "[ \"\$out\" = 'live|disp-new-over-stale' ]"

seed_marked "$WT" dev
"$SFT/bin/claimctl.sh" set-field ENG-1 stoppedDispatchId disp-stopped-known
: > "$STUB_LOG"
LIST_STOPPED_EXCLUDED="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-stopped-known), $(marker_row "repo-id::${WT}" live disp-new-over-stopped)]")"
out=$( export STUB_WORKER_LIST="$LIST_STOPPED_EXCLUDED"; direct_probe )
ok "probe excludes a stoppedDispatchId even though it reads live, finds the other live row" "[ \"\$out\" = 'live|disp-new-over-stopped' ]"

# shellcheck disable=SC2034 # out is used inside the eval'd ok() assertions below
for variant in fail empty okfalse nonjson scope nextcursor; do
  case "$variant" in
    fail) out=$( export STUB_WORKER_LIST_FAIL=1; direct_probe );;
    empty) out=$( export STUB_WORKER_LIST_EMPTY=1; direct_probe );;
    okfalse) out=$( export STUB_WORKER_LIST_RAW='{"ok":false}'; direct_probe );;
    nonjson) out=$( export STUB_WORKER_LIST_RAW='not json'; direct_probe );;
    scope) out=$( STUB_WORKER_LIST_RAW="$(marker_list '[]' bound)"; export STUB_WORKER_LIST_RAW; direct_probe );;
    nextcursor) out=$( STUB_WORKER_LIST_RAW="$(marker_list '[]' all '"cur"')"; export STUB_WORKER_LIST_RAW; direct_probe );;
  esac
  ok "probe unreadable ($variant): gives unreadable" "[ \"\$out\" = 'unreadable|' ]"
done

echo "--- DEV-658 PR 153: the two-row gap through bin/recover.sh itself"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev disp-recovered-known
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"dev",worktree:$w,at:$at}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-recovered-known), $(marker_row "repo-id::${WT}" live disp-recovered-new)]")" \
  "$SFT/bin/recover.sh" > "$T/log/recover-two-row" 2>&1; rc=$?
ok "recover.sh: the recorded dispatchId is excluded from the mark's search even though it reads live, the other live row is adopted, no second worker started" "[ $rc = 0 ] && grep -q 'adopted dispatch disp-recovered-new for stage dev start in progress; no second worker started' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-recovered-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-741: adopted fix starts charge only their round kind, a legacy pending record counts as attempts, and a conflict never blocks a live mark"
mkdir -p "$WT"
adopt_fix_claim() { # PENDING_JSON ATTEMPTS CLASH CLAIM_STAGE
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 "$4"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq --argjson a "$2" --argjson c "$3" '.attempts=$a | .clashRounds=$c | .prNumber=5 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  "$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending "$1"
  "$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"fix",worktree:$w,at:$at}')"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
}

adopt_fix_claim '{"roundKind":"clash","attemptsDelta":1,"staleReviewPending":false}' 2 1 fix
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-adopt-clash)]")" STUB_PR_STATE=open \
  "$SFT/bin/recover.sh" > "$T/log/recover-adopt-clash" 2>&1; rc=$?
ok "a clash fix start adopted by recover.sh adopts the live worker and raises clashRounds once, leaving attempts alone" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-clash\" and .attempts==2 and .clashRounds==2 and (has(\"fixStartPending\")|not) and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open "$SFT/bin/recover.sh" > "$T/log/recover-adopt-clash-2" 2>&1; rc=$?
ok "a second sweep does not apply the clash fix start bookkeeping again" "[ $rc = 0 ] && jq -e '.attempts==2 and .clashRounds==2 and (has(\"fixStartPending\")|not)' '$F' >/dev/null"

adopt_fix_claim '{"roundKind":"real","attemptsDelta":1,"staleReviewPending":false}' 1 2 fix
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-adopt-real)]")" STUB_PR_STATE=open \
  "$SFT/bin/recover.sh" > "$T/log/recover-adopt-real" 2>&1; rc=$?
ok "a real fix start adopted by recover.sh raises attempts once, leaving clashRounds alone" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-real\" and .attempts==2 and .clashRounds==2 and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

adopt_fix_claim '{"attemptsDelta":1,"staleReviewPending":false}' 1 2 fix
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-adopt-legacy)]")" STUB_PR_STATE=open \
  "$SFT/bin/recover.sh" > "$T/log/recover-adopt-legacy" 2>&1; rc=$?
ok "a pending fix start record without a round kind counts as a real-problem attempt" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-legacy\" and .attempts==2 and .clashRounds==2 and (has(\"fixStartPending\")|not)' '$F' >/dev/null"

adopt_fix_claim '{"roundKind":"clash","attemptsDelta":1,"staleReviewPending":false}' 1 0 merging
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=conflict STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-adopt-conflict)]")" \
  "$SFT/bin/recover.sh" > "$T/log/recover-adopt-conflict" 2>&1; rc=$?
ok "a live start mark is adopted even when the open pull request conflicts with the base branch" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-conflict\" and .attempts==1 and .clashRounds==1 and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q 'remediate.sh handles the conflict' '$T/log/recover-adopt-conflict' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .clashRounds=0 | .prNumber=5 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=conflict "$SFT/bin/recover.sh" > "$T/log/recover-fix-conflict-limit" 2>&1; rc=$?
ok "a stage fix claim at the attempt limit with a conflicting pull request is handed to remediate.sh before the round limit, not released or skipped for a conflict" "[ $rc = 0 ] && grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' '$T/log/recover-fix-conflict-limit' && grep -q 'stage fix, PR 5 handed to bin/remediate.sh' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"fix\" and .attempts==3 and (has(\"releasedAt\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null && ! grep -q 'orca linear label add\|orca linear comment add\|^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q 'remediate.sh handles the conflict' '$T/log/recover-fix-conflict-limit'"

echo "--- DEV-741 F14: a stage fix claim with a finished clash round and attempts 3 is handed to remediate before any limit"
fix_finished_clash_claim() {
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 fix
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq '.attempts=3 | .clashRounds=1 | .prNumber=5 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
      .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .reviewApproved=false' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
}
for mg in clean unknown; do
  fix_finished_clash_claim
  cp "$F" "$T/fix-clash-$mg.before"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_PR_STATE=open STUB_PR_MERGEABLE="$mg" "$SFT/bin/recover.sh" > "$T/log/recover-fix-clash-$mg" 2>&1; rc=$?
  ok "stage fix finished clash, mergeable $mg: handed to remediate with nothing released, asked or changed" "[ $rc = 0 ] && grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' '$T/log/recover-fix-clash-$mg' && grep -q 'stage fix, PR 5 handed to bin/remediate.sh' '$SFT/logs/factory.jsonl' && ! grep -q 'released\|linear label add\|linear comment add\|^orca orchestration worker-start\|merge.sh' '$T/log/recover-fix-clash-$mg' '$STUB_LOG' && cmp -s '$F' '$T/fix-clash-$mg.before'"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_PR_STATE=open STUB_PR_MERGEABLE="$mg" "$SFT/bin/recover.sh" --dry > "$T/log/recover-fix-clash-$mg-dry" 2>&1; rc=$?
  ok "stage fix finished clash, mergeable $mg --dry: WOULD hand to remediate, changes nothing" "[ $rc = 0 ] && grep -q 'WOULD hand ENG-1 at stage fix to bin/remediate.sh (PR 5)' '$T/log/recover-fix-clash-$mg-dry' && ! grep -q 'WOULD release\|linear label add\|linear comment add\|^orca orchestration worker-start\|merge.sh' '$T/log/recover-fix-clash-$mg-dry' '$STUB_LOG' && cmp -s '$F' '$T/fix-clash-$mg.before' && [ ! -s '$SFT/logs/factory.jsonl' ]"
done

echo "--- DEV-741 F14: a merge continuation after a clash fix uses the clash counter at attempts 3"
cp "$SFT/bin/merge.sh" "$T/merge.real3"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .clashRounds=1 | .prNumber=5 | .reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" |
    .dispatchId="disp-review" | .dispatchStage="review" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=clean STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' "$SFT/bin/recover.sh" > "$T/log/recover-clash-review-approved" 2>&1; rc=$?
ok "review approved after a clash fix at attempts 3 restarts merge using clashRounds, not attempts" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-clash-review-approved' && ! grep -q 'released' '$T/log/recover-clash-review-approved' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2' '$F' >/dev/null && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .clashRounds=1 | .prNumber=5 | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
    .dispatchId="disp-clash-done" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=clean STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' "$SFT/bin/recover.sh" > "$T/log/recover-clash-merge-restart" 2>&1; rc=$?
ok "a merge restart after a clash fix at attempts 3 uses clashRounds and restarts merge" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-clash-merge-restart' && ! grep -q 'released' '$T/log/recover-clash-merge-restart' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .clashRounds=1 | .prNumber=5 | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
    .dispatchId="disp-clash-done" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=clean STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' "$SFT/bin/recover.sh" > "$T/log/recover-clash-red-real" 2>&1; rc=$?
ok "a red check after a clash fix that is not proven from the base update stays a real-problem round and asks the owner at attempts 3" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-clash-red-real' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==3 and .clashRounds==1 and ((.factoryReleaseReason // \"\") | contains(\"limits.maxRemediationAttempts\"))' '$F' >/dev/null"

echo "--- DEV-741: a green continuation after a clash fix is not skipped by clashCountedHead"
merge_claim 0 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .clashCountedHead="newhead"'
run_recover_env 'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]'
ok "a green continuation with the head in clashCountedHead restarts merge and counts one clash round" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'still red' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==0 and .clashRounds==2 and .stage==\"merging\"' '$F' >/dev/null"
merge_claim 3 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .clashCountedHead="newhead"'
run_recover_env 'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]'
ok "a green continuation with the head in clashCountedHead at attempts 3 restarts merge and leaves attempts unchanged" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'still red\|released' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and .stage==\"merging\"' '$F' >/dev/null && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG'"
merge_claim 3 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .clashCountedHead="newhead"'
cp "$F" "$T/clash-counted-green-dry-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env "${RECOVER_ENV[@]}" 'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]' "$SFT/bin/recover.sh" --dry > "$T/log/recover-741" 2>&1; rc=$?
ok "the dry run on a green continuation with the head in clashCountedHead would rerun merge and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'still red\|WOULD release' '$T/log/recover-741' && cmp -s '$T/clash-counted-green-dry-before' '$F' && ! grep -q 'merge-stub' '$STUB_LOG' && [ ! -s '$SFT/logs/factory.jsonl' ]"
merge_claim 0 1 '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" | .clashCountedHead="newhead"'
run_recover_env
ok "the same head with a proven red check is still skipped without a clash count" "[ $rc = 0 ] && ! grep -q 'merge-stub' '$STUB_LOG' && grep -q 'needs a fix round with bin/run.sh ENG-1 fix' '$T/log/recover-741' && grep -q 'still red after a base branch clash round' '$T/log/recover-741' && jq -e '.attempts==0 and .clashRounds==1 and .clashCountedHead==\"newhead\" and .stage==\"merging\"' '$F' >/dev/null"
echo "--- DEV-759 F3: recover continues the review or merge step of a finished extra round on the review counter"
jq '.limits.maxRemediationAttempts=3 | .limits.autoExtraReviewRounds=6' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
mkdir -p "$WT"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=3 | .extraReviewRounds=1 | .reviewApproved=false |
    .reviewRounds={pr:5,stop:false,stopReason:null,ownerQuestionAt:null,resumedAtRound:0,findings:[],rounds:[]} |
    .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" |
    .dispatchId="disp-dead-review" | .dispatchStage="review"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_STATE=open STUB_PR_MERGEABLE=clean STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' "$SFT/bin/recover.sh" > "$T/log/recover-review-round-review" 2>&1; rc=$?
ok "DEV-759 F3: a lost review worker after a finished extra round counts an extraReviewRetries retry, not a new extraReviewRounds fix round, and leaves attempts at 3" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-review-round-review' && ! grep -q 'released' '$T/log/recover-review-round-review' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and .extraReviewRounds==1 and .extraReviewRetries==1 and .stage==\"review\"' '$F' >/dev/null"
merge_claim 3 0 '.extraReviewRounds=1 | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done"'
run_recover_env 'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]'
ok "DEV-759 F3: a lost merge.sh process after a finished extra round counts an extraReviewRetries retry, not a new extraReviewRounds fix round, and leaves attempts at 3" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-741' && ! grep -q 'released' '$T/log/recover-741' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .extraReviewRounds==1 and .extraReviewRetries==1 and .stage==\"merging\"' '$F' >/dev/null && ! grep -q 'orca linear label add\|orca linear comment add' '$STUB_LOG'"
merge_claim 3 0 '.extraReviewRounds=1 | .extraReviewRetries=3 | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done"'
run_recover_env 'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]'
ok "DEV-759 F3: continuation retries at limits.maxRemediationAttempts release naming retries and that limit, not used up extra review rounds" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-741' && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==3 and ((.factoryReleaseReason // \"\") | contains(\"3 of 3 extra review round retries used\")) and ((.factoryReleaseReason // \"\") | contains(\"limits.maxRemediationAttempts\")) and ((.factoryReleaseReason // \"\") | contains(\"extra review rounds used\") | not)' '$F' >/dev/null"
cp "$T/merge.real3" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"


echo "--- DEV-756: follow handedOnTo before treating a worker as finished"
HC="$SFT/state/claims/test-app/ENG-1/state.json"
handover_claim() { # DISPATCH [AT]
  local d=$1 at=${2:-$(date -u +%FT%TZ)}
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  "$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
  "$SFT/bin/claimctl.sh" set-stage ENG-1 dev >/dev/null
  jq --arg d "$d" --arg at "$at" '
    .dispatchId=$d | .dispatchStage="dev" | .attempts=2 |
    .stageStartedAt=$at | .updatedAt=$at | .staleDispatchIds=["disp-old-stale"]' "$HC" > "$HC.tmp" && mv "$HC.tmp" "$HC"
}
claim_snapshot() { jq -c '{stage,dispatchStage,attempts,stageStartedAt,updatedAt,staleDispatchIds}' "$HC"; }

handover_claim disp-1 "2026-01-02T03:04:05Z"
claim_snapshot > "$T/ho1.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/recover-ho1" 2>&1; rc=$?
ok "handover live: exits 0, skips, starts nothing and stops nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release' '$STUB_LOG' && ! grep -q 'released ENG-1' '$T/log/recover-ho1'"
ok "handover live: the printed skip line names the latest dispatch" "grep -q 'skip ENG-1: worker disp-2 alive in stage dev (dispatch disp-1 handed on)' '$T/log/recover-ho1'"
ok "handover live: the follow is printed and logged once" "grep -q 'followed ENG-1: worker disp-1 handed on to disp-2' '$T/log/recover-ho1' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl'"
claim_snapshot > "$T/ho1.after"
ok "handover live: the claim records disp-2 and keeps stage, dispatchStage, attempts, stageStartedAt, updatedAt and staleDispatchIds" "[ \"\$(jq -r .dispatchId '$HC')\" = disp-2 ] && cmp -s '$T/ho1.before' '$T/ho1.after'"

handover_claim disp-1 "2026-01-02T03:04:05Z"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-3" STUB_HANDOVER_LIVE="disp-3" "$SFT/bin/recover.sh" > "$T/log/recover-ho2" 2>&1; rc=$?
ok "two handovers to a live worker: skips, starts nothing and records disp-3" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1: worker disp-3 alive in stage dev (dispatch disp-1 handed on)' '$T/log/recover-ho2' && grep -q 'followed handover from disp-1 to disp-3' '$SFT/logs/factory.jsonl' && [ \"\$(jq -r .dispatchId '$HC')\" = disp-3 ]"

handover_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" "$SFT/bin/recover.sh" > "$T/log/recover-ho-settled" 2>&1; rc=$?
ok "settled last worker: recover resumes the stage as today with one worker-start" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-ho-settled' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'followed handover\|handed on' '$T/log/recover-ho-settled' && ! grep -q 'followed handover' '$SFT/logs/factory.jsonl'"

echo "--- DEV-816: a script-started worker waiting for a session handoff is not relaunched or charged"
handover_claim disp-1 "2026-01-02T03:04:05Z"
jq '.leadPending="disp-1"' "$HC" > "$HC.tmp" && mv "$HC.tmp" "$HC"
cp "$HC" "$T/lead-wait.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-lead-wait" 2>&1; rc=$?
ok "handoff waiting: recover skips the settled script-started worker and starts nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1: script-started worker disp-1 is waiting for a session handoff' '$T/log/recover-lead-wait' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'resumed ENG-1' '$T/log/recover-lead-wait'"
ok "handoff waiting: no attempt is charged and the claim is byte for byte unchanged" "cmp -s '$HC' '$T/lead-wait.before' && [ \"\$(jq -r .attempts '$HC')\" = 2 ] && grep -q 'no attempt charged' '$SFT/logs/factory.jsonl'"
ok "handoff waiting: the claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-lead-wait-dry" 2>&1; rc=$?
ok "handoff waiting: a dry run prints the same skip and writes nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1: script-started worker disp-1 is waiting for a session handoff' '$T/log/recover-lead-wait-dry' && cmp -s '$HC' '$T/lead-wait.before'"
handover_claim disp-1
jq '.leadPending="disp-0"' "$HC" > "$HC.tmp" && mv "$HC.tmp" "$HC"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-lead-moved" 2>&1; rc=$?
ok "a leadPending that names an older dispatch does not hold recovery back" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at dev' '$T/log/recover-lead-moved' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"

handover_claim disp-1 "2026-01-02T03:04:05Z"
cp "$HC" "$T/ho-loop.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-1" "$SFT/bin/recover.sh" > "$T/log/recover-ho-loop" 2>&1; rc=$?
ok "handover loop: exits 0, starts nothing, releases nothing and leaves the claim byte for byte unchanged" "[ $rc = 0 ] && cmp -s '$HC' '$T/ho-loop.before' && ! grep -q '^orca orchestration worker-start\|^orca orchestration worker-stop\|^orca orchestration worker-release' '$STUB_LOG' && ! grep -q '^orca linear label\|^orca linear comment\|^orca linear status set' '$STUB_LOG'"
ok "handover loop: says the chain could not be read in one printed line and one logged line" "grep -q 'skip ENG-1: worker disp-1 chain could not be read, not released' '$T/log/recover-ho-loop' && grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

handover_claim disp-1 "2026-01-02T03:04:05Z"
cp "$HC" "$T/ho-unread.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_WORKER_SHOW_FAIL_IDS="disp-2" "$SFT/bin/recover.sh" > "$T/log/recover-ho-unread" 2>&1; rc=$?
ok "handover unreadable reply: exits 0, starts nothing, releases nothing and leaves the claim byte for byte unchanged" "[ $rc = 0 ] && cmp -s '$HC' '$T/ho-unread.before' && ! grep -q '^orca orchestration worker-start\|^orca orchestration worker-stop\|^orca orchestration worker-release' '$STUB_LOG' && ! grep -q '^orca linear label\|^orca linear comment\|^orca linear status set' '$STUB_LOG'"
ok "handover unreadable reply: says the chain could not be read in one printed line and one logged line" "grep -q 'skip ENG-1: worker disp-1 chain could not be read, not released' '$T/log/recover-ho-unread' && grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

for st in Done Canceled; do
  handover_claim disp-1 "2026-01-02T03:04:05Z"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_WORKER_SHOW_FAIL_IDS="disp-1" STUB_LINEAR_STATE="$st" "$SFT/bin/recover.sh" > "$T/log/recover-ho-finished-$st" 2>&1; rc=$?
  ok "$st ticket with an unreadable chain still reaches the ticket state rule: skip line, exit 0, no worker started or released" "[ $rc = 0 ] && grep -q 'skip ENG-1: ticket is $st, leaving the claim for cleanup/finish' '$T/log/recover-ho-finished-$st' && ! grep -q '^orca orchestration worker-start\|^orca orchestration worker-stop\|^orca orchestration worker-release' '$STUB_LOG' && ! grep -q '^orca linear label\|^orca linear comment\|^orca linear status set' '$STUB_LOG'"
done

handover_claim disp-solo "2026-01-02T03:04:05Z"
jq '.startedAt="2026-01-02T03:04:05Z"' "$HC" > "$HC.tmp" && mv "$HC.tmp" "$HC"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-ho-none" 2>&1; rc=$?
ok "no handover: recover makes exactly one worker-show call, the same as before" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-show --dispatch disp-solo ' '$STUB_LOG'"

handover_claim disp-1 "2026-01-02T03:04:05Z"
cp "$HC" "$T/ho-dry.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" --dry > "$T/log/recover-ho-dry" 2>&1; rc=$?
ok "handover live --dry prints a WOULD line and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1' '$T/log/recover-ho-dry' && cmp -s '$HC' '$T/ho-dry.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- DEV-756 F15: an unreadable chain still respects a held pr-<N> lock"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 dispatchId disp-1
F15F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
"$SFT/bin/lock.sh" acquire pr-5 "merge-ENG-1" 90
cp "$F15F" "$T/f15-lock.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_PR_STATE=merged STUB_WORKER_SHOW_FAIL_IDS="disp-1" GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f15-lock" 2>&1; rc=$?
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
ok "unreadable chain with a held PR lock: waits and prints the held-lock skip" "[ $rc = 0 ] && grep -q 'skip ENG-1: PR 5 is held by a live merge or remediation (stage merging)' '$T/log/recover-f15-lock'"
ok "unreadable chain with a held PR lock: changes nothing, starts nothing and does not finish" "cmp -s '$F15F' '$T/f15-lock.before' && ! grep -q 'ENG-1 done\|^orca orchestration worker-start\|^orca orchestration worker-stop\|^orca orchestration worker-release' '$T/log/recover-f15-lock' '$STUB_LOG' && ! grep -q '^orca linear label\|^orca linear comment\|^orca linear status set' '$STUB_LOG'"

echo "--- DEV-756: a successful hand-back at the attempt limit resumes instead of releasing"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 merging
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskBlocker "3 of 3 repair rounds for real problems used"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskCommentPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 factoryReleaseReason "stage merging made no progress"
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
HB="$SFT/state/claims/test-app/ENG-1/state.json"
printf '[]\n' > "$STUB_LINEAR_LABELS_FILE"
cp "$HB" "$T/handback-merge.before"
cp "$SFT/bin/merge.sh" "$T/merge.real-handback"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-handback-merge-dry" 2>&1; rc=$?
ok "hand-back at stage merging --dry prints only the resume line and no release line" "[ $rc = 0 ] && [ \$(wc -l < '$T/log/recover-handback-merge-dry' | tr -d ' ') = 1 ] && grep -q 'WOULD resume ENG-1: handed back by the owner (needs-human removed)' '$T/log/recover-handback-merge-dry' && ! grep -q 'WOULD release' '$T/log/recover-handback-merge-dry'"
ok "hand-back at stage merging --dry changes nothing and starts no merge" "cmp -s '$HB' '$T/handback-merge.before' && ! grep -q 'merge-stub' '$STUB_LOG'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-handback-merge" 2>&1; rc=$?
ok "hand-back at stage merging resumes the claim and does not release it" "[ $rc = 0 ] && ! grep -q 'released ENG-1 (needs-human)' '$T/log/recover-handback-merge' && grep -q 'resumed: handed back by the owner (needs-human removed), attempts reset to 0' '$SFT/logs/factory.jsonl' && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-handback-merge' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
ok "hand-back at stage merging resets attempts, clears the owner ask fields and counts the restarted merge round" "jq -e '.stage==\"merging\" and .attempts==1 and (has(\"ownerAskedAt\")|not) and (has(\"factoryReleaseReason\")|not)' '$HB' >/dev/null && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG'"
cp "$T/merge.real-handback" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- DEV-818: root-cause start marks and hand-back fields"
rm -f "$STUB_LINEAR_LABELS_FILE"
unset STUB_WORKER_LIST_RAW STUB_WORKER_LIST_FAIL STUB_WORKER_LIST_EMPTY STUB_WORKER_LIST STUB_HANDOVER_LIVE STUB_HANDOVER_MAP STUB_HANDOVER_COMPLETED STUB_WORKER_SHOW_FAIL STUB_WORKER_SHOW_FAIL_IDS
rm -rf "$SFT/state/locks/claim-test-app-ENG-1" "$SFT/state/locks/pr-test-app-5"
rm -rf "$SFT/state/claims/test-app/ENG-1"
mkdir -p "$WT"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"root-cause",worktree:$w,at:$at,by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list '[]')" "$SFT/bin/recover.sh" > "$T/log/recover-rootcause-dead" 2>&1; rc=$?
ok "a dead root-cause mark: recover exits 0" "[ $rc = 0 ]"
ok "a dead root-cause mark: is handed to bin/remediate.sh at stage fix" "grep -q 'skip ENG-1: stage root-cause start in progress found no worker; bin/remediate.sh decides the next step' '$T/log/recover-rootcause-dead' && grep -q 'stage root-cause start in progress found no worker; cleared the mark and left the claim at stage fix for bin/remediate.sh to decide the next step' '$SFT/logs/factory.jsonl'"
ok "a dead root-cause mark: starts no worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "a dead root-cause mark: leaves the claim at stage fix with the mark cleared and no rootCause" "jq -e '.stage==\"fix\" and (has(\"startInProgress\")|not) and (has(\"rootCause\")|not)' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 dev
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.attempts=1 | .clashRounds=2 | .prNumber=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"root-cause",worktree:$w,at:$at,by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-rc-adopt)]")" "$SFT/bin/recover.sh" > "$T/log/recover-rootcause-live" 2>&1; rc=$?
ok "a live root-cause mark is adopted without charging a round" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt\" and .attempts==1 and .clashRounds==2 and .rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-rc-adopt\" and (.fixRounds // [] | length)==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null && grep -q 'adopted dispatch disp-rc-adopt for stage root-cause start in progress; no second worker started' '$T/log/recover-rootcause-live'"

echo "--- DEV-818 F11: adopting a live root-cause start keeps the factory release marker"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.factoryReleaseReason="stage fix made no progress" | .prNumber=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"root-cause",worktree:$w,at:$at,by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-rc-adopt-f11)]")" "$SFT/bin/recover.sh" > "$T/log/recover-rootcause-live-f11" 2>&1; rc=$?
ok "DEV-818 F11 root-cause adoption keeps factoryReleaseReason with the adopted dispatch" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt-f11\" and .factoryReleaseReason==\"stage fix made no progress\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && grep -q 'adopted dispatch disp-rc-adopt-f11 for stage root-cause start in progress; no second worker started' '$T/log/recover-rootcause-live-f11'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 fix
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskBlocker "1 unresolved review thread(s)"
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskLabelPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 ownerAskCommentPending false
"$SFT/bin/claimctl.sh" set-field ENG-1 factoryReleaseReason "stage review made no progress"
F="$SFT/state/claims/test-app/ENG-1/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-json ENG-1 rootCause '{"pr":5,"tries":1,"dispatch":"disp-rc-1","startedAt":"2026-01-01T00:00:00Z"}'
printf '## Root cause\n\nStale.\n\n## Changed approach\n\nStale.\n' > "$SFT/state/claims/test-app/ENG-1/root-cause.md"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-handback-818" 2>&1; rc=$?
ok "an owner hand-back clears fixRounds, rootCause and the accepted note along with the owner ask fields" "[ $rc = 0 ] && jq -e '.attempts==0 and (has(\"fixRounds\")|not) and (has(\"rootCause\")|not) and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null && [ ! -e '$SFT/state/claims/test-app/ENG-1/root-cause.md' ] && grep -q 'resumed: handed back by the owner (needs-human removed), attempts reset to 0' '$SFT/logs/factory.jsonl'"

echo "--- DEV-866: recover relaunches held and discarded short review work"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
NOW_S=$(date -u +%FT%TZ)
printf 'held findings\n' > "$T/held-findings.md"
jq --arg n "$NOW_S" --arg f "$T/held-findings.md" '.reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | .shortReviewPending={head:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",shortBase:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",verdict:"APPROVED",findingsFile:$f,at:$n} | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-short-held" 2>&1; rc=$?
ok "held short review with an approval field is not treated as approved and relaunches a review" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-short-held' && [ \"\$(grep -c '^orca orchestration worker-start ' '$STUB_LOG')\" = 1 ] && ! grep -q 'restarted merge\|rerun merge queue' '$T/log/recover-short-held'"
ok "held short review relaunch clears reviewApproved on the successful start" "jq -e '.stage==\"review\" and .reviewApproved==false and .shortReviewPending.head==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg n "$NOW_S" --arg f "$T/held-findings.md" '.reviewRoute="bot" | .botSentAt=$n | .reviewApproved=false | .shortReviewPending={head:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",shortBase:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",verdict:"APPROVED",findingsFile:$f,at:$n} | .reviewMode="full" | .reviewScopeHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | .attempts=0 | del(.dispatchId, .botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-short-bot-wait" 2>&1; rc=$?
ok "held short review with a fresh bot companion request waits and starts no worker" "[ $rc = 0 ] && grep -q 'skip ENG-1: bot review running' '$T/log/recover-short-bot-wait' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.attempts==0 and .reviewRoute==\"bot\" and .shortReviewPending.head==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg f "$T/held-findings.md" '.reviewRoute="bot" | .botSentAt="2020-01-01T00:00:00Z" | .reviewApproved=false | .shortReviewPending={head:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",shortBase:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",verdict:"APPROVED",findingsFile:$f,at:"2020-01-01T00:00:00Z"} | .reviewMode="full" | .reviewScopeHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | .attempts=0 | del(.dispatchId, .botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-short-bot-timeout" 2>&1; rc=$?
ok "held short review past the bot reply window falls back to the worker route once" "[ $rc = 0 ] && grep -q 'falling back to the worker route' '$T/log/recover-short-bot-timeout' && grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.attempts==1 and .reviewRoute==\"worker-fallback\"' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg n "$NOW_S" '.reviewNeedsFullHead="cccccccccccccccccccccccccccccccccccccccc" | .reviewMode="full" | .reviewScopeHead="cccccccccccccccccccccccccccccccccccccccc" | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" > "$T/log/recover-short-discarded" 2>&1; rc=$?
ok "discarded short verdict relaunches a review and is never treated as approved" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-short-discarded' && [ \"\$(grep -c '^orca orchestration worker-start ' '$STUB_LOG')\" = 1 ] && ! grep -q 'restarted merge\|rerun merge queue' '$T/log/recover-short-discarded' && jq -e '.stage==\"review\" and (.reviewApproved // false)==false' '$F' >/dev/null"

rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 review
F="$SFT/state/claims/test-app/ENG-1/state.json"
jq --arg h "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" '.reviewApproved=true | .reviewPostedHead=$h | .reviewNeedsFullHead=$h | .reviewMode="full" | .reviewScopeHead=$h | .prNumber=5 | .attempts=0 | del(.dispatchId)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/recover.sh" --dry > "$T/log/recover-short-posted-head" 2>&1; rc=$?
ok "a needs full marker already satisfied by a posted head does not block the approved review path" "[ $rc = 0 ] && grep -q 'WOULD rerun merge queue for ENG-1 PR 5' '$T/log/recover-short-posted-head' && ! grep -q 'WOULD resume' '$T/log/recover-short-posted-head'"
echo "--- draft in QA: recover relaunches a dead QA worker without counting an attempt"
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
WT="$HOME/orca/workspaces/test-app/eng-1-recovered"; mkdir -p "$WT"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa" 2>&1 || rc=$?
ok "draft in QA: recover exits 0 and relaunches QA with one worker start" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/recover-draft-qa' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "draft in QA: attempts stays 0, draftQaRestarts is 1 and the claim stays at qa with draftOpen true" "jq -e '.stage==\"qa\" and .attempts==0 and .draftQaRestarts==1 and .draftOpen==true and .prNumber==5' '$F' >/dev/null"
ok "draft in QA: the relaunch log says no attempt was counted" "grep -q 'resuming stage qa (draft in QA, no attempt counted)' '$SFT/logs/factory.jsonl'"

echo "--- draft in QA: a dead start mark is probed and the QA worker relaunched without an attempt"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s qa --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-mark" 2>&1 || rc=$?
ok "draft in QA dead start mark: recover relaunches QA and clears the mark with no attempt" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/recover-draft-qa-mark' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"qa\" and .attempts==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- draft in QA: a live start mark is adopted with no attempt and no second worker"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s qa --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 STUB_WORKER_LIST="$(marker_list "[$(marker_row "repo-id::${WT}" live disp-draft-adopt)]")" "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-adopt" 2>&1 || rc=$?
ok "draft in QA live start mark: recover adopts the dispatch, charges no attempt and starts no worker" "[ $rc = 0 ] && jq -e '.stage==\"qa\" and .dispatchId==\"disp-draft-adopt\" and .attempts==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'adopted dispatch disp-draft-adopt for stage qa start in progress' '$T/log/recover-draft-qa-adopt'"

echo "--- draft in QA: pending checks do not exempt a stale stage from the QA relaunch"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
F="$SFT/state/claims/test-app/ENG-1/state.json"
OLD_TS=$(utc_ago 120 M); NOW_TS=$(date -u +%FT%TZ)
jq --arg o "$OLD_TS" --arg n "$NOW_TS" '.stageStartedAt=$o | .startedAt=$o | .updatedAt=$o | .heartbeatAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$NOW_TS" "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-ci" 2>&1 || rc=$?
ok "draft in QA: pending checks are not misread as merge-stage CI wait and QA is relaunched" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/recover-draft-qa-ci' && ! grep -q 'waiting on CI' '$T/log/recover-draft-qa-ci' && ! grep -q 'statusCheckRollup' '$STUB_LOG' && jq -e '.stage==\"qa\" and .attempts==0' '$F' >/dev/null"

echo "--- draft in QA: an unreadable draft status stops the sweep without touching the claim"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
F="$SFT/state/claims/test-app/ENG-1/state.json"
cp "$F" "$T/draft-fail.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_IS_DRAFT_FAIL=1 "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-fail" 2>&1 || rc=$?
ok "unreadable draft status: recover exits 2, starts no worker and leaves the claim unchanged" "[ $rc = 2 ] && grep -q 'could not read whether the pull request is a draft' '$T/log/recover-draft-qa-fail' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && cmp -s '$F' '$T/draft-fail.before'"

echo "--- draft in QA: draft QA restarts at limits.maxRemediationAttempts release and ask the owner"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
"$SFT/bin/claimctl.sh" set-field ENG-1 draftQaRestarts "$(jq -r '.limits.maxRemediationAttempts // 3' "$SFT/intake-policy.json")"
F="$SFT/state/claims/test-app/ENG-1/state.json"
LMT=$(jq -r '.limits.maxRemediationAttempts // 3' "$SFT/intake-policy.json")
cp "$F" "$T/draft-qa-limit.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 "$SFT/bin/recover.sh" --dry > "$T/log/recover-draft-qa-limit-dry" 2>&1 || rc=$?
ok "draft in QA restart limit dry run: WOULD release naming the limit and changes nothing" "[ $rc = 0 ] && grep -q \"WOULD release ENG-1 with needs-human: $LMT of $LMT draft QA restarts used (limits.maxRemediationAttempts)\" '$T/log/recover-draft-qa-limit-dry' && cmp -s '$F' '$T/draft-qa-limit.before' && [ ! -s '$SFT/logs/factory.jsonl' ]"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-limit" 2>&1 || rc=$?
ok "draft in QA restart limit: recover releases with needs-human and starts no worker" "[ $rc = 0 ] && grep -q 'released ENG-1 (needs-human)' '$T/log/recover-draft-qa-limit' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"released\" and .attempts==0 and .draftQaRestarts==$LMT and ((.factoryReleaseReason // \"\") | contains(\"$LMT of $LMT draft QA restarts used\")) and ((.factoryReleaseReason // \"\") | contains(\"limits.maxRemediationAttempts\"))' '$F' >/dev/null"
ok "draft in QA restart limit: asks the owner once naming the limit and records the ask" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1.*draft QA restarts used.*limits.maxRemediationAttempts' '$STUB_LOG' && jq -e '.ownerAskLimitKey==\"limits.maxRemediationAttempts\" and .ownerAskedAt != null and .ownerAskLabelPending==false and .ownerAskCommentPending==false' '$F' >/dev/null"

echo "--- draftDuringQa off: a dead QA worker on a draft still relaunches with an attempt as before"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -rf "$SFT/state/claims/test-app/ENG-1"
"$SFT/bin/claimctl.sh" claim ENG-1 >/dev/null || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-1 qa
"$SFT/bin/claimctl.sh" set-field ENG-1 prNumber 5
"$SFT/bin/claimctl.sh" set-field ENG-1 draftOpen true
F="$SFT/state/claims/test-app/ENG-1/state.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-draft-qa-off" 2>&1 || rc=$?
ok "draft off: recover relaunches QA and counts an attempt as before" "[ $rc = 0 ] && grep -q '^resumed ENG-1 at qa' '$T/log/recover-draft-qa-off' && jq -e '.stage==\"qa\" and .attempts==1' '$F' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
