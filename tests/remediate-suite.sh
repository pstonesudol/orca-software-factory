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
    [ "${STUB_PRLIST_NOISE:-0}" = 1 ] && echo "hint: gh detected an AI agent" >&2
    [ "${STUB_PRLIST_FAIL:-0}" = 1 ] && { echo "gh: simulated pull request list failure" >&2; exit 1; }
    cat "${STUB_PRLIST_FILE:-/dev/null}" 2>/dev/null || echo '[]'
    exit 0;;
  "api graphql"*)
    [ "${STUB_THREADS_FAIL:-0}" = 1 ] && { echo "gh: simulated graphql failure" >&2; exit 1; }
    echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api "*"/pulls/"*"/reviews "*)
    [ "${STUB_REVIEWS_FAIL:-0}" = 1 ] && { echo "gh: simulated reviews failure" >&2; exit 1; }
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
  *"--json statusCheckRollup"*)
    [ "${STUB_CHECKS_FAIL:-0}" = 1 ] && { echo "gh: simulated checks read failure" >&2; exit 1; }
    if [ -n "${STUB_CHECKS_JSON:-}" ]; then printf '%s\n' "$STUB_CHECKS_JSON"
    else printf '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]\n'; fi
    exit 0;;
  "pr diff"*) echo "${STUB_DIFF_TEXT:-diff --git a b}"; exit 0;;
  "api repos/"*"/compare/"*) exit 1;;
  "api repos/"*"/issues/"*"/comments"*)
    [ -n "${STUB_COMMENTS_FILE:-}" ] && [ -f "$STUB_COMMENTS_FILE" ] && cat "$STUB_COMMENTS_FILE"
    exit 0;;
  "label list "*) exit 0;;
  "label create"*) exit 0;;
  "pr comment"*)
    prev=""; mode=""; body=""
    for a in "$@"; do
      case "$prev" in
        --body-file) mode=file; body=$a;;
        --body) mode=text; body=$a;;
      esac
      prev=$a
    done
    if [ -n "$body" ] && [ -n "${STUB_COMMENTS_FILE:-}" ]; then
      if [ "$mode" = file ]; then txt=$(cat "$body" 2>/dev/null); else txt=$body; fi
      jq -cn --arg b "$txt" '{id:1, author:"factory-bot", authorIsBot:true, body:$b, createdAt:"2026-01-01T00:00:00Z"}' >> "$STUB_COMMENTS_FILE"
    fi
    exit 0;;
  "pr edit"*)
    lbl_init
    args="$*"
    has_add=0; has_remove=0
    case "$args" in *"--add-label "*) has_add=1;; esac
    case "$args" in *"--remove-label "*) has_remove=1;; esac
    [ "$has_remove" = 1 ] && [ "${STUB_PR_LABEL_REMOVE_FAIL:-0}" = 1 ] && exit 1
    if [ "$has_remove" = 1 ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_PR:-}" ]; then
      case "$args" in *"pr edit ${STUB_PR_LABEL_REMOVE_FAIL_PR} "*) exit 1;; esac
    fi
    if [ "$has_remove" = 1 ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR:-}" ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_COUNT:-}" ]; then
      case "$args" in
        *"pr edit ${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR} "*)
          count_file="$STUB_FAIL_ONCE_DIR/count-${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR}"
          count_now=$(cat "$count_file" 2>/dev/null || echo 0)
          if [ "$count_now" -lt "$STUB_PR_LABEL_REMOVE_FAIL_COUNT" ]; then
            echo $((count_now + 1)) > "$count_file"
            exit 1
          fi;;
      esac
    fi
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
    if [ -n "${STUB_LINEAR_RAW:-}" ]; then printf '%s\n' "$STUB_LINEAR_RAW"; exit 0; fi
    ST="${STUB_LINEAR_STATE-In Progress}"
    STATE_JSON="\"state\":{\"name\":\"$ST\"}"
    [ "${STUB_LINEAR_STATE_MISSING:-0}" = 1 ] && STATE_JSON='"state":null'
    echo "{\"result\":{\"issue\":{\"identifier\":\"ENG-1\",\"title\":\"Fix the thing that needs fixing\",\"description\":\"A description long enough to pass bin/stage.sh's own text length check for the fix stage spec.\",\"labels\":$(cat "${STUB_LINEAR_LABELS_FILE:-/dev/null}" 2>/dev/null || echo '[]'),$STATE_JSON}}}"
    exit 0;;
  "worktree create") mkdir -p "$HOME/orca/workspaces/test-app/eng-1-work"; exit 0;;
  "orchestration worker-start")
    if [ -n "${STUB_WORKER_START_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_START_RAW"; exit "${STUB_WORKER_START_RC:-1}"; fi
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
export STUB_LOG="$T/log/calls" STUB_LABELS_FILE="$T/labels" STUB_PRLIST_FILE="$T/prlist.json" STUB_LINEAR_LABELS_FILE="$T/linear-labels.json" STUB_WORKER_STARTED_FILE="$T/worker-started" STUB_COMMENTS_FILE="$T/comments" STUB_FAIL_ONCE_DIR="$T/once"
mkdir -p "$STUB_FAIL_ONCE_DIR"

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
entry() { # NUMBER BRANCH LABELS_JSON MERGEABLE [HEAD]
  jq -nc --argjson n "$1" --arg b "$2" --argjson l "$3" --arg m "$4" --arg h "${5:-}" '{number:$n,headBranch:$b,labels:$l,mergeable:$m,title:"t"} + (if $h != "" then {headSha:$h} else {} end)'
}
reset_env() {
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; : > "$STUB_COMMENTS_FILE"
  rm -f "$STUB_WORKER_STARTED_FILE"
  rm -rf "$STUB_FAIL_ONCE_DIR"; mkdir -p "$STUB_FAIL_ONCE_DIR"
}
run() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_dry() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" --dry > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_keep_comments() { : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$STUB_WORKER_STARTED_FILE"; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }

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
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a second sweep asks no second question and starts no worker" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 5: a voided approval ends with the awaiting label and no merge-approved"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
ok "exits 0" "[ $rc = 0 ]"
ok "the swap call carries both labels in one call" "grep -q -- 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG'"
ok "merge-approved is gone and awaiting-merge-approval is present" "! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "a fix worker is started for the stale-approval blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "the voided approval round counts as a real-problem attempt and leaves clashRounds at 0" "jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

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

echo "--- 8b: a recorded wait is named in the sweep output, not called an owner decision"
claim released 0
jq '.onHold=true | .waitingForPr=144' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "recorded wait sweep exits 0 and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "recorded wait sweep names PR 144 and is not called an owner decision" "grep -q 'report ENG-1 PR 5: parked waiting for PR 144 (no automatic release)' '$T/log/out' && ! grep -q 'parked on an owner decision' '$T/log/out'"

claim released 0
jq '.onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "bare owner hold is still reported as parked on an owner decision" "[ $rc = 0 ] && grep -q 'report ENG-1 PR 5: parked on an owner decision' '$T/log/out'"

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
ok "the failed list reason names the stderr error text" "grep -q 'could not list open pull requests.*simulated pull request list failure' '$SFT/logs/factory.jsonl'"
claim released 0
rc=$(STUB_PRLIST_NOISE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "stderr noise with a valid list still processes the pull request" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'could not list open pull requests' '$SFT/logs/factory.jsonl'"
claim released 0
printf 'not json\n' > "$STUB_PRLIST_FILE"
rc=$(STUB_PRLIST_NOISE=1 run)
ok "a non-array list names the first characters of stdout in the skip reason" "[ $rc = 0 ] && grep -q 'is not an array: not json' '$SFT/logs/factory.jsonl'"

echo "--- 12: bin/run.sh exit 5 (busy) burns no attempt, starts nothing, and leaves no pr-N lock"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\necho "claim busy: $1"\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "attempts is not bumped" "jq -e '.attempts==0' '$F' >/dev/null"
ok "the busy start restores stage released with no release reason" "jq -e '.stage==\"released\" and (.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
ok "the busy start keeps the Linear status at the released state and never sets In Progress" "grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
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
ok "staleReviewPending stays true and the start head and PR are recorded" "jq -e '.staleReviewPending==true and .pendingStaleReviewHead==\"def456\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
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
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep does not notify the owner again" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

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
ok "the claim state is not rewritten while the claim lock is held" "jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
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
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries and removes the pull request label despite the owner ask" "[ $rc = 0 ] && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"
ok "the retry does not ask the owner again or start a worker" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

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

echo "--- 27r: a pending pull request label removal for another PR on the branch does not skip or clear the current PR"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=5 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the current PR 6 label is still removed when the retry for PR 5 failed" "grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the successful removal for PR 6 keeps the pending record for PR 5" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=6 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a successful retry for PR 5 does not skip removing the current PR 6 label" "grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "a failed restart removal records PR 6 after PR 5's record was cleared" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27s: DEV-617: a failed label removal on the current PR keeps both pull request records on one branch"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0 when both the retry for PR 5 and the restart removal for PR 6 fail" "[ $rc = 0 ]"
ok "both failed removals keep one pending record naming PR 5 and PR 6" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5 and ((.factoryLabelRemovalPrs | sort) == [5,6])' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a following sweep attempts both pending pull requests" "[ $rc = 0 ] && grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "a following sweep clears the pending flag, primary and set after both removals succeed" "jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null and (.factoryLabelRemovalPrs // null) == null' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5 | .factoryLabelRemovalPrs=[5,6]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_PR_LABEL_REMOVE_FAIL_PR=6 run)
ok "exits 0 when only PR 5 succeeds" "[ $rc = 0 ]"
ok "a sweep where only PR 5 succeeds leaves PR 6 as primary and alone in the pending set" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6 and (.factoryLabelRemovalPrs == [6])' '$F' >/dev/null"

echo "--- 27s2: DEV-617: a successful restart removal for the primary PR drops only that PR from the pending set"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5 | .factoryLabelRemovalPrs=[5,6]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=6 STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR=5 STUB_PR_LABEL_REMOVE_FAIL_COUNT=4 run)
ok "exits 0 when the second try for PR 5 succeeds after both retries failed" "[ $rc = 0 ]"
ok "the early retry for PR 5 failed all four tries and the restart removed PR 5 on the next try" "[ \$(grep -c -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG') = 5 ]"
ok "the early retry for PR 6 failed all four tries" "[ \$(grep -c -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG') = 4 ]"
ok "PR 5 is dropped from the pending set and PR 6 is promoted" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6 and (.factoryLabelRemovalPrs == [6])' '$F' >/dev/null"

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

echo "--- 27o: the early retry skips a ticket whose labels field is missing instead of treating it as empty"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","state":{"name":"In Progress"}}}}' run)
ok "exits 0" "[ $rc = 0 ]"
ok "no needs-human label removal is attempted when the labels field is missing" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the unreadable label skip is reported" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels of ENG-1' '$T/log/out'"
ok "the pending ticket label removal record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "no fix worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 27p: the early retry treats string labels with security as a security hold"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":["security","needs-human"],"state":{"name":"In Progress"}}}}' run)
ok "exits 0" "[ $rc = 0 ]"
ok "no needs-human label removal is attempted on a security ticket with string labels" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the security hold is reported" "grep -q 'owner-only hold (Linear ticket label security)' '$T/log/out'"
ok "the pending ticket label removal record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "no fix worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 27q: --dry with unreadable Linear labels writes nothing"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run writes nothing to the factory log" "[ ! -s '$SFT/logs/factory.jsonl' ]"
ok "the dry run reports the unreadable Linear labels skip" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels of ENG-1' '$T/log/out'"
ok "the dry run calls no Linear label removal" "! grep -q 'linear label remove' '$STUB_LOG'"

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

echo "--- 30: a Done or Canceled ticket starts no worker and changes no status, label, attempt or claim field"
claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE=Done run)
ok "a Done ticket exits 0" "[ $rc = 0 ]"
ok "a Done ticket starts no worker and makes no Linear write" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG'"
ok "a Done ticket bumps no attempt and writes no claim field" "cmp -s '$F' '$T/claim.before'"
ok "a Done ticket takes no pr-5 lock" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "the sweep reports the Done ticket" "grep -q 'ticket is Done, leaving the claim for cleanup/finish' '$T/log/out' && grep -q 'ticket is Done, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl'"

claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE=Canceled run)
ok "a Canceled ticket exits 0" "[ $rc = 0 ]"
ok "a Canceled ticket starts no worker, takes no lock and makes no Linear write" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "a Canceled ticket bumps no attempt and writes no claim field" "cmp -s '$F' '$T/claim.before'"
ok "the sweep reports the Canceled ticket" "grep -q 'ticket is Canceled, leaving the claim for cleanup/finish' '$T/log/out'"

claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run)
ok "a missing Linear state exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the missing-state skip is printed and logged" "grep -q 'skip ENG-1 PR 5: could not read the Linear state of ENG-1' '$T/log/out' && grep -q 'could not read the Linear state of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE='' run)
ok "an empty Linear state exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the empty-state skip is printed and logged" "grep -q 'skip ENG-1 PR 5: could not read the Linear state of ENG-1' '$T/log/out' && grep -q 'could not read the Linear state of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run)
ok "a failed Linear read exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the failed Linear read skip is printed and logged" "grep -q 'could not read the Linear labels of ENG-1' '$T/log/out' && grep -q 'could not read the Linear labels of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE="In Progress" run)
ok "an In Progress ticket still starts exactly one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the released claim is returned to In Progress" "grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 31: an unfinished stale-review fix is retried on a later sweep and then raised to the owner"
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep clears the approval and starts one fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "the first sweep records attempts 1 with the pending head and PR" "jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
# The worker dies or finishes without pushing: settle its dispatch, release the PR lock, same head.
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
GH_TRY_FAST=1 "$SFT/bin/clear-approval.sh" --dry ENG-1 5 > "$T/log/dry-clear" 2>&1; dryrc=$?
ok "clear-approval --dry now reports nothing for the already-cleared approval" "[ $dryrc = 0 ] && ! grep -q '^WOULD ' '$T/log/dry-clear'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the second sweep starts one more fix worker although merge-approved is already gone" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "attempts is 2 and the marker still records the unchanged head" "jq -e '.attempts==2 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the exhausted sweep starts no third worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is raised exactly once with one label add and one comment" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded and attempts stay 2" "jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 31b: a stale-review fix is verified once the PR head moves, and --dry leaves the claim unchanged"
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "the first sweep starts one fix worker and records the pending head" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 run_dry)
ok "the dry sweep reports no fixable blocker and starts no worker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'WOULD start' '$T/log/out'"
ok "the dry sweep leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 run)
ok "the real sweep reports no fixable blocker and starts no second worker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the moved head clears the marker and both pending fields" "jq -e '.staleReviewPending==false and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
ok "the verification is logged and attempts is not bumped again" "grep -q 'stale review fix for PR 5 verified after head moved' '$SFT/logs/factory.jsonl' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 32: a leftover start head cannot erase a newer stale blocker after a fresh review and a new stale event"
# Start a stale fix at head aaa111.
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_DIFF_TEXT='diff --git a c' run)
ok "the first sweep starts one fix worker and records the pending head" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
# The head moves to bbb222 and a fresh factory review is posted, then the code moves to ccc222 and the review is voided.
printf 'findings\n' > "$T/review.md"
printf 'QA: PASS\nAC1: fresh review posted\n' > "$T/qa-valid.md"
: > "$STUB_LOG"
rc=0; STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc32.out" 2>&1 || rc=$?
ok "the fresh review posts and clears the stale marker and both leftover pending fields" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .staleReviewPending==false and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
# A leftover marker recorded before a new stale event must also be dropped by clear-approval.sh itself.
jq '.pendingStaleReviewHead="aaa111" | .pendingStaleReviewPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HEAD_SHA=ccc222 STUB_DIFF_TEXT='diff --git a d' "$SFT/bin/clear-approval.sh" ENG-1 5 > "$T/log/clear32" 2>&1; rc=$?
ok "clear-approval.sh voids the review, records a new stale event and drops the old pending head and PR" "[ $rc = 0 ] && jq -e '.reviewApproved==false and .staleReviewPending==true and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
# The next sweep sees the new stale blocker at head ccc222 and must start a worker, not verify the old aaa111 fix.
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=ccc222 STUB_DIFF_TEXT='diff --git a d' run)
ok "the next sweep starts a worker for the new stale blocker instead of reporting no fixable blocker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'no fixable blocker' '$T/log/out' && jq -e '.attempts==2 and .staleReviewPending==true and .pendingStaleReviewHead==\"ccc222\"' '$F' >/dev/null"
ok "the old start head is not logged as verified" "! grep -q 'stale review fix for PR 5 verified after head moved' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 33: a handed-back ticket resumes with its owner ask fields cleared, attempts reset, and one fix worker as round 1"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "one fix worker starts as round 1 of 2" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 1 of 2' '$SFT/logs/factory.jsonl'"
ok "the five owner ask fields are gone and attempts is 1" "jq -e '.attempts==1 and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null"

echo "--- 34: a ticket still carrying needs-human stays with the owner and changes nothing"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the sweep reports the ticket is already with the owner" "grep -q 'already with the owner' '$T/log/out'"
ok "the claim is byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 35: unreadable Linear labels are not a hand-back and leave the claim unchanged"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the unreadable labels skip is reported" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels or state of ENG-1' '$T/log/out'"
ok "the claim is byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"

echo "--- 36: a pending owner comment with the label removed is a hand-back: fields clear and no late comment is sent"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no late owner comment is sent" "! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "the owner ask fields clear and the sweep continues to start one fix worker as round 1" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"ownerAskBlocker\")|not)' '$F' >/dev/null"

echo "--- 37: a pending needs-human label is still retried and its fields are kept"
claim released 2
jq '.ownerAskLabelPending=true | .ownerAskCommentPending=false | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the label notification is retried" "grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
ok "the owner ask fields stay pending and ownerAskedAt is not recorded" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==false and .ownerAskBlocker==\"1 unresolved review thread(s)\" and (.ownerAskedAt//null)==null and .attempts==2' '$F' >/dev/null"

echo "--- 38: needs-human added again after a hand-back is respected because the factory marker was cleared"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the hand-back sweep with no blocker clears the factory marker and resets attempts" "[ $rc = 0 ] && jq -e '.attempts==0 and (has(\"factoryReleaseReason\")|not) and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the re-added needs-human label starts nothing on the next sweep" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'owner-only hold (Linear ticket label)' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 39: --dry on a handed-back claim prints WOULD resume and leaves the claim unchanged"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "prints WOULD resume for the hand-back" "grep -q 'WOULD resume ENG-1: handed back by the owner (needs-human removed)' '$T/log/out'"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run starts no worker and posts no notification" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"

echo "--- 40: a released claim counts as active before its capacity reservation is released so a second sweep waits"
claim released 0
mkdir -p "$SFT/state/claims/test-app/ENG-2"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-2",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"released",stageStartedAt:$n,updatedAt:$n}' > "$SFT/state/claims/test-app/ENG-2/state.json"
cp "$SFT/intake-policy.json" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean), $(entry 6 factory/ENG-2 '[]' clean)]"
mkdir -p "$T/slot"
: > "$T/slot/summary"; : > "$T/slot/runs"
SLOT_NESTED_PRLIST="[$(entry 6 factory/ENG-2 '[]' clean)]"
export SLOT_SUMMARY_FILE="$T/slot/summary" SLOT_SENTINEL="$T/slot/sentinel" SLOT_NESTED_OUT="$T/slot/nested-out" SLOT_RUN_LOG="$T/slot/runs" SLOT_NESTED_PRLIST
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
echo "run $*" >> "$SLOT_RUN_LOG"
"$SF/bin/claimctl.sh" active --summary > "$SLOT_SUMMARY_FILE" 2>&1
if [ ! -e "$SLOT_SENTINEL" ]; then
  : > "$SLOT_SENTINEL"
  printf '%s\n' "$SLOT_NESTED_PRLIST" > "$STUB_PRLIST_FILE"
  GH_TRY_FAST=1 "$SF/bin/remediate.sh" > "$SLOT_NESTED_OUT" 2>&1
fi
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "the claim counts as active before the capacity reservation is released" "[ \"\$(cat '$T/slot/summary')\" = '1 active, 0 held' ]"
ok "the nested sweep reports waiting for a free implementation slot" "grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/slot/nested-out'"
ok "only the first sweep invokes run.sh" "[ \$(wc -l < '$T/slot/runs' | tr -d ' ') = 1 ]"
ok "the nested sweep starts no second worker" "! grep -q 'fix worker started' '$T/slot/nested-out'"
ok "the main sweep does not start ENG-2 either" "! grep -q 'fix worker started for ENG-2' '$T/log/out'"
mv "$T/pol.bak" "$SFT/intake-policy.json"
rm -rf "$SFT/state/claims/test-app/ENG-2"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
unset SLOT_SUMMARY_FILE SLOT_SENTINEL SLOT_NESTED_OUT SLOT_RUN_LOG SLOT_NESTED_PRLIST

echo "--- 41: a factory-parked claim with needs-human keeps its marker after a failed start and restarts on the next sweep"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "the first sweep exits 0" "[ $rc = 0 ]"
ok "the first failed start restores stage released and keeps the factory release marker" "jq -e '.stage==\"released\" and .factoryReleaseReason==\"stage review made no progress\" and .attempts==0' '$F' >/dev/null"
ok "the first failed start keeps the Linear status at the released state and never sets In Progress" "grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
ok "no pr-5 lock is left behind by the failed start" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the second sweep exits 0 and starts one fix worker despite the needs-human ticket label" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the second sweep removes the factory-added needs-human label and clears the marker" "grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 42: a pending owner notification is retried only after the live worker and pr lock checks"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a held pr-5 lock skips before retrying the pending owner notification" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && grep -q 'the pr-5 lock is held' '$T/log/out' && jq -e '.ownerAskCommentPending==true' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5
jq '.stage="review" | .dispatchId="disp-live"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_WORKER_LIVE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "a live worker skips before retrying the pending owner notification" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && grep -q 'worker disp-live is live' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 43: a hand-back folds a pending attemptsDelta, clears the journal directory, and attempts stays reset after reconciliation"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
mkdir -p "$SFT/state/claims/test-app/ENG-1/pending-updates"
printf '{"attemptsDelta":1,"set":{"handbackProbe":"folded"}}\n' > "$SFT/state/claims/test-app/ENG-1/pending-updates/update-old.json"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the hand-back folds the pending update before resetting attempts" "jq -e '.attempts==0 and .handbackProbe==\"folded\" and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
ok "the hand-back clears the pending-updates directory" "[ ! -d '$SFT/state/claims/test-app/ENG-1/pending-updates' ]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep reconciles nothing and attempts stays reset" "[ $rc = 0 ] && jq -e '.attempts==0' '$F' >/dev/null"

echo "--- 44: an unknown start result with a dispatch keeps the claim at stage fix with its recorded dispatch"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_START_RAW='{"ok":false,"result":{"dispatchId":"disp-unknown-1","state":"outcome_unknown","failedStage":"turn_start","lastError":"start outcome not observed"}}' STUB_WORKER_START_RC=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "unknown with a dispatch is not restored to released" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-unknown-1\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "the unknown start is reported distinctly and keeps the Linear status out of In Progress" "grep -q 'stage fix start result unknown' '$T/log/out' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG'"
ok "the unknown start releases the pr-5 lock and logs no worker_start event" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1 && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"

echo "--- 45: an unknown start result without a dispatch keeps the claim at stage fix with no dispatch"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_START_RAW='{"ok":false,"error":{"message":"timed out waiting for worker"}}' STUB_WORKER_START_RC=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "unknown without a dispatch stays at stage fix and is not restored to released" "jq -e '.stage==\"fix\" and (has(\"dispatchId\")|not) and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "the unknown start without a dispatch is reported distinctly" "grep -q 'stage fix start result unknown' '$T/log/out'"

echo "--- 46: restore skips a claim another process changed while the restore lock was busy"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.real"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/restore-trigger"
exit 1
EOS
cat > "$SFT/bin/claimctl.sh" <<EOS
#!/bin/bash
if [ "\$1" = lock ] && [ -f "$T/restore-trigger" ] && [ ! -f "$T/restore-first" ]; then
  : > "$T/restore-first"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq '.stage="review" | .dispatchId="disp-other" | del(.factoryReleaseReason)' "\$F" > "\$F.tmp.\$\$" && mv "\$F.tmp.\$\$" "\$F"
  exit 1
fi
exec "$SFT/bin/claimctl.real" "\$@"
EOS
chmod +x "$SFT/bin/run.sh" "$SFT/bin/claimctl.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
cp "$SFT/bin/claimctl.real" "$SFT/bin/claimctl.sh"; chmod +x "$SFT/bin/claimctl.sh"; rm -f "$SFT/bin/claimctl.real"
rm -f "$T/restore-trigger" "$T/restore-first"
ok "exits 0" "[ $rc = 0 ]"
ok "the changed claim is left at stage review with the other process dispatch" "jq -e '.stage==\"review\" and .dispatchId==\"disp-other\" and (has(\"releasedAt\")|not)' '$F' >/dev/null"
ok "the skipped restore is logged" "grep -q 'claim changed while restoring the released stage' '$SFT/logs/factory.jsonl'"
ok "the skipped restore does not write the Linear status" "! grep -q 'orca linear status set ENG-1' '$STUB_LOG'"

echo "--- 47: a ticket response with missing or non-array labels or invalid JSON is unreadable, never a hand-back"
for shape in missing null string object parse; do
  case "$shape" in
    missing) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix"}}}';;
    null) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":null}}}';;
    string) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":"needs-human"}}}';;
    object) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":{"nodes":[{"name":"needs-human"}]}}}}';;
    parse) RAW_JSON='{not valid json';;
  esac
  claim released 2
  jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  cp "$F" "$T/claim.before"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW="$RAW_JSON" run)
  ok "unreadable labels ($shape): skip without starting or notifying" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
  ok "unreadable labels ($shape): reported as unreadable and claim unchanged" "grep -q 'could not read the Linear labels or state of ENG-1' '$T/log/out' && cmp -s '$F' '$T/claim.before'"
done

echo "--- 48: a fresh review, a cleared stale approval and the owner approving the current head complete the stale record"
claim awaiting-approval 0
jq '.prNumber=5 | .awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'findings\n' > "$T/review48.md"
printf 'QA: PASS\nAC1: review for head B\n' > "$T/qa48.md"
: > "$STUB_COMMENTS_FILE"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rc=0; STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review48.md" "$T/qa48.md" reviewer-model qa-model > "$T/rc48-review" 2>&1 || rc=$?
ok "the fresh review posts for head B" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .reviewPostedHead==\"bbb222\"' '$F' >/dev/null"
: > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/clear-approval.sh" ENG-1 5 > "$T/rc48-clear" 2>&1
ok "the stale merge-approved label is cleared and the pending flag set" "! grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.reviewApproved==true and .staleReviewPending==true and (.pendingStaleReviewHead//null)==null and (.pendingStaleReviewPr//null)==null and .awaitingHead==\"bbb222\"' '$F' >/dev/null"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "the sweep exits 0 and starts no worker for the completed stale record" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the stale record is cleared, attempts stays 0 and the current owner approval label stays" "jq -e '.staleReviewPending==false and (.pendingStaleReviewHead//null)==null and (.pendingStaleReviewPr//null)==null and .attempts==0' '$F' >/dev/null && grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "the sweep reports no fixable blocker and logs the completed record" "grep -q 'no fixable blocker' '$T/log/out' && grep -q 'stale review record complete for PR 5' '$SFT/logs/factory.jsonl'"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "a later sweep still starts no worker and changes no attempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==0 and .staleReviewPending==false' '$F' >/dev/null"

echo "--- 49: a stale owner approval does not clear the stale review record"
claim review 0
printf 'findings\n' > "$T/review49.md"
printf 'QA: PASS\nAC1: review for head B\n' > "$T/qa49.md"
: > "$STUB_COMMENTS_FILE"
STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review49.md" "$T/qa49.md" reviewer-model qa-model > "$T/rc49-review" 2>&1
jq '.awaitingDiffSha="oldsha0000000000" | .staleReviewPending=true | .pendingStaleReviewHead="bbb222" | .pendingStaleReviewPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "the stale approval leaves the stale record intact and still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.staleReviewPending==true and .pendingStaleReviewHead==\"bbb222\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
ok "the stale record is not logged as complete and the stale approval label is cleared" "! grep -q 'stale review record complete' '$SFT/logs/factory.jsonl' && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 50: a Done or Canceled handed-back ticket never has its owner fields, attempts or claim reset"
for st in Done Canceled; do
  claim released 2
  jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  cp "$F" "$T/claim.before"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE="$st" run)
  ok "$st handed-back ticket exits 0, starts no worker and changes no claim field" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
  ok "$st handed-back ticket reports the finished ticket and writes no Linear status or owner notification" "grep -q 'ticket is $st, leaving the claim for cleanup/finish' '$T/log/out' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG'"
done

echo "--- 50b: handback_check fails closed when an owner ask's ticket state is missing or null"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run)
ok "a null ticket state exits 0, starts no worker and leaves the claim unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the null-state skip is reported with a true message, not labels alone" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels or state of ENG-1' '$T/log/out'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run_dry)
ok "the same null-state skip holds under --dry and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "once the ticket state is readable again the hand-back starts one fix worker as round 1" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 51: a fix start at the review round limit exits 6, parks the claim and charges no attempt"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
exit 6
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "fix start exit 6: exits 0" "[ $rc = 0 ]"
ok "fix start exit 6: calls run.sh and starts no worker" "[ -f '$T/run-called' ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "fix start exit 6: releases the pr-5 lock" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "fix start exit 6: charges no attempt" "jq -e '.attempts==0' '$F' >/dev/null"
ok "fix start exit 6: parks the released claim at stage fix with onHold true and keeps the release reason" "jq -e '.stage==\"fix\" and .onHold==true and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "fix start exit 6: reports the review round limit and logs no failure" "grep -q 'review round limit reached for PR 5' '$SFT/logs/factory.jsonl' && ! grep -qi 'failed' '$T/log/out' && ! grep -qi 'failed' '$SFT/logs/factory.jsonl'"

echo "--- 52: DEV-741 clash-only rounds use limits.maxClashRounds and leave real-problem attempts unchanged"
cp "$SFT/intake-policy.json" "$T/pol.before-741"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# AC 1 and AC 2, and AC 6 on a claim without the new field.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "three used attempts plus a conflict-only blocker starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the conflict-only round asks no owner question" "! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
ok "the conflict-only round leaves attempts at 3 and writes clashRounds 1" "jq -e '.attempts==3 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the start log names the clash round kind and limits.maxClashRounds" "grep -q 'fix worker started for PR 5: blocker a conflict with the base branch, round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
ok "the conflict-only round does not add a journaled attempt" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry run also names the clash kind and limit.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run names the clash round kind and limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$T/log/out'"

# AC 3: three used attempts plus a real blocker still asks the owner once and starts no worker.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "three used attempts plus an unresolved review thread asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "three used attempts plus a changes-requested review asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3' '$F' >/dev/null"

# AC 4: a mixed round is a real-problem round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict together with an unresolved review thread starts one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the mixed round increments attempts only and leaves clashRounds at 0" "jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# AC 5: the clash limit asks the owner once, names the limit and starts no worker.
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reaching the clash limit starts no worker and asks once" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "the clash owner comment names limits.maxClashRounds and the used count" "grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
ok "the clash owner log line names limits.maxClashRounds and the used count" "grep -q 'left with the owner: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$SFT/logs/factory.jsonl'"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a second sweep at the clash limit asks no second question" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run would ask the owner naming limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

# Wording guard for the real-problem limit question.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the attempts limit question names limits.maxRemediationAttempts and the used count" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$SFT/logs/factory.jsonl'"

# Clash journal rescued after a busy claim lock.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "a busy claim lock journals clashRoundsDelta without touching attempts" "[ $rc = 0 ] && grep -rq '\"clashRoundsDelta\":1' '$SFT/state/claims/test-app/ENG-1/pending-updates' && jq -e '(.attempts // 0)==0 and (.clashRounds // 0)==0' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep folds the journaled clash round into clashRounds" "[ $rc = 0 ] && jq -e '.clashRounds==1 and (.attempts // 0)==0' '$F' >/dev/null"
ok "the reconciled clash journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Hand back resets both counters.
claim released 3
jq '.clashRounds=4 | .clashCountedHead="oldhead" | .ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="a conflict with the base branch" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an owner hand back resets both attempts and clashRounds to 0 and clears clashCountedHead" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==0 and (has(\"clashCountedHead\")|not) and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"

# Custom policy value and fallback for a bad value.
jq '.limits.maxClashRounds=5' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a custom limits.maxClashRounds=5 is honoured at its limit" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (5 of 5 base branch repair rounds used)' '$STUB_LOG'"
jq '.limits.maxClashRounds="many"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=9' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value falls back to 10 and still allows round 10" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.clashRounds==10 and (.attempts // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value reaches the default clash limit at 10" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
# A conflict as the only blocker reads the required checks for classification only.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "a conflict plus a failed required check with attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the failed check is classified as real without becoming a blocker" "grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'failed check' '$SFT/logs/factory.jsonl'"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_FAIL=1 run)
ok "a conflict plus an unreadable checks read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]' run)
ok "a conflict with green required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "a conflict with pending required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Conflict plus review findings: findings affect classification only and never trigger a round alone.
set_review_rounds() { # PR FINDINGS_JSON [ROUNDS_JSON]
  local r=$3
  [ -n "$r" ] || r='[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
  jq --argjson pr "$1" --argjson f "$2" --argjson r "$r" \
    '.reviewRounds={pr:$pr,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
claim released 3
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the open finding stays out of the owner question and names limits.maxRemediationAttempts" "grep -q 'blocked by a conflict with the base branch and limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'review finding' '$STUB_LOG' '$T/log/out' '$SFT/logs/factory.jsonl'"
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding below attempts 3 starts a worker and raises attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"closed"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only closed findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":false,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only open non-blocking findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 6 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "open blocking findings of another pull request are ignored and the round counts as clash" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewRounds="not an object"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "malformed reviewRounds counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '"bad rounds"'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reviewRounds with a malformed rounds list counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
jq 'del(.reviewRounds.findings) | .reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a changes-requested last round whose findings cannot be read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim without reviewRounds counts a factory CHANGES_REQUESTED verdict on the current head as real" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict otherhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim factory verdict for another head still counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an open blocking finding alone starts no worker and asks no owner question" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && jq -e '.attempts==0 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'report ENG-1 PR 5: no fixable blocker' '$T/log/out'"
claim review 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a stage review claim with a conflict and no worker starts a fix worker as a clash round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Review round history built with the real findings.sh record and check commands, so the fixture has the real shape.
printf 'FINDING 1 [blocking]: Keep the public API stable\n' > "$T/f-family.md"
printf 'F1: not fixed - left for a follow-up\n' > "$T/f-family-report.md"
: > "$T/f-approved.md"

claim released 3
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: all three review commands record changes requested, answer not fixed and approve" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[0].verdict==\"CHANGES_REQUESTED\" and .reviewRounds.findings[0].status==\"open\" and .reviewRounds.findings[0].blocking==true' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1 || rc=$?
ok "findings fixture: not fixed keeps the blocking finding open" "[ $rc = 0 ] && jq -e '.reviewRounds.findings[0].status==\"open\" and (.reviewRounds.findings[0].answer|startswith(\"not fixed -\"))' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 APPROVED "$T/f-approved.md" newhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: APPROVED appends a latest approved round without closing the open finding" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[-1].verdict==\"APPROVED\" and .reviewRounds.findings[0].status==\"open\"' '$F' >/dev/null"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict after changes requested, not fixed and APPROVED at attempts 3 starts a fix worker and raises clashRounds only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and .clashRounds==1' '$F' >/dev/null"
ok "the approved-round conflict asks no owner question" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 3
"$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1
"$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "without the APPROVED round the same conflict at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the outstanding finding conflict asks under limits.maxRemediationAttempts" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG'"

claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"APPROVED"}]'
jq '.reviewRounds.findings="unreadable"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a malformed review record whose last round is APPROVED counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

matrix_bad=0; matrix_cases=0
for verdict in APPROVED CHANGES_REQUESTED none; do
  for status in open closed; do
    for blocking in true false; do
      case "$verdict" in
        APPROVED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"},{"round":2,"verdict":"APPROVED"}]';;
        CHANGES_REQUESTED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"}]';;
        none) rounds='[]';;
      esac
      jq -n --argjson rounds "$rounds" --arg status "$status" --argjson blocking "$blocking" \
        '{reviewRounds:{pr:5,stop:false,ownerQuestionAt:null,findings:[{id:"F1",blocking:$blocking,status:$status}],rounds:$rounds}}' > "$T/matrix.json"
      expect=clash
      [ "$verdict" = APPROVED ] || { [ "$status" = open ] && [ "$blocking" = true ] && expect=real; }
      got=clash
      ( export FACTORY_DEFER_PROJECT=1; . "$SFT/bin/lib.sh"; review_rounds_real "$T/matrix.json" 5 ) && got=real
      matrix_cases=$((matrix_cases+1))
      if [ "$got" != "$expect" ]; then
        matrix_bad=$((matrix_bad+1))
        echo "  matrix mismatch: verdict=$verdict status=$status blocking=$blocking expected=$expect got=$got"
      fi
    done
  done
done
ok "all 12 last verdict, finding status and blocking combinations follow the review round rule" "[ $matrix_cases = 12 ] && [ $matrix_bad = 0 ]"

cp "$T/pol.before-741" "$SFT/intake-policy.json"

echo "--- 53: DEV-741 F12 forge review blockers keep a conflict round real and read failures skip"
# A conflict plus an unresolved thread at one used attempt (limit 2) starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The same at the attempts limit asks the owner once and leaves clashRounds unchanged.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A failed read of either forge blocker skips the claim and changes nothing.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/reviews-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_REVIEWS_FAIL=1 run)
ok "a failed latest reviews read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the changes-requested reviews' '$T/log/out' && grep -q 'could not read the changes-requested reviews of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/reviews-fail-before'"
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/threads-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_THREADS_FAIL=1 run)
ok "a failed unresolved threads read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the unresolved review threads' '$T/log/out' && grep -q 'could not read the unresolved review threads of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/threads-fail-before'"

# No thread and no review stays a clash round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict with no thread and no review stays clash-only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry runs for each blocker kind report the same owner question and start nothing.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "the dry run with a conflict and an unresolved thread at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: 1 unresolved review thread(s);a conflict with the base branch' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "the dry run with a conflict and a changes-requested review at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: a conflict with the base branch;changes requested by alice' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
