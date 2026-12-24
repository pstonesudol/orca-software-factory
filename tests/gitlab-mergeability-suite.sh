#!/bin/bash
# tests/gitlab-mergeability-suite.sh [REPO_DIR]
# Stub tests for the GitLab mergeability gate in bin/review-stage.sh start: the forge detailed_merge_status buckets
# plus the independent diff-base versus target-tip ancestry check for GitLab merge-commit projects that report
# mergeable while behind, conflict priority, and an unreadable ancestry check treated as unknown with a log line.
# Fake HOME, stub glab and orca; never touches real GitLab or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-gitlab-mergeability-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/glab" <<'ZZZ'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*)
  case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
case "$*" in
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    DMS="${STUB_DMS:-mergeable}"
    BASESHA="${STUB_BASE_SHA:-basehead1}"
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":[],"detailed_merge_status":"'"$DMS"'","merged_at":null,"merge_commit_sha":null,"sha":"headsha1","head_pipeline":null,"diff_refs":{"base_sha":"'"$BASESHA"'"}}'
    exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    [ "$STUB_BRANCH_FAIL" = 1 ] && { echo "stub branch head read failure" >&2; exit 1; }
    echo '{"name":"main","commit":{"id":"'"${STUB_TARGET_HEAD:-basehead1}"'"}}'
    exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
ZZZ
cat > "$T/stub/gh" <<'ZZZ'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
ZZZ
cat > "$T/stub/orca" <<'ZZZ'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Gate review","description":"Review gate test.","labels":[]},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration send") echo '{"ok":true,"result":{"messageId":"msg-1","chatId":"chat-1"}}';;
esac
exit 0
ZZZ
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
env PROJECT_NAME="Widgets" GITHUB_REPO=acme/widgets TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
SFT="$HOME/.orca/software-factory"; P="$SFT/intake-policy.json"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .models["code-reviewer"]=["stub/reviewer-model","stub/other-model"] | .stageRouting.codeReviewer="bot" | .repositories["Widgets"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/widgets"})' "$P" > "$T/pol" && mv "$T/pol" "$P"

echo "--- merge_state_pr: unstable and blocked are decided by ancestry on GitLab"
GLREPO="https://gitlab.example.com/acme/widgets"
for dms in unstable blocked; do
  ok "gitlab merge_state_pr maps $dms to clean when ancestry is up to date" "[ \"\$(GH_TRY_FAST=1 STUB_DMS=$dms STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 bash -c '. \"\$1/bin/lib.sh\" >/dev/null 2>&1; merge_state_pr \"\$2\" 9' _ '$SFT' '$GLREPO')\" = clean ]"
  ok "gitlab merge_state_pr maps $dms to behind when ancestry is behind" "[ \"\$(GH_TRY_FAST=1 STUB_DMS=$dms STUB_BASE_SHA=oldbase STUB_TARGET_HEAD=newhead bash -c '. \"\$1/bin/lib.sh\" >/dev/null 2>&1; merge_state_pr \"\$2\" 9' _ '$SFT' '$GLREPO')\" = behind ]"
done
ok "gitlab merge_state_pr keeps an unreadable state unknown" "[ \"\$(GH_TRY_FAST=1 STUB_DMS=checking STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 bash -c '. \"\$1/bin/lib.sh\" >/dev/null 2>&1; merge_state_pr \"\$2\" 9' _ '$SFT' '$GLREPO')\" = unknown ]"

fresh_claim() { # KEY
  local k
  for k in $("$SFT/bin/claimctl.sh" active); do "$SFT/bin/claimctl.sh" set-stage "$k" "done"; done
  "$SFT/bin/claimctl.sh" claim "$1" || exit 1
  mkdir -p "$HOME/orca/workspaces/widgets/$(echo "$1" | tr A-Z a-z)-wt"
  "$SFT/bin/claimctl.sh" set-stage "$1" review
}
field() { jq -r --arg f "$2" '.[$f] // ""' "$SFT/state/claims/widgets/$1/state.json"; }

echo "--- clean: mergeable detailed_merge_status and a diff base equal to the target tip proceeds"
fresh_claim ENG-1
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 STUB_DMS=mergeable STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 "$SFT/bin/review-stage.sh" start ENG-1 9 > "$T/log/r1" 2>&1 || rc=$?
ok "clean: start exits 0" "[ $rc = 0 ]"
ok "clean: the request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG' && grep -q '^sent msg-1 chat chat-1' '$T/log/r1'"
ok "clean: the diff base was confirmed against the target branch head" "grep -q 'repository/branches/main' '$STUB_LOG'"
ok "clean: nothing is refused or logged unknown" "! grep -q 'refusing' '$T/log/r1' && ! grep -q 'state: unknown' '$T/log/r1'"
ok "clean: records the bot route" "[ \"\$(field ENG-1 reviewRoute)\" = bot ]"

echo "--- behind: mergeable detailed_merge_status with a stale diff base proceeds with the review request"
fresh_claim ENG-2
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_DMS=mergeable STUB_BASE_SHA=oldbase STUB_TARGET_HEAD=newhead "$SFT/bin/review-stage.sh" start ENG-2 9 > "$T/log/r2" 2>&1 || rc=$?
ok "behind: start exits 0" "[ $rc = 0 ]"
ok "behind: message says it may still conflict and requests the review anyway" "grep -q '^PR 9 is behind main (state: behind) and may still conflict; conflicts are still checked at merge time. Requesting the review anyway.$' '$T/log/r2' && ! grep -q 'merges cleanly' '$T/log/r2' && ! grep -q 'refusing' '$T/log/r2'"
ok "behind: the target branch head was read" "grep -q 'repository/branches/main' '$STUB_LOG'"
ok "behind: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "behind: records the bot route and review fields" "[ \"\$(field ENG-2 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-2 botSentAt)\" ] && [ \"\$(field ENG-2 botMsgId)\" = msg-1 ] && [ \"\$(field ENG-2 botChatId)\" = chat-1 ]"
ok "behind: logs the behind state with the conflict caveat" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'behind the base and may still conflict; conflicts are still checked at merge time; proceeding to request a review' '$SFT/logs/factory.jsonl' && ! grep -q 'merges cleanly' '$SFT/logs/factory.jsonl'"
ok "behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-widgets-ENG-2' ]"

echo "--- conflict wins over behind: a conflicting detailed_merge_status refuses without consulting ancestry"
fresh_claim ENG-3
BEFORE=$(cat "$SFT/state/claims/widgets/ENG-3/state.json")
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 STUB_DMS=conflict STUB_BASE_SHA=oldbase STUB_TARGET_HEAD=newhead "$SFT/bin/review-stage.sh" start ENG-3 9 > "$T/log/r3" 2>&1 || rc=$?
ok "conflict priority: start exits 2" "[ $rc = 2 ]"
ok "conflict priority: message names the conflict step, not behind" "grep -q '^refusing to request a review for ENG-3: PR 9 conflicts with main (state: conflict). No review was requested.' '$T/log/r3' && ! grep -q 'is behind main' '$T/log/r3'"
ok "conflict priority: no diff-base ancestry read is needed" "! grep -q 'repository/branches/main' '$STUB_LOG'"
ok "conflict priority: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "conflict priority: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/widgets/ENG-3/state.json')\" = '$BEFORE' ]"

echo "--- unknown: an unreadable target branch head retries briefly, logs unknown and proceeds"
fresh_claim ENG-4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_DMS=mergeable STUB_BASE_SHA=basehead1 STUB_BRANCH_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-4 9 > "$T/log/r4" 2>&1 || rc=$?
ok "unknown ancestry: start exits 0" "[ $rc = 0 ]"
ok "unknown ancestry: the branch head read retried three times" "[ \$(grep -c 'repository/branches/main' '$STUB_LOG') = 3 ]"
ok "unknown ancestry: prints the unknown line" "grep -q 'mergeability of PR 9 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r4'"
ok "unknown ancestry: the request is sent anyway" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "unknown ancestry: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown; proceeding to request a review' '$SFT/logs/factory.jsonl'"
ok "unknown ancestry: records the bot route" "[ \"\$(field ENG-4 reviewRoute)\" = bot ]"

echo "--- need_rebase: GitLab's own behind bucket proceeds without an extra ancestry read"
fresh_claim ENG-5
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 STUB_DMS=need_rebase STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 "$SFT/bin/review-stage.sh" start ENG-5 9 > "$T/log/r5" 2>&1 || rc=$?
ok "need_rebase: start exits 0" "[ $rc = 0 ]"
ok "need_rebase: message says it merges cleanly and requests the review anyway" "grep -q '^PR 9 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r5' && ! grep -q 'refusing' '$T/log/r5'"
ok "need_rebase: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "need_rebase: records the bot route" "[ \"\$(field ENG-5 reviewRoute)\" = bot ]"
ok "need_rebase: no diff-base ancestry read is needed" "! grep -q 'repository/branches/main' '$STUB_LOG'"

echo "--- reported behind with a failing ancestry read still proceeds: behind is never downgraded to unknown"
fresh_claim ENG-14
: > "$STUB_LOG"
rc=0; GH_TRY_FAST=1 STUB_DMS=need_rebase STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 STUB_BRANCH_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-14 9 > "$T/log/r14" 2>&1 || rc=$?
ok "gitlab reported behind with failing ancestry read: start exits 0" "[ $rc = 0 ]"
ok "gitlab reported behind with failing ancestry read: message says merges cleanly and not unknown" "grep -q '^PR 9 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r14' && ! grep -q 'state: unknown' '$T/log/r14'"
ok "gitlab reported behind with failing ancestry read: no ancestry read is needed" "! grep -q 'repository/branches/main' '$STUB_LOG'"
ok "gitlab reported behind with failing ancestry read: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "gitlab reported behind with failing ancestry read: records the bot route" "[ \"\$(field ENG-14 reviewRoute)\" = bot ]"
ok "gitlab reported behind with failing ancestry read: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-widgets-ENG-14' ]"

echo "--- other non-conflict states: unstable, blocked, draft and not_approved proceed when behind or up to date"
for spec in "6 unstable" "7 blocked" "8 draft_status" "9 not_approved" "10 unstable" "11 blocked" "12 draft_status" "13 not_approved"; do
  set -- $spec; key="ENG-$1"; dms=$2
  fresh_claim "$key"
  : > "$STUB_LOG"
  case "$key" in
    ENG-6|ENG-7|ENG-8|ENG-9)
      rc=0; GH_TRY_FAST=1 STUB_DMS="$dms" STUB_BASE_SHA=oldbase STUB_TARGET_HEAD=newhead "$SFT/bin/review-stage.sh" start "$key" 9 > "$T/log/r$1" 2>&1 || rc=$?
      ok "gitlab $dms behind: start exits 0" "[ $rc = 0 ]"
      ok "gitlab $dms behind: message says it may still conflict and requests the review anyway" "grep -q '^PR 9 is behind main (state: behind) and may still conflict; conflicts are still checked at merge time. Requesting the review anyway.$' '$T/log/r$1' && ! grep -q 'merges cleanly' '$T/log/r$1' && ! grep -q 'refusing' '$T/log/r$1'"
      ok "gitlab $dms behind: the target branch head was read" "grep -q 'repository/branches/main' '$STUB_LOG'"
      ok "gitlab $dms behind: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
      ok "gitlab $dms behind: records the bot route" "[ \"\$(field $key reviewRoute)\" = bot ]"
      ok "gitlab $dms behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-widgets-$key' ]";;
    *)
      rc=0; GH_TRY_FAST=1 STUB_DMS="$dms" STUB_BASE_SHA=basehead1 STUB_TARGET_HEAD=basehead1 "$SFT/bin/review-stage.sh" start "$key" 9 > "$T/log/r$1" 2>&1 || rc=$?
      ok "gitlab $dms up to date: start exits 0" "[ $rc = 0 ]"
      ok "gitlab $dms up to date: the diff base was confirmed against the target branch head" "grep -q 'repository/branches/main' '$STUB_LOG'"
      ok "gitlab $dms up to date: the request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'refusing' '$T/log/r$1'"
      ok "gitlab $dms up to date: records the bot route" "[ \"\$(field $key reviewRoute)\" = bot ]";;
  esac
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
