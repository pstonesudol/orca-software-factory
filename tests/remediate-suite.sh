#!/bin/bash
# tests/remediate-suite.sh [REPO_DIR]
# Stub test for bin/remediate.sh. Fake HOME, a local bare git remote, setup/init.sh into the fake home, stub gh and
# orca that log every call, no network. Covers the acceptance cases: a released claim with one fixable blocker gets
# one fix worker; a live lock or worker blocks a second start; an exhausted claim raises one owner question and is
# never restarted; a voided approval ends with the awaiting label and no merge-approved; owner-only holds and
# pipeline-owned stages start nothing; the sweep never starts a second worker for the same pull request in one run.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-remediate-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
lbl_init() { [ -f "$STUB_LABELS_FILE" ] || : > "$STUB_LABELS_FILE"; }
case "$*" in
  "auth status") exit 0;;
  "api user "*) echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "pr list --repo "*)
    [ "${STUB_PRLIST_FAIL:-0}" = 1 ] && { echo "gh: simulated pull request list failure" >&2; exit 1; }
    cat "${STUB_PRLIST_FILE:-/dev/null}" 2>/dev/null || echo '[]'
    exit 0;;
  "api graphql"*)
    [ "${STUB_THREADS_FAIL:-0}" = 1 ] && { echo "gh: simulated graphql failure" >&2; exit 1; }
    echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api "*"/pulls/"*"/reviews "*)
    # Mirrors the real gh --jq filter: one JSON object per line per review, nothing at all when there are none.
    if [ -n "$STUB_LATEST_REVIEWS_JSON" ]; then
      printf '%s' "$STUB_LATEST_REVIEWS_JSON" | jq -c '.[] | {login, state, at: (.at // "2026-01-01T00:00:00Z")}'
    fi
    exit 0;;
  *"--json labels "*)
    [ "${STUB_PR_LABELS_FAIL:-0}" = 1 ] && exit 1
    lbl_init
    lf="$STUB_LABELS_FILE"
    case "$*" in
      "pr view 5 "*) [ -n "${STUB_PR_5_LABELS_FILE:-}" ] && lf="$STUB_PR_5_LABELS_FILE";;
      "pr view 6 "*) [ -n "${STUB_PR_6_LABELS_FILE:-}" ] && lf="$STUB_PR_6_LABELS_FILE";;
    esac
    printf '{"labels":%s}\n' "$(jq -Rn '[inputs]' < "$lf")"
    exit 0;;
  *"--json headRefOid"*) printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-def456}"; exit 0;;
  "pr diff"*) echo "${STUB_DIFF_TEXT:-diff --git a b}"; exit 0;;
  "api repos/"*"/compare/"*) exit 1;;
  "label list "*) exit 0;;
  "label create"*) exit 0;;
  "pr comment"*) exit 0;;
  "pr edit"*)
    lbl_init
    args="$*"
    has_add=0; has_remove=0
    case "$args" in *"--add-label "*) has_add=1;; esac
    case "$args" in *"--remove-label "*) has_remove=1;; esac
    [ "$has_remove" = 1 ] && [ "${STUB_PR_LABEL_REMOVE_FAIL:-0}" = 1 ] && exit 1
    if [ "$has_add" = 1 ] && [ "$has_remove" = 1 ]; then
      add_name=$(expr "$args" : '.*--add-label \([^ ]*\)')
      rm_name=$(expr "$args" : '.*--remove-label \([^ ]*\)')
      grep -vx -- "$rm_name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
      grep -qx -- "$add_name" "$STUB_LABELS_FILE" || printf '%s\n' "$add_name" >> "$STUB_LABELS_FILE"
    elif [ "$has_remove" = 1 ]; then
      name=${args##*--remove-label }
      grep -vx -- "$name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
    elif [ "$has_add" = 1 ]; then
      name=${args##*--add-label }
      grep -qx -- "$name" "$STUB_LABELS_FILE" || printf '%s\n' "$name" >> "$STUB_LABELS_FILE"
    fi
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear label")
    [ "${STUB_LINEAR_LABEL_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "linear comment")
    [ "${STUB_LINEAR_COMMENT_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "linear issue")
    [ "${STUB_LINEAR_FAIL:-0}" = 1 ] && exit 1
    echo "{\"result\":{\"issue\":{\"identifier\":\"ENG-1\",\"title\":\"Fix the thing that needs fixing\",\"description\":\"A description long enough to pass bin/stage.sh's own text length check for the fix stage spec.\",\"labels\":$(cat "${STUB_LINEAR_LABELS_FILE:-/dev/null}" 2>/dev/null || echo '[]')}}}"
    exit 0;;
  "worktree create") mkdir -p "$HOME/orca/workspaces/test-app/eng-1-work"; exit 0;;
  "orchestration worker-start")
    [ -n "$STUB_WORKER_STARTED_FILE" ] && touch "$STUB_WORKER_STARTED_FILE"
    echo '{"ok":true,"result":{"dispatchId":"disp-1"}}'; exit 0;;
  "orchestration worker-show")
    # A dispatch this run just started has not settled yet, the same as the real worker: it is still
    # running in the background, which is what stops a second pull request on the same ticket from
    # also starting a worker in the same sweep.
    [ "${STUB_WORKER_SHOW_FAIL:-0}" = 1 ] && exit 1
    if [ "${STUB_WORKER_LIVE:-0}" = 1 ] || { [ -n "$STUB_WORKER_STARTED_FILE" ] && [ -f "$STUB_WORKER_STARTED_FILE" ]; }; then
      echo '{"ok":true,"result":{"stage":"running"}}'
    else
      echo '{"ok":true,"result":{"stage":"settled"}}'
    fi
    exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls" STUB_LABELS_FILE="$T/labels" STUB_PRLIST_FILE="$T/prlist.json" STUB_LINEAR_LABELS_FILE="$T/linear-labels.json" STUB_WORKER_STARTED_FILE="$T/worker-started"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .limits.maxRemediationAttempts=2' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
F="$SFT/state/claims/test-app/ENG-1/state.json"
mkdir -p "$HOME/orca/workspaces/test-app/eng-1-work"

claim() { # STAGE [ATTEMPTS]
  mkdir -p "$(dirname "$F")"
  jq -n --arg s "$1" --arg a "${2:-0}" --arg n "2020-01-01T00:00:00Z" \
    '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:($a|tonumber),stage:$s,stageStartedAt:$n,updatedAt:$n}' > "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
  "$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
}
prlist() { # JSON (array of entries)
  printf '%s\n' "$1" > "$T/prlist.json"
}
entry() { # NUMBER BRANCH LABELS_JSON MERGEABLE
  jq -nc --argjson n "$1" --arg b "$2" --argjson l "$3" --arg m "$4" '{number:$n,headBranch:$b,labels:$l,mergeable:$m,title:"t"}'
}
reset_env() {
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  rm -f "$STUB_WORKER_STARTED_FILE"
}
run() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_dry() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" --dry > "$T/log/out" 2>&1 </dev/null; echo $?; }

echo "--- 1: a released claim whose PR has one unresolved thread gets exactly one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "starts exactly one worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the pr-5 lock is held by fix-ENG-1" "[ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-ENG-1 ]"
ok "attempts is now 1 and the stage is fix" "jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "one factory.jsonl line names the ticket, PR, blocker and round" "grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 1 of 2' '$SFT/logs/factory.jsonl'"

echo "--- 2: the same pull request with a live pr-5 lock gets no worker and no claim change"
claim released 0
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "attempts is unchanged" "jq -e '.attempts==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5

echo "--- 3: the same pull request with a live dispatch gets no worker"
jq '.stage="review" | .dispatchId="disp-live"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started while the recorded dispatch is live" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 4: an exhausted claim is not restarted and raises exactly one owner question"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "one needs-human label and one comment are posted" "[ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded" "jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "attempts is not bumped" "jq -e '.attempts==2' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a second sweep asks no second question and starts no worker" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 5: a voided approval ends with the awaiting label and no merge-approved"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
ok "exits 0" "[ $rc = 0 ]"
ok "the swap call carries both labels in one call" "grep -q -- 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG'"
ok "merge-approved is gone and awaiting-merge-approval is present" "! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "a fix worker is started for the stale-approval blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"

echo "--- 6: two open pull requests on the same branch, and a repeat visit to the same pull request, start no second worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean), $(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "exactly one worker is started across all three list entries" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 7: a conflict starts one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a fix worker starts for a conflict blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'a conflict with the base branch' '$SFT/logs/factory.jsonl'"

echo "--- 7b: a standing CHANGES_REQUESTED review from another login starts one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "a fix worker starts for a changes-requested blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'changes requested by alice' '$SFT/logs/factory.jsonl'"

echo "--- 7c: a CHANGES_REQUESTED review from the factory account itself starts none"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"factory-bot","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker starts for the factory account's own review" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 8: owner-hold cases start nothing"
claim released 0
jq '.onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "onHold true starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

claim released 0
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a needs-human Linear ticket label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a needs-human pull request label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

claim dev 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a claim in stage dev starts nothing (the normal pipeline owns it)" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

claim "done" 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a claim in stage done starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pull request with no claim directory starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 9: no fixable blocker starts nothing"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0 and reports no fixable blocker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 10: --dry starts nothing, takes no lock, writes no claim field and posts no comment"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
GH_TRY_FAST=1 STUB_UNRESOLVED_THREADS=1 "$SFT/bin/remediate.sh" --dry > "$T/log/dry-out" 2>&1 </dev/null; rc=$?
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started and no lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "no claim field is written" "jq -e '.attempts==2 and (.ownerAskedAt//null)==null' '$F' >/dev/null"
ok "no comment or label is posted" "! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
ok "WOULD ask the owner is printed" "grep -q 'WOULD ask the owner' '$T/log/dry-out'"
claim released 0
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "a fresh claim prints WOULD start" "[ $rc = 0 ] && grep -q 'WOULD start a fix worker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 11: a failed cr_unresolved_threads read and a failed pull request list skip with a logged reason, never a start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_THREADS_FAIL=1 run)
ok "a failed thread read exits 0, never a start" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the reason is logged" "grep -q 'could not read the unresolved review threads' '$SFT/logs/factory.jsonl'"
rc=$(STUB_PRLIST_FAIL=1 run)
ok "a failed pull request list exits 0, never a start" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the reason is logged" "grep -q 'could not list open pull requests' '$SFT/logs/factory.jsonl'"

echo "--- 12: bin/run.sh exit 5 (busy) burns no attempt, starts nothing, and leaves no pr-N lock"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\necho "claim busy: $1"\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "attempts is not bumped" "jq -e '.attempts==0' '$F' >/dev/null"
ok "no pr-5 lock is left behind" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "the busy skip is reported" "grep -q 'stage fix busy' '$T/log/out'"

echo "--- 13: forge_gitlab_label_swap sends one PUT carrying both add_labels and remove_labels"
mkdir -p "$T/glabstub"
cat > "$T/glabstub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_GLAB_LOG"
prevarg=""; METHOD=""; INPUTFILE=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ]; then cat "$INPUTFILE" >> "$STUB_GLAB_LOG.body"; echo >> "$STUB_GLAB_LOG.body"; fi
case "$2 $METHOD" in
  "projects/acme%2Fstorefront/merge_requests/5 PUT") echo '{"iid":5}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/glabstub/glab"
STUB_GLAB_LOG="$T/log/glab-calls"; export STUB_GLAB_LOG
: > "$STUB_GLAB_LOG"; rm -f "$STUB_GLAB_LOG.body"
PATH="$T/glabstub:$PATH" bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_swap https://gitlab.example.com/acme/storefront 5 awaiting approved" >/dev/null 2>&1
ok "exactly one glab call was made" "[ \$(wc -l < '$STUB_GLAB_LOG' | tr -d ' ') = 1 ]"
ok "it was a single PUT carrying both add_labels and remove_labels" "[ \"\$(sed -n 1p "$STUB_GLAB_LOG.body" | jq -r .add_labels)\" = awaiting ] && [ \"\$(sed -n 1p "$STUB_GLAB_LOG.body" | jq -r .remove_labels)\" = approved ]"

echo "--- 14: a stale approval already cleared by approvals.sh earlier in the sweep is still remediated"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
GH_TRY_FAST=1 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/clear-approval.sh" ENG-1 5 >/dev/null 2>&1
ok "the approval is already cleared before remediate.sh runs" "! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "staleReviewPending is persisted on the claim" "jq -e '.staleReviewPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
ok "exits 0" "[ $rc = 0 ]"
ok "remediate.sh still starts a fix worker for the already-cleared stale approval" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "staleReviewPending is cleared once the fix worker has started" "jq -e '.staleReviewPending==false' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 15: ownerAskedAt is recorded only after both Linear notifications succeed"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 STUB_LINEAR_COMMENT_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "ownerAskedAt is not recorded when both notifications fail" "jq -e '(.ownerAskedAt//null)==null' '$F' >/dev/null"
ok "both pending flags stay true" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the label delivery still fails while the comment now succeeds" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==false' '$F' >/dev/null"
ok "ownerAskedAt is still not recorded while the label delivery is outstanding" "jq -e '(.ownerAskedAt//null)==null' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "once both notifications succeed ownerAskedAt is recorded" "jq -e '(.ownerAskedAt//null)!=null' '$F' >/dev/null"
ok "no worker is ever started for the exhausted claim" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep does not notify the owner again" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1' '$STUB_LOG'"

echo "--- 16: blocker detection never voids the approval when the pr-N lock cannot be acquired"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:2,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
# lock.sh show pr-5 reports free (no directory for pr-5), but lock.sh acquire pr-5 fails because acquiring any
# pr-<N> lock yields to a live install lock: this is the race the finding warns about, not a lock already shown held.
"$SFT/bin/lock.sh" acquire install suite-owner 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
"$SFT/bin/lock.sh" release install suite-owner
ok "exits 0" "[ $rc = 0 ]"
ok "the owner is still asked" "grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "the approval is never cleared when the pr-5 lock cannot be acquired" "grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"

echo "--- 17: a changes-requested review is marked handled only once the PR head moves past the head seen at worker start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep starts exactly one fix worker for the changes-requested blocker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "handledChangesRequested is not written before the head moves" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
ok "the pending review and the head seen at start are recorded" "jq -e '(.pendingChangesRequested // \"\") != \"\" and .pendingChangesRequestedHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "after the head moved the standing review is marked handled" "jq -e '(.handledChangesRequested // \"\") != \"\" and (.pendingChangesRequested // null)==null and (.pendingChangesRequestedHead // null)==null' '$F' >/dev/null"
ok "a second sweep for the same standing review after the head moved starts no second worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "attempts is not bumped again" "jq -e '.attempts==1' '$F' >/dev/null"

echo "--- 18: the attempts write after a successful start is made under the per-ticket claim lock; a busy claim lock journals the attempt for reconciliation"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the claim state is not rewritten while the claim lock is held" "jq -e '.attempts==0 and .stage==\"released\"' '$F' >/dev/null"
ok "the attempt is journaled outside state.json" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the counted attempt is not reported as a failed write" "! grep -q 'failed to record the fix attempt' '$T/log/out'"
# The pr-5 lock is still held from the first run, so this sweep only reconciles the pending update under the claim lock.
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the next sweep reconciles the pending attempt under the claim lock" "[ $rc = 0 ] && jq -e '.attempts==1' '$F' >/dev/null"
ok "the reconciled journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the reconciliation sweep starts no second worker while the pr-5 lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 19: a pending owner comment left over after the needs-human label already succeeded is retried before the Linear label read, and starts no worker"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the pending comment is retried instead of being blocked by the needs-human label" "grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "no second label add is attempted since the label already succeeded" "! grep -q 'linear label add ENG-1' '$STUB_LOG'"
ok "ownerAskedAt is recorded once the retried comment succeeds" "jq -e '(.ownerAskedAt//null)!=null' '$F' >/dev/null"
ok "no worker is started for a held ticket even though the notification retry just ran" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 20: a recorded dispatch whose live status cannot be confirmed is treated like a live worker, not like a settled one"
claim released 0
jq '.stage="review" | .dispatchId="disp-unknown"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_FAIL=1 STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker starts while the recorded dispatch's status is unconfirmed" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 21: a stale-review blocker cleared while the claim is already in stage fix keeps staleReviewPending true when the worker then fails to start"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"fix",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "the approval is cleared on the forge even though the worker failed to start" "! grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "staleReviewPending stays true so a later sweep still sees the stale blocker" "jq -e '.staleReviewPending==true' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 22: a changes-requested fix worker that finishes without moving the PR head is retried, then the owner is asked"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep starts one fix worker for the changes-requested blocker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "handledChangesRequested is not written before the head moves" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
# The worker dies or finishes without pushing: release the PR lock and settle its dispatch.
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "an unchanged head retries the review with a second fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2' '$F' >/dev/null"
ok "the review is still not marked handled" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the exhausted claim raises one owner question and starts no worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded and attempts stay at 2" "jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 23: reviving a released claim waits for a free global implementation slot"
claim released 0
mkdir -p "$SFT/state/claims/test-app/ENG-2"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-2",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n}' > "$SFT/state/claims/test-app/ENG-2/state.json"
cp "$SFT/intake-policy.json" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker starts while a released claim would exceed the global implementation cap" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"released\"' '$F' >/dev/null"
ok "the sweep reports waiting for a free implementation slot" "grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/log/out'"
ok "no pr-5 lock is left behind" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rm -rf "$SFT/state/claims/test-app/ENG-2"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a free slot revives the claim and starts one fix worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
mv "$T/pol.bak" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 24: a busy claim lock after run.sh never overwrites another writer's stage and dispatch, and the pending attempt reconciles before the next start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
F2="$(claim_dir "$1")/state.json"
jq '.stage="review" | .dispatchId="disp-other"' "$F2" > "$F2.tmp.$$" && mv "$F2.tmp.$$" "$F2"
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the concurrent writer's stage and dispatch are preserved" "jq -e '.stage==\"review\" and .dispatchId==\"disp-other\" and .attempts==0' '$F' >/dev/null"
ok "the attempt is journaled in a separate place" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the counted attempt is not reported as a failed write" "! grep -q 'failed to record the fix attempt' '$T/log/out'"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the pending attempt is reconciled under the claim lock without losing stage or dispatch" "jq -e '.attempts==1 and .stage==\"review\" and .dispatchId==\"disp-other\"' '$F' >/dev/null"
ok "the journal is cleared after reconciliation" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "no second worker starts during reconciliation while the pr-5 lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 25: --dry reconciles a pending changes-requested review locally and writes nothing to the claim"
TOKEN_DRY=$(jq -cn '{login:"alice",state:"CHANGES_REQUESTED",at:"2026-01-01T00:00:00Z",id:""}' | shasum -a 256 | cut -c1-16)
claim released 0
jq --arg t "$TOKEN_DRY" '.pendingChangesRequested=$t | .pendingChangesRequestedHead="aaa111" | .pendingChangesRequestedPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run uses the locally reconciled handled set and reports no fixable blocker" "grep -q 'no fixable blocker' '$T/log/out' && ! grep -q 'WOULD start a fix worker' '$T/log/out'"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run still reports the other blocker without the reconciled review" "grep -q 'WOULD start a fix worker for ENG-1: PR 5 blocked by 1 unresolved review thread(s)' '$T/log/out' && ! grep -q 'changes requested by alice' '$T/log/out'"
ok "the dry run leaves the claim unchanged even when a fix worker would start" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a real sweep persists the reconciliation" "[ $rc = 0 ] && jq -e '(.handledChangesRequested // \"\") != \"\" and (.pendingChangesRequested // null)==null and (.pendingChangesRequestedHead // null)==null and (.pendingChangesRequestedPr // null)==null' '$F' >/dev/null"
ok "the reconciled standing review starts no fix worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 26: a fix worker is skipped while a bot code review is still inside its reply window"
claim review 0
BOT_NOW=$(date -u +%FT%TZ)
jq --arg n "$BOT_NOW" '.reviewRoute="bot" | .botSentAt=$n | del(.botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker starts while the bot review is in flight" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the bot review running skip is reported" "grep -q 'bot review running' '$T/log/out'"
ok "the claim is unchanged while the bot review is in flight" "jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
jq '.botSentAt="2020-01-01T00:00:00Z"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "past the reply timeout the fix worker starts" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27: a watchdog release then remediate restarts the factory-parked claim and removes the factory-added needs-human label"
claim review 0
prlist "[]"
reset_env
rm -f "$STUB_LINEAR_LABELS_FILE"
GH_TRY_FAST=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog" 2>&1; wdrc=$?
ok "watchdog releases the stalled claim and records the factory release reason" "[ $wdrc = 0 ] && jq -e '.stage==\"released\" and (.factoryReleaseReason // \"\") != \"\"' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the factory-parked claim restarts with one fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the factory-added needs-human Linear label is removed" "grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG'"
ok "the factory release marker is cleared after the restart" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27b: a factory marker lets a needs-human pull request label restart and removes that label"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0 and starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the factory-added needs-human pull request label is removed" "grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27c: a failed factory Linear label removal is recorded and retried on later sweeps"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0 and starts one fix worker despite the failed label removal" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the failed Linear label removal is warned about" "grep -q 'warning: failed to remove factory-added needs-human label from ENG-1' '$T/log/out'"
ok "the pending Linear label removal is recorded on the claim" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "the factory release marker is still cleared" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
# The pr-5 lock is held from the start above, so the later sweeps only exercise the early retry.
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "a later sweep retries a still failing Linear label removal and keeps the record" "[ $rc = 0 ] && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries and clears the pending Linear label removal on success" "[ $rc = 0 ] && [ \$(grep -c '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "once the pending record is cleared no further Linear label removal is attempted" "[ $rc = 0 ] && ! grep -q 'linear label remove' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27d: a pending factory label removal is never read as an owner hold"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "a needs-human ticket label with a pending record still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the ticket label is not reported as an owner-only hold" "! grep -q 'owner-only hold' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a successful retry clears the pending record and still restarts despite the stale label read" "[ $rc = 0 ] && [ \$(grep -c '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "a needs-human pull request label with a pending record still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the pull request label is not reported as an owner hold" "! grep -q 'no factory release marker' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27e: a failed factory pull request label removal is recorded and retried on a later sweep"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0 and starts one fix worker despite the failed pull request label removal" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the failed pull request label removal is warned about" "grep -q 'warning: failed to remove factory-added needs-human label from PR 5' '$T/log/out'"
ok "the pending pull request label removal and its pull request are recorded" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries the pull request label removal and clears the record on success" "[ $rc = 0 ] && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27f: --dry with a pending label removal writes nothing, retries nothing and removes no label"
claim released 0
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run calls no Linear or pull request label removal" "! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "the dry run reports the pending retry and a fix worker would start" "grep -q 'WOULD retry the factory-added needs-human label removal' '$T/log/out' && grep -q 'WOULD start a fix worker' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27g: a ticket pending label removal does not vouch for an owner-added pull request needs-human label"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker is started for the owner pull request label" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner pull request label is not removed" "! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "the pull request label is reported as an owner hold" "grep -q 'labeled needs-human (no factory release marker)' '$T/log/out'"
ok "the pending ticket record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"

echo "--- 27h: a pull request pending label removal does not vouch for an owner-added ticket needs-human label"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker is started for the owner ticket label" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner ticket label is reported as an owner-only hold" "grep -q 'owner-only hold (Linear ticket label)' '$T/log/out'"
ok "the owner ticket label is not removed" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the pending pull request record is kept" "jq -e '.factoryLabelRemovalPrPending==true' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27i: a pending label removal is not retried once an owner ask has started, and the record is cleared"
claim released 2
jq '.factoryLabelRemovalTicketPending=true | .ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the escalation needs-human label is not removed" "! grep -q 'linear label remove' '$STUB_LOG'"
ok "the pending label removal record is cleared once the owner ask starts" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
ok "the pending owner comment is retried and ownerAskedAt is recorded" "grep -q 'linear comment add ENG-1' '$STUB_LOG' && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27m: an owner ask clears only the ticket pending label removal and keeps retrying the pull request label"
claim released 2
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the failed pull request label removal keeps its pending record" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
ok "the owner ask clears only the ticket pending label removal" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
ok "the owner is asked once and no worker starts" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries and removes the pull request label despite the owner ask" "[ $rc = 0 ] && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"
ok "the retry does not ask the owner again or start a worker" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 27j: the security ticket label keeps precedence over a pending factory label removal retry"
claim released 0
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"security"},{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no factory label removal is attempted on a security ticket" "! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no fix worker is started for a security ticket" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the security hold is reported" "grep -q 'owner-only hold (Linear ticket label security)' '$T/log/out'"
ok "the pending label removal records are kept" "jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27l: a pull request pending label removal applies only to the pull request it names"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a pending removal for another pull request does not start a worker for owner-labelled PR 6" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "PR 6 keeps its owner needs-human label" "! grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "PR 6 is reported as an owner hold" "grep -q 'report ENG-1 PR 6: labeled needs-human (no factory release marker)' '$T/log/out'"
ok "the pending removal still retries for PR 5 and clears its record" "grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "a failing pending removal for PR 5 still does not vouch for owner-labelled PR 6" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 6: labeled needs-human (no factory release marker)' '$T/log/out' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "only the matching PR 5 restarts after its label removal succeeds, never owner-labelled PR 6" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'fix worker started for PR 5:' '$SFT/logs/factory.jsonl' && ! grep -q 'fix worker started for PR 6:' '$SFT/logs/factory.jsonl' && ! grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 27n: a pull request pending label removal checks the target pull request's own labels"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
printf 'security\nneeds-human\n' > "$T/target-5-labels.json"
: > "$T/target-6-labels.json"
prlist "[$(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '["security","needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_5_LABELS_FILE="$T/target-5-labels.json" STUB_PR_6_LABELS_FILE="$T/target-6-labels.json" run)
ok "exits 0" "[ $rc = 0 ]"
ok "the target pull request's security hold is reported while another pull request on the branch is processed" "grep -q 'report ENG-1 PR 6: owner-only hold (PR 5 label security)' '$T/log/out'"
ok "no label is removed from the security-held target pull request" "! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no worker is started for the security-held target pull request" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the pending pull request label removal record is kept" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABELS_FAIL=1 run)
ok "exits 0 when the target pull request's labels cannot be read" "[ $rc = 0 ]"
ok "an unreadable target pull request is skipped without removing its label" "grep -q 'skip ENG-1 PR 6: could not read the labels of PR 5' '$T/log/out' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no worker is started and the pending record is kept when the target labels cannot be read" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 27k: a pending label removal is journaled when the claim lock is busy and reconciles on a later sweep"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the pending Linear label removal is journaled while the claim lock is held" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' -exec grep -l 'factoryLabelRemovalTicketPending' {} + 2>/dev/null | grep -q ."
ok "the pending record is only journaled and not written to state.json" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the next sweep reconciles the journaled pending record and retries the removal" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 28: owner holds are not restarted, even with a factory release marker"
claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker followed by an owner hold starts nothing and removes no label" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .ownerAskedAt="2020-01-01T00:00:00Z"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker followed by an owner question already asked starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .heldQuestions=["Which billing plan should apply?"]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker with an unanswered owner question starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"security"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker with a security label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "needs-human without a marker still starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
jq '.onHold=true | .factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pending record with an owner hold starts nothing, removes no label and keeps the records" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
jq '.heldQuestions=["Which billing plan should apply?"] | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pending pull request label removal with an unanswered owner question starts nothing, removes no label and keeps the record" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"

echo "--- 29: a factory-parked claim whose attempts are used up asks the owner and starts no worker"
claim released 2
jq '.factoryReleaseReason="no live worker after 2 recovery attempts"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is asked with one comment and ownerAskedAt" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
ok "no factory label removal is attempted" "! grep -q 'linear label remove' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
