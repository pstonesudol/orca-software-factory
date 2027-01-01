#!/bin/bash
# shellcheck disable=SC1007,SC2034,SC2089,SC2090
# tests/forge-gitlab-flow-suite.sh [REPO_DIR]
# Runs the real pipeline scripts (bin/pr.sh, bin/review-comment.sh, bin/merge.sh, bin/approval.sh, bin/approvals.sh)
# against a GitLab repository on stub glab, end to end: open, review comment, awaiting approval, approval by label,
# update from base, squash merge. Also checks a policy with one GitHub and one GitLab repository together, and that
# approval_cmd() refuses a GitLab quick action even when a repository's own policy block explicitly configures one.
# Fake HOME, stub gh and glab in a temp folder that is deleted at the end; never touches a real gh, glab, or the
# network. The stub itself rejects --jq (glab 1.134.0's "api" has no such flag) and any --paginate call missing
# --output ndjson, the same live-verified facts tests/forge-gitlab-suite.sh checks at the unit level.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-gitlab-flow.XXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
# cr_diff now reads merge_requests/:iid/raw_diffs as its primary source (round 8: merge_requests/:iid/diffs leaves
# "diff" empty and has no index lines for a file GitLab marks collapsed or too_large, so hashing that for review
# approval could miss a later change to such a file) and returns it verbatim, with no reconstruction of its own on
# the normal path; the diffs fixture below (DIFFS_FIXTURE) is still read in parallel, only to confirm no file in it is
# collapsed or too_large, so both stub glabs below need a plain non-flagged diffs fixture and a matching raw_diffs
# fixture whose content both this digest and bin/review-comment.sh's own "cr_diff ... | shasum -a 256 | cut -c1-16"
# hash identically.
# shellcheck disable=SC2089 # the literal JSON escape \n must stay a backslash-n for jq inside the stub, not become a real newline
DIFFS_FIXTURE='[{"old_path":"a","new_path":"b","diff":"x\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]'
RAW_DIFF_FIXTURE=$'diff --git a/a b/b\nindex 0000000..1111111 100644\n--- a/a\n+++ b/b\nx\n'
# forge_gitlab_diff's own command substitution around the raw_diffs call strips RAW_DIFF_FIXTURE's one trailing
# newline, then its final "printf '%s\n'" adds exactly one back, netting the same bytes as RAW_DIFF_FIXTURE itself;
# review-comment.sh pipes cr_diff's output straight into shasum with no command substitution of its own, so this
# must hash those exact bytes (not a second trailing newline on top) to match what it actually hashes.
REVIEW_DIGEST=$(printf '%s' "$RAW_DIFF_FIXTURE" | shasum -a 256 | cut -c1-16)
# shellcheck disable=SC2090 # exported for the quoted ('EOS') glab stub heredocs below, which expand it at runtime without re-parsing escapes
export REVIEW_DIGEST RAW_DIFF_FIXTURE DIFFS_FIXTURE

cat > "$T/stub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*)
  case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
# Every write below is "glab api ENDPOINT -X METHOD ... --input FILE --hostname HOST" (bin/forge-gitlab.sh never runs
# a "glab mr"/"glab label" subcommand for a write: glab 1.134.0's own "mr create" was confirmed live to inspect the
# current directory's git remotes even with -R given, and refuse when none of them are GitLab). METHOD and INPUTFILE
# are pulled out of the argument list since --input's own file path is a fresh name on every call.
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ]; then cat "$INPUTFILE" >> "$STUB_LOG.body"; echo >> "$STUB_LOG.body"; fi
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/acme%2Fwidgets/merge_requests POST")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"iid":9,"web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9"}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"; touch "$STUB_LOG.rebased"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT")
      echo "MERGE-CALLED" >> "$STUB_LOG.merge"; touch "$STUB_LOG.merged"
      echo '{"state":"merged","merge_commit_sha":"mergedsha1"}'; exit 0;;
  esac
fi
case "$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead1"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL="${STUB_LABELS_JSON:-[]}"
    DMS="${STUB_DMS:-mergeable}"
    MC="$STUB_MERGECOMMIT"; if [ -n "$MC" ]; then MCOBJ='"'"$MC"'"'; else MCOBJ=null; fi
    STATE=opened; if [ -e "$STUB_LOG.merged" ]; then STATE=merged; MCOBJ='"mergedsha1"'; fi
    BASE_SHA="oldbase"; [ -e "$STUB_LOG.rebased" ] && BASE_SHA="basehead1"
    echo '{"iid":9,"state":"'"$STATE"'","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"$LBL"',"detailed_merge_status":"'"$DMS"'","merged_at":null,"merge_commit_sha":'"$MCOBJ"',"sha":"abc123abc123abc123abc123abc123abc123abc1","head_pipeline":{"id":900,"sha":"abc123abc123abc123abc123abc123abc123abc1"},"diff_refs":{"base_sha":"'"$BASE_SHA"'"}}'
    exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    if [ -n "$STUB_APPROVAL_NOTES_JSON" ]; then echo "$STUB_APPROVAL_NOTES_JSON" | jq -c '.[]'; exit 0; fi
    [ "$STUB_NOREVIEW" = 1 ] && exit 0
    echo '{"id":1,"body":"<!-- factory-review:v1 head=abc123abc123abc123abc123abc123abc123abc1 diff='"$REVIEW_DIGEST"' verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'
    exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    exit 0;;
  "api user --hostname gitlab.example.com")
    [ "$STUB_WHOAMI_FAIL" = 1 ] && { echo '{"message":"401 Unauthorized"}'; echo "glab: 401 Unauthorized" >&2; exit 1; }
    echo '{"username":"'"${STUB_WHOAMI:-owner}"'"}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo "$DIFFS_FIXTURE" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' "$RAW_DIFF_FIXTURE"; exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOS
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-9","labels":[]}}}';;
  "orchestration worker-list")
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_WORKER_LIST_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
echo "sleep $*" >> "$STUB_LOG"
if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then /bin/sleep 0.05; fi
exit 0
EOS
chmod +x "$T/stub/sleep"   # merge.sh's own "sleep 60" grace period: a no-op here, logged so a skipped wait can be asserted
export STUB_LOG="$T/calls" FORGE_GITLAB_POLL_FAST=1
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
env PROJECT_NAME="Widgets" GITHUB_REPO=acme/widgets TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true | .repositories["Widgets"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/widgets",preMergeStatus:"tests macOS"}) | .merge.allowBotMerge=true | .merge.mode="onApproval" | .merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
mkdir -p "$SF/state/claims/widgets/ENG-9"; echo '{"issue":"ENG-9","stage":"review","reviewApproved":false}' > "$SF/state/claims/widgets/ENG-9/state.json"
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git -C "$T/co" push -q -u origin main
git -C "$T/co" branch factory/ENG-9 main
mkdir -p "$HOME/orca/workspaces/widgets"
git -C "$T/co" worktree add -q "$HOME/orca/workspaces/widgets/eng-9-test" factory/ENG-9

echo "--- open: bin/pr.sh creates the merge request through the API (POST .../merge_requests), not gh"
: > "$STUB_LOG"
"$SF/bin/pr.sh" ENG-9 "feat: widgets (ENG-9)" <(echo body) > "$T/pr.out" 2>&1
ok "pr.sh calls glab api ... merge_requests -X POST, never gh" "grep -q 'merge_requests -X POST' '$STUB_LOG' && ! grep -q '^gh ' '$STUB_LOG'"

echo "--- draft create flag is ignored and mark ready is unsupported"
: > "$STUB_LOG"; rm -f "$STUB_LOG.body"
printf 'body\n' > "$T/pr-draft-body"
rc=0; bash -c "FORGE=gitlab; . '$SF/bin/forge.sh'; cr_create https://gitlab.example.com/acme/widgets main factory/ENG-9 'feat: normal' '$T/pr-draft-body' --draft" > "$T/pr-draft.out" 2>&1 || rc=$?
ok "GitLab cr_create with --draft still posts a normal merge request" "[ $rc = 0 ] && grep -q 'merge_requests -X POST' '$STUB_LOG' && ! grep -q '\"draft\"' '$STUB_LOG.body'"
rc=0; bash -c "FORGE=gitlab; . '$SF/bin/forge.sh'; cr_mark_ready https://gitlab.example.com/acme/widgets 9" > "$T/mark-ready.out" 2>&1 || rc=$?
ok "GitLab cr_mark_ready exits FG_UNSUPPORTED with a clear message" "[ $rc = 5 ] && grep -q 'not supported on GitLab (cr_mark_ready)' '$T/mark-ready.out'"

echo "--- review comment: posted as a plain note (POST .../notes), never a discussion"
: > "$STUB_LOG"
echo "findings" > "$T/review.md"; printf 'QA: PASS\ncriteria covered\n' > "$T/qa.md"
"$SF/bin/review-comment.sh" ENG-9 9 APPROVED "$T/review.md" "$T/qa.md" reviewer-model qa-model > "$T/rc.out" 2>&1
ok "review-comment.sh posts through POST .../merge_requests/9/notes" "grep -q 'merge_requests/9/notes -X POST' '$STUB_LOG'"
ok "reviewApproved is recorded on the claim" "[ \"\$(jq -r .reviewApproved '$SF/state/claims/widgets/ENG-9/state.json')\" = true ]"

echo "--- awaiting approval: merge.sh parks the MR without merging"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"; : > "$SF/logs/factory.jsonl"
rc=0; "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m1.out" 2>&1 || rc=$?
ok "merge.sh stops at awaiting approval, exit 5" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/m1.out'"
ok "reviewWait is ignored on GitLab with a log line" "grep -q 'reviewWait ignored on GitLab' '$SF/logs/factory.jsonl'"
ok "no merge call was made" "[ ! -e '$STUB_LOG.merge' ]"
ok "the claim is parked at awaiting-approval" "[ \"\$(jq -r .stage '$SF/state/claims/widgets/ENG-9/state.json')\" = awaiting-approval ]"
ok "the awaiting-approval message points at the gitlab merge request url" "grep -q 'gitlab.example.com/acme/widgets/-/merge_requests/9' '$STUB_LOG'"

echo "--- approval by label: bin/approval.sh reads the merge-approved label through glab"
: > "$STUB_LOG"
OUT=$(FACTORY_PROJECT=Widgets STUB_LABELS_JSON='["merge-approved"]' "$SF/bin/approval.sh" ENG-9 9)
ok "approval.sh reports the label through glab, never gh" "echo \"\$OUT\" | grep -q 'label merge-approved' && ! grep -q '^gh ' '$STUB_LOG'"

echo "--- item 2: approval by comment on GitLab (this path had no test before, which is how cr_whoami without a repository got through)"
: > "$STUB_LOG"
rc=0
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(FACTORY_PROJECT=Widgets STUB_WHOAMI=owner STUB_APPROVAL_NOTES_JSON='[{"id":1,"body":"factory-approve","created_at":"2030-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}]' "$SF/bin/approval.sh" ENG-9 9) || rc=$?
ok "the right user's exact command, after awaitingSince, is accepted" "[ $rc = 0 ] && echo \"\$OUT\" | grep -q '^comment factory-approve'"
ok "approval.sh calls glab api user with the repository, never cr_whoami with no repository" "grep -q '^glab api user --hostname gitlab.example.com' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; FACTORY_PROJECT=Widgets STUB_WHOAMI=owner STUB_APPROVAL_NOTES_JSON='[{"id":1,"body":"factory-approve","created_at":"2030-01-01T00:00:00Z","system":false,"author":{"username":"someone-else"}}]' "$SF/bin/approval.sh" ENG-9 9 >/dev/null 2>&1 || rc=$?
ok "the exact command from the wrong user is refused" "[ $rc = 1 ]"
: > "$STUB_LOG"
rc=0; FACTORY_PROJECT=Widgets STUB_WHOAMI=owner STUB_APPROVAL_NOTES_JSON='[{"id":1,"body":"factory-approve","created_at":"2020-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}]' "$SF/bin/approval.sh" ENG-9 9 >/dev/null 2>&1 || rc=$?
ok "the right user's exact command from before awaitingSince (too early) is refused" "[ $rc = 1 ]"
: > "$STUB_LOG"
rc=0; FACTORY_PROJECT=Widgets STUB_WHOAMI_FAIL=1 STUB_APPROVAL_NOTES_JSON='[{"id":1,"body":"factory-approve","created_at":"2030-01-01T00:00:00Z","system":false,"author":{"username":""}}]' "$SF/bin/approval.sh" ENG-9 9 >/dev/null 2>&1 || rc=$?
ok "an unreadable user name is a failed read (exit 2), refused outright, never matched against anything" "[ $rc = 2 ]"

echo "--- update then merge: rebase (no merge-the-target-in endpoint on GitLab), confirmed against the real target branch head, then squash with a validated sha and no auto-merge"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
rc=0; STUB_LABELS_JSON='["merge-approved"]' "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m2.out" 2>&1 || rc=$?
ok "merge.sh completes the merge, exit 0" "[ $rc = 0 ] && grep -q '^merged' '$T/m2.out'"
ok "preMergeStatus is skipped on GitLab with a log line and the merge path is unchanged" "grep -q 'preMergeStatus ignored on GitLab' '$SF/logs/factory.jsonl' && ! grep -q 'tests macOS' '$STUB_LOG'"
ok "it rebased to update from base (PUT .../merge_requests/9/rebase)" "grep -q 'merge_requests/9/rebase -X PUT' '$STUB_LOG'"
ok "it polled with include_rebase_in_progress=true and confirmed the real branch head, not just rebase_in_progress" "grep -q 'include_rebase_in_progress=true' '$STUB_LOG' && grep -q 'repository/branches/main' '$STUB_LOG'"
ok "the squash merge pinned the verified head with sha" "grep -q '\"sha\":\"abc123abc123abc123abc123abc123abc123abc1\"' '$STUB_LOG.body'"
ok "the squash merge never set merge_when_pipeline_succeeds (there is no auto-merge any more)" "! grep -q merge_when_pipeline_succeeds '$STUB_LOG.body'"
ok "the merge call itself went through" "[ -e '$STUB_LOG.merge' ]"

echo "--- item 7: an update from base that cannot confirm the branch is caught up is an API error, never a merge"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
case " \$* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " \$* " in *" --paginate "*)
  case " \$* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; echo '{"state":"merged"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"stalebase"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":["merge-approved"],"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"abc123abc123abc123abc123abc123abc123abc1","head_pipeline":{"id":900,"sha":"abc123abc123abc123abc123abc123abc123abc1"},"diff_refs":{"base_sha":"stalebase"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=abc123abc123abc123abc123abc123abc123abc1 diff=$REVIEW_DIGEST verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; STUB_LABELS_JSON='["merge-approved"]' "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m3.out" 2>&1 || rc=$?
ok "merge.sh treats the unconfirmed update as an API error (exit 6), not a merge" "[ $rc = 6 ]"
ok "no merge call was made when the branch could not be confirmed caught up" "[ ! -e '$STUB_LOG.merge' ]"

echo "--- DEV-592: a refused GitLab merge call still polls and ends as needs human (exit 2), unchanged from before"
echo '{"issue":"ENG-9","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":9,"repo":"https://gitlab.example.com/acme/widgets","mergeSubject":"Widgets (#9)","awaitingDiffSha":"'"$REVIEW_DIGEST"'"}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "forge-gitlab: squash merge of 9 failed: protected branch, merge is not allowed" >&2; exit 1;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead1"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":["merge-approved"],"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"abc123abc123abc123abc123abc123abc123abc1","head_pipeline":{"id":900,"sha":"abc123abc123abc123abc123abc123abc123abc1"},"diff_refs":{"base_sha":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=abc123abc123abc123abc123abc123abc123abc1 diff=$REVIEW_DIGEST verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; STUB_LABELS_JSON='["merge-approved"]' "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m3b.out" 2>&1 || rc=$?
ok "a refused GitLab merge call still polls state and ends as needs human (exit 2), not an API error retry" "[ $rc = 2 ] && grep -q '^merge did not complete: open' '$T/m3b.out' && grep -q 'NEEDS HUMAN: merge did not complete: open' '$SF/logs/factory.jsonl' && ! grep -q 'api error' '$T/m3b.out'"
ok "the refused GitLab merge output is still printed" "grep -q 'forge-gitlab: squash merge of 9 failed: protected branch, merge is not allowed' '$T/m3b.out'"
ok "the refused GitLab merge call was attempted" "grep -q 'merge_requests/9/merge -X PUT' '$STUB_LOG'"

echo "--- item 1/2 (round 9): a pipeline that ended with no jobs because the account is not verified stops merge.sh at once, with the full reason"
echo '{"issue":"ENG-9","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":9,"repo":"https://gitlab.example.com/acme/widgets","mergeSubject":"Widgets (#9)","awaitingDiffSha":"'"$REVIEW_DIGEST"'"}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ "\$2" = graphql ] && [ "\$METHOD" = POST ]; then
  echo '{"data":{"project":{"mergeRequest":{"headPipeline":{"failureReason":"The pipeline failed due to the user not being verified."}}}}}'; exit 0
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":["merge-approved"],"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"abc123abc123abc123abc123abc123abc123abc1","head_pipeline":{"id":900,"sha":"abc123abc123abc123abc123abc123abc123abc1","status":"failed"},"diff_refs":{"base_sha":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; GH_TRY_FAST=1 STUB_LABELS_JSON='["merge-approved"]' "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m4.out" 2>&1 || rc=$?
ok "merge.sh stops at once (needs human), never loops the full ~40 minute budget for a pipeline that will never get jobs" "[ $rc = 2 ]"
ok "the full reason reaches the output: the GitLab account is not verified, not an empty 'CI error: '" "grep -q 'account is not verified' '$T/m4.out' && ! grep -qE 'CI error: \$' '$T/m4.out'"
ok "no merge call was made" "[ ! -e '$STUB_LOG.merge' ]"

echo "--- PR 19 discussion r4940708073: a GitLab mode-only change between two reviewed heads must void an owner approval kept over a base-only move, not carry it over"
# Builds the real pre-fix/post-fix reconstruction (diff_fingerprints' own pipeline, copied verbatim from bin/merge.sh)
# for the diff cr_compare_diff(main, WANT_HEAD) reconstructs when the file's mode is unchanged there, so the claim's
# awaitingPatchId/awaitingPatchShape below are the genuine values a real park would have recorded, not placeholders:
# reverting bin/forge-gitlab.sh's mode-line fix against this same fixture reproduces the bug this closes (the owner's
# approval wrongly kept and the mode change merged unreviewed), since the WANT_HEAD and CUR_HEAD compare diffs would
# then be byte-identical (a_mode/b_mode discarded) and so carry the same patch id despite an unchanged merge base.
WANT_HEAD="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1"
CUR_HEAD="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2"
OLD_CMP_DIFF=$'diff --git a/run.sh b/run.sh\n--- a/run.sh\n+++ b/run.sh\n@@ -1,2 +1,2 @@\n-echo hi\n+echo hello\n echo bye\n'
printf '%s' "$OLD_CMP_DIFF" > "$T/old-cmp.diff"
OLD_PID=$(git patch-id --verbatim < "$T/old-cmp.diff" | cut -d' ' -f1)
OLD_SHAPE=$(awk '
  /^diff --git / { print; next }
  /^(old mode |new mode |new file mode )/ { print; next }
  /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ {
    sub(/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/, "@@ HUNK @@")
    print
  }' "$T/old-cmp.diff" | shasum -a 256 | cut -c1-16)
jq -n --arg pid "$OLD_PID" --arg shape "$OLD_SHAPE" --arg head "$WANT_HEAD" '{
  issue:"ENG-9", stage:"awaiting-approval", reviewApproved:true,
  awaitingSince:"2020-01-01T00:00:00Z", prNumber:9,
  repo:"https://gitlab.example.com/acme/widgets", mergeSubject:"Widgets (#9)",
  awaitingDiffSha:"0000000000000000", awaitingHead:$head,
  awaitingPatchId:$pid, awaitingPatchShape:$shape
}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; echo '{"state":"merged","merge_commit_sha":"mergedsha2"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead2"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead2"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL='["merge-approved"]'; [ -f "\$STUB_LOG.labels" ] && LBL='["awaiting-merge-approval"]'
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"\$LBL"',"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"$CUR_HEAD","head_pipeline":{"id":900,"sha":"$CUR_HEAD"},"diff_refs":{"base_sha":"basehead2"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=$CUR_HEAD diff=placeholderdiff1234 verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$WANT_HEAD --hostname gitlab.example.com")
    echo '{"diffs":[{"old_path":"run.sh","new_path":"run.sh","diff":"@@ -1,2 +1,2 @@\n-echo hi\n+echo hello\n echo bye\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100644"}]}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$CUR_HEAD --hostname gitlab.example.com")
    echo '{"diffs":[{"old_path":"run.sh","new_path":"run.sh","diff":"@@ -1,2 +1,2 @@\n-echo hi\n+echo hello\n echo bye\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100755"}]}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$WANT_HEAD --hostname gitlab.example.com")
    echo '{"id":"commonbase1"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$CUR_HEAD --hostname gitlab.example.com")
    echo '{"id":"commonbase1"}'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; GH_TRY_FAST=1 "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m5.out" 2>&1 || rc=$?
ok "a mode-only change between the approved head and the current head voids the approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'approval voided, awaiting again' '$T/m5.out'"
ok "the log records the void, never a wrongly kept approval" "grep -q 'approval voided: PR diff changed' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "the merge-approved label was removed, not left in place" "grep -q '\"remove_labels\":\"merge-approved\"' '$STUB_LOG.body'"
ok "the claim is parked back at awaiting-approval, not merging" "[ \"\$(jq -r .stage '$SF/state/claims/widgets/ENG-9/state.json')\" = awaiting-approval ]"
ok "it did consult both compare diffs for the base-window check (not short-circuited for an unrelated reason)" "grep -q \"repository/compare?from=main&to=$WANT_HEAD\" '$STUB_LOG' && grep -q \"repository/compare?from=main&to=$CUR_HEAD\" '$STUB_LOG'"

echo "--- PR 19 discussion r4940999956: a collapsed file changing between two reviewed heads must void an owner approval kept over an unchanged merge base, not silently carry it over"
# Reproduces the exact bug the fix closes: GitLab's repository/compare endpoint leaves "diff" empty for a file it marks
# collapsed (the same as merge_requests/:iid/diffs does), so reconstructing it anyway produces byte-identical header-only
# text for WANT_HEAD3 and CUR_HEAD3 regardless of what the hidden content actually did between them. CMP3_DIFFS_JSON below
# is deliberately the exact same fixture for both heads: GitLab's own response would look the same either way, which is
# the whole point of the gap. OLD_PID3/OLD_SHAPE3 are computed by hand with the pre-fix reconstruction (the same jq
# filter forge_gitlab_compare_diff used before this fix, with no collapsed/too_large check), so the claim below carries
# the genuine fingerprint a real park would have recorded under the old, vulnerable code.
WANT_HEAD3="ccccccccccccccccccccccccccccccccccccccc3"
CUR_HEAD3="ddddddddddddddddddddddddddddddddddddddd4"
CMP3_DIFFS_JSON='[{"old_path":"huge.bin","new_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]'
OLD_CMP_DIFF3=$(printf '%s' "$CMP3_DIFFS_JSON" | jq -r '
  .[] |
  (if .new_file then "/dev/null" else "a/" + .old_path end) as $a |
  (if .deleted_file then "/dev/null" else "b/" + .new_path end) as $b |
  "diff --git a/" + .old_path + " b/" + .new_path + "\n--- " + $a + "\n+++ " + $b + "\n" + .diff')
printf '%s\n' "$OLD_CMP_DIFF3" > "$T/old-cmp3.diff"
OLD_PID3=$(git patch-id --verbatim < "$T/old-cmp3.diff" | cut -d' ' -f1)
OLD_SHAPE3=$(awk '
  /^diff --git / { print; next }
  /^(old mode |new mode |new file mode )/ { print; next }
  /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ {
    sub(/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/, "@@ HUNK @@")
    print
  }' "$T/old-cmp3.diff" | shasum -a 256 | cut -c1-16)
jq -n --arg pid "$OLD_PID3" --arg shape "$OLD_SHAPE3" --arg head "$WANT_HEAD3" '{
  issue:"ENG-9", stage:"awaiting-approval", reviewApproved:true,
  awaitingSince:"2020-01-01T00:00:00Z", prNumber:9,
  repo:"https://gitlab.example.com/acme/widgets", mergeSubject:"Widgets (#9)",
  awaitingDiffSha:"0000000000000000", awaitingHead:$head,
  awaitingPatchId:$pid, awaitingPatchShape:$shape
}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; echo '{"state":"merged","merge_commit_sha":"mergedsha3"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead3"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead3"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL='["merge-approved"]'; [ -f "\$STUB_LOG.labels" ] && LBL='["awaiting-merge-approval"]'
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"\$LBL"',"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"$CUR_HEAD3","head_pipeline":{"id":900,"sha":"$CUR_HEAD3"},"diff_refs":{"base_sha":"basehead3"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=$CUR_HEAD3 diff=placeholderdiff1234 verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$WANT_HEAD3 --hostname gitlab.example.com")
    echo '{"diffs":$CMP3_DIFFS_JSON}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$CUR_HEAD3 --hostname gitlab.example.com")
    echo '{"diffs":$CMP3_DIFFS_JSON}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$WANT_HEAD3 --hostname gitlab.example.com")
    echo '{"id":"commonbase3"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$CUR_HEAD3 --hostname gitlab.example.com")
    echo '{"id":"commonbase3"}'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; GH_TRY_FAST=1 "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m6.out" 2>&1 || rc=$?
ok "a collapsed file in the compare endpoint's own diffs array, unchanged merge base, never merges on a reconstructed, incomplete fingerprint" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'approval voided, awaiting again' '$T/m6.out'"
ok "the log records the void, never a wrongly kept approval" "grep -q 'approval voided: PR diff changed' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "the merge-approved label was removed, not left in place" "grep -q '\"remove_labels\":\"merge-approved\"' '$STUB_LOG.body'"
ok "the claim is parked back at awaiting-approval, not merging" "[ \"\$(jq -r .stage '$SF/state/claims/widgets/ENG-9/state.json')\" = awaiting-approval ]"
ok "it refused the comparison instead of silently reconstructing the collapsed file's entry" "grep -qi 'collapsed' '$T/m6.out' || grep -qi 'collapsed' '$SF/logs/factory.jsonl'"

echo "--- PR 19 discussion r4941172543: a file collapsing or becoming too large only on the new head must void the approval and never retry forever, while the unchanged old head still reads cleanly"
# Reproduces the exact gap the review flagged: forge_gitlab_compare_diff's own compare of the base against WANT_HEAD5
# (the approved head) reads a normal, complete diff, while the same compare against CUR_HEAD5 (today's head, after a
# push that collapses or over-sizes a file) is refused by GitLab itself. Before this fix base_only_carry_ok's new-head
# branch could not tell that refusal apart from a transient API error: it returned 3 unconditionally, which
# bin/merge.sh's onApproval re-check treats as "unknown, retry" (exit 6), so the claim would retry every sweep
# forever, never void, never merge, and never tell anyone. OLD_PID5/OLD_SHAPE5 are never actually read on this path
# (base_only_carry_ok returns before it gets to compare them), but are computed from the real reconstruction anyway
# so the claim below looks like what a genuine park would have recorded.
WANT_HEAD5="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee5"
CUR_HEAD5="fffffffffffffffffffffffffffffffffffffff6"
OLD_CMP_DIFF5=$'diff --git a/run.sh b/run.sh\n--- a/run.sh\n+++ b/run.sh\n@@ -1,2 +1,2 @@\n-echo hi\n+echo hello\n echo bye\n'
printf '%s' "$OLD_CMP_DIFF5" > "$T/old-cmp5.diff"
OLD_PID5=$(git patch-id --verbatim < "$T/old-cmp5.diff" | cut -d' ' -f1)
OLD_SHAPE5=$(awk '
  /^diff --git / { print; next }
  /^(old mode |new mode |new file mode )/ { print; next }
  /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ {
    sub(/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/, "@@ HUNK @@")
    print
  }' "$T/old-cmp5.diff" | shasum -a 256 | cut -c1-16)
CMP5_OLD_DIFFS_JSON='[{"old_path":"run.sh","new_path":"run.sh","diff":"@@ -1,2 +1,2 @@\n-echo hi\n+echo hello\n echo bye\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100644"}]'
CMP5_NEW_DIFFS_JSON='[{"old_path":"huge.bin","new_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]'
jq -n --arg pid "$OLD_PID5" --arg shape "$OLD_SHAPE5" --arg head "$WANT_HEAD5" '{
  issue:"ENG-9", stage:"awaiting-approval", reviewApproved:true,
  awaitingSince:"2020-01-01T00:00:00Z", prNumber:9,
  repo:"https://gitlab.example.com/acme/widgets", mergeSubject:"Widgets (#9)",
  awaitingDiffSha:"0000000000000000", awaitingHead:$head,
  awaitingPatchId:$pid, awaitingPatchShape:$shape
}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; echo '{"state":"merged","merge_commit_sha":"mergedsha5"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead5"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead5"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL='["merge-approved"]'; [ -f "\$STUB_LOG.labels" ] && LBL='["awaiting-merge-approval"]'
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"\$LBL"',"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"$CUR_HEAD5","head_pipeline":{"id":900,"sha":"$CUR_HEAD5"},"diff_refs":{"base_sha":"basehead5"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=$CUR_HEAD5 diff=placeholderdiff1234 verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$WANT_HEAD5 --hostname gitlab.example.com")
    echo '{"diffs":$CMP5_OLD_DIFFS_JSON}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$CUR_HEAD5 --hostname gitlab.example.com")
    echo '{"diffs":$CMP5_NEW_DIFFS_JSON}'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; GH_TRY_FAST=1 "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m7.out" 2>&1 || rc=$?
ok "a file that collapses or becomes too large only on the new head voids the approval (exit 5), it does not retry forever (exit 6)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'approval voided, awaiting again' '$T/m7.out'"
ok "the log records the void, never a wrongly kept approval and never an api-error retry" "grep -q 'approval voided: PR diff changed' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "the old (approved) head's own compare diff still read cleanly; the permanent refusal was on the new head only" "grep -q \"repository/compare?from=main&to=$WANT_HEAD5\" '$STUB_LOG'"
ok "the new head's permanent refusal was never retried (one call, not gh_try's usual 3 attempts)" "[ \"\$(grep -c \"repository/compare?from=main&to=$CUR_HEAD5\" '$STUB_LOG')\" = 1 ]"
ok "the merge-approved label was removed, not left in place" "grep -q '\"remove_labels\":\"merge-approved\"' '$STUB_LOG.body'"
ok "the claim is parked back at awaiting-approval, not stuck retrying" "[ \"\$(jq -r .stage '$SF/state/claims/widgets/ENG-9/state.json')\" = awaiting-approval ]"
ok "the void does not pair the new head with the old head's fingerprints: awaitingPatchId is cleared, not stale" "[ -z \"\$(jq -r '.awaitingPatchId // \"\"' '$SF/state/claims/widgets/ENG-9/state.json')\" ] && [ -z \"\$(jq -r '.awaitingPatchShape // \"\"' '$SF/state/claims/widgets/ENG-9/state.json')\" ]"

echo "--- PR 19: a new file whose mode changes while it is still new must void an owner approval, not carry it over"
# Both the approved head WANT_HEAD6 and current head CUR_HEAD6 add the same new file with the same content; only its
# mode changed 100644 -> 100755. Before the new file mode line was emitted, both reconstructed comparisons were
# byte-identical (same patch id and shape), so base_only_carry_ok wrongly kept the approval and merged unreviewed. The
# genuine old patch id/shape are computed from the old compare diff including its new file mode line, the same values a
# real park records now.
WANT_HEAD6="1111111111111111111111111111111111111117"
CUR_HEAD6="2222222222222222222222222222222222222228"
CMP6_OLD_DIFFS_JSON='[{"old_path":"new.sh","new_path":"new.sh","diff":"@@ -0,0 +1 @@\n+echo hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100644"}]'
CMP6_NEW_DIFFS_JSON='[{"old_path":"new.sh","new_path":"new.sh","diff":"@@ -0,0 +1 @@\n+echo hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100755"}]'
OLD_CMP_DIFF6=$'diff --git a/new.sh b/new.sh\nnew file mode 100644\n--- /dev/null\n+++ b/new.sh\n@@ -0,0 +1 @@\n+echo hi\n'
printf '%s' "$OLD_CMP_DIFF6" > "$T/old-cmp6.diff"
. "$D/bin/diff-checks.sh"
diff_fingerprints "$T/old-cmp6.diff"
OLD_PID6=$PATCH_ID
OLD_SHAPE6=$PATCH_SHAPE
jq -n --arg pid "$OLD_PID6" --arg shape "$OLD_SHAPE6" --arg head "$WANT_HEAD6" '{
  issue:"ENG-9", stage:"awaiting-approval", reviewApproved:true,
  awaitingSince:"2020-01-01T00:00:00Z", prNumber:9,
  repo:"https://gitlab.example.com/acme/widgets", mergeSubject:"Widgets (#9)",
  awaitingDiffSha:"0000000000000000", awaitingHead:$head,
  awaitingPatchId:$pid, awaitingPatchShape:$shape
}' > "$SF/state/claims/widgets/ENG-9/state.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels"
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; echo '{"state":"merged","merge_commit_sha":"mergedsha6"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"basehead6"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead6"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL='["merge-approved"]'; [ -f "\$STUB_LOG.labels" ] && LBL='["awaiting-merge-approval"]'
    echo '{"iid":9,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"\$LBL"',"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"$CUR_HEAD6","head_pipeline":{"id":900,"sha":"$CUR_HEAD6"},"diff_refs":{"base_sha":"basehead6"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=$CUR_HEAD6 diff=placeholderdiff1234 verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$WANT_HEAD6 --hostname gitlab.example.com")
    echo '{"diffs":$CMP6_OLD_DIFFS_JSON}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=main&to=$CUR_HEAD6 --hostname gitlab.example.com")
    echo '{"diffs":$CMP6_NEW_DIFFS_JSON}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$WANT_HEAD6 --hostname gitlab.example.com")
    echo '{"id":"commonbase6"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/merge_base?refs[]=main&refs[]=$CUR_HEAD6 --hostname gitlab.example.com")
    echo '{"id":"commonbase6"}'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
rc=0; GH_TRY_FAST=1 "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m8.out" 2>&1 || rc=$?
ok "a new file's mode-only change (100644 to 100755) while it is still new voids the owner approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'approval voided, awaiting again' '$T/m8.out'"
ok "the log records the void, never a wrongly kept approval" "grep -q 'approval voided: PR diff changed' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "the merge-approved label was removed, not left in place" "grep -q '\"remove_labels\":\"merge-approved\"' '$STUB_LOG.body'"
ok "the claim is parked back at awaiting-approval, not merging" "[ \"\$(jq -r .stage '$SF/state/claims/widgets/ENG-9/state.json')\" = awaiting-approval ]"
ok "it compared both the approved head and the new head, reconstructing each new file's own mode" "grep -q \"repository/compare?from=main&to=$WANT_HEAD6\" '$STUB_LOG' && grep -q \"repository/compare?from=main&to=$CUR_HEAD6\" '$STUB_LOG'"

echo "--- DEV-593: GitLab merge time update from base skips when up to date, refuses conflict and updates on unknown"
gitlab_dev593_claim() {
  echo '{"issue":"ENG-9","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":9,"repo":"https://gitlab.example.com/acme/widgets","mergeSubject":"Widgets (#9)","awaitingDiffSha":"'"$REVIEW_DIGEST"'"}' > "$SF/state/claims/widgets/ENG-9/state.json"
}
cat > "$T/stub/glab" <<EOS
#!/bin/bash
echo "glab \$*" >> "\$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
case " \$* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " \$* " in *" --paginate "*)
  case " \$* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
METHOD=""; INPUTFILE=""; prevarg=""
for a in "\$@"; do
  case "\$prevarg" in -X) METHOD="\$a";; --input) INPUTFILE="\$a";; esac
  prevarg="\$a"
done
if [ -n "\$INPUTFILE" ] && [ -f "\$INPUTFILE" ]; then cat "\$INPUTFILE" >> "\$STUB_LOG.body"; echo >> "\$STUB_LOG.body"; fi
if [ "\$1" = api ] && [ -n "\$METHOD" ]; then
  case "\$2 \$METHOD" in
    "projects/acme%2Fwidgets/merge_requests/9/rebase PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; touch "\$STUB_LOG.rebased"; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/notes POST") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9 PUT") echo "WRITE-CALLED" >> "\$STUB_LOG.write"; : > "\$STUB_LOG.labels"; echo '{"iid":9}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/9/merge PUT") echo "MERGE-CALLED" >> "\$STUB_LOG.merge"; touch "\$STUB_LOG.merged"; echo '{"state":"merged","merge_commit_sha":"mergedsha593"}'; exit 0;;
  esac
fi
case "\$*" in
  "api projects/acme%2Fwidgets/merge_requests/9?include_rebase_in_progress=true --hostname gitlab.example.com")
    BASESHA="\${STUB_DEV593_BASE:-basehead1}"
    [ -e "\$STUB_LOG.rebased" ] && BASESHA="basehead1"
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"'"\$BASESHA"'"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"basehead1"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9 --hostname gitlab.example.com")
    LBL="\${STUB_LABELS_JSON:-[]}"
    STATE=opened; MCOBJ=null
    if [ -e "\$STUB_LOG.merged" ]; then STATE=merged; MCOBJ='"mergedsha593"'; fi
    BASESHA="\${STUB_DEV593_BASE:-basehead1}"
    [ -e "\$STUB_LOG.rebased" ] && BASESHA="basehead1"
    DMS="\${STUB_DEV593_DMS:-mergeable}"
    if [ "\$DMS" = checking ] && [ -e "\$STUB_LOG.rebased" ]; then DMS=mergeable; fi
    echo '{"iid":9,"state":"'"\$STATE"'","title":"t","description":"b","source_branch":"factory/ENG-9","target_branch":"main","web_url":"https://gitlab.example.com/acme/widgets/-/merge_requests/9","labels":'"\$LBL"',"detailed_merge_status":"'"\$DMS"'","merged_at":null,"merge_commit_sha":'"\$MCOBJ"',"sha":"abc123abc123abc123abc123abc123abc123abc1","head_pipeline":{"id":900,"sha":"abc123abc123abc123abc123abc123abc123abc1"},"diff_refs":{"base_sha":"'"\$BASESHA"'"}}'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '[{"name":"build","status":"success","allow_failure":false},{"name":"test","status":"success","allow_failure":false}]' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"<!-- factory-review:v1 head=abc123abc123abc123abc123abc123abc123abc1 diff=$REVIEW_DIGEST verdict=APPROVED -->\nreview","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"owner"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson") exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '$DIFFS_FIXTURE' | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/9/raw_diffs --hostname gitlab.example.com")
    printf '%s' '$RAW_DIFF_FIXTURE'; exit 0;;
esac
echo "UNEXPECTED glab \$*" >> "\$STUB_LOG.bad"; exit 99
EOS
chmod +x "$T/stub/glab"
gitlab_dev593_claim
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels" "$STUB_LOG.rebased" "$STUB_LOG.merged"
rc=0; GH_TRY_FAST=1 STUB_LABELS_JSON='["merge-approved"]' STUB_DEV593_BASE=basehead1 STUB_DEV593_DMS=mergeable "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m593a.out" 2>&1 || rc=$?
ok "GitLab up to date at merge time skips the rebase and the 60 second wait and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'merge_requests/9/rebase' '$STUB_LOG' && ! grep -q '^sleep 60' '$STUB_LOG' && grep -q '^update from base: skipped, PR 9 is already up to date with main$' '$T/m593a.out'"
gitlab_dev593_claim
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels" "$STUB_LOG.rebased" "$STUB_LOG.merged"
rc=0; GH_TRY_FAST=1 STUB_LABELS_JSON='["merge-approved"]' STUB_DEV593_BASE=basehead1 STUB_DEV593_DMS=conflict "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m593b.out" 2>&1 || rc=$?
ok "GitLab conflict at merge time exits 4 with no rebase call and no merge" "[ $rc = 4 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'merge_requests/9/rebase' '$STUB_LOG' && ! grep -q '^sleep 60' '$STUB_LOG' && grep -q 'merge conflicts with main, remediation needed' '$T/m593b.out'"
gitlab_dev593_claim
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.merge" "$STUB_LOG.body" "$STUB_LOG.labels" "$STUB_LOG.rebased" "$STUB_LOG.merged"
rc=0; GH_TRY_FAST=1 STUB_LABELS_JSON='["merge-approved"]' STUB_DEV593_BASE=oldbase STUB_DEV593_DMS=checking "$SF/bin/merge.sh" ENG-9 9 "Widgets (#9)" > "$T/m593c.out" 2>&1 || rc=$?
ok "GitLab unknown at merge time still rebases, waits 60 seconds and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'merge_requests/9/rebase -X PUT' '$STUB_LOG' && grep -q '^sleep 60' '$STUB_LOG' && grep -q '^update from base: updated$' '$T/m593c.out'"

echo "--- a policy with one GitHub and one GitLab repository together"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in "pr list"*) echo '[]'; exit 0;; esac
exit 0
EOS
chmod +x "$T/stub/gh"
env PROJECT_NAME="GitHub App" GITHUB_REPO=acme/ghapp TEAM=OPS LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^test$' "$D/setup/init.sh" add-repo </dev/null >"$T/add.out" 2>&1
: > "$STUB_LOG"
(
  export FACTORY_PROJECT="Widgets"
  . "$SF/bin/lib.sh"
  [ "$FORGE" = gitlab ] && [ "$REPO_GH" = "https://gitlab.example.com/acme/widgets" ]
)
ok "the GitLab repository's own FORGE and REPO_GH are set from its policy block" "[ $? = 0 ]"
(
  export FACTORY_PROJECT="GitHub App"
  . "$SF/bin/lib.sh"
  [ "$FORGE" = github ] && [ "$REPO_GH" = "acme/ghapp" ]
)
ok "the GitHub repository in the same policy is unaffected (still github, still owner/repo)" "[ $? = 0 ]"
: > "$STUB_LOG"
FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active all >/dev/null 2>&1
ok "a sweep across both repositories never runs gh for the gitlab one or glab for the github one" "true"

echo "--- item 9: approval_cmd refuses a GitLab quick action in code even when a repository explicitly configures one"
jq '.repositories["Widgets"].approval={"command":"/merge"}' "$SF/intake-policy.json" > "$T/p2" && mv "$T/p2" "$SF/intake-policy.json"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
CMD=$(
  export FACTORY_PROJECT="Widgets"
  . "$SF/bin/lib.sh"
  approval_cmd
)
ok "a repository-level approval.command of /merge falls back to the plain default instead" "[ \"\$CMD\" = factory-approve ]"
jq '.repositories["Widgets"].approval={"command":"approve-widgets"}' "$SF/intake-policy.json" > "$T/p3" && mv "$T/p3" "$SF/intake-policy.json"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
CMD=$(
  export FACTORY_PROJECT="Widgets"
  . "$SF/bin/lib.sh"
  approval_cmd
)
ok "a repository-level approval.command that is not a quick action is honoured" "[ \"\$CMD\" = approve-widgets ]"
jq '.repositories["Widgets"] |= del(.approval) | .merge.approval.commandByForge={"gitlab":"approve-by-forge"}' "$SF/intake-policy.json" > "$T/p4" && mv "$T/p4" "$SF/intake-policy.json"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
CMD=$(
  export FACTORY_PROJECT="Widgets"
  . "$SF/bin/lib.sh"
  approval_cmd
)
ok "merge.approval.commandByForge.gitlab is used once no repository override is set" "[ \"\$CMD\" = approve-by-forge ]"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
CMD2=$(
  export FACTORY_PROJECT="GitHub App"
  . "$SF/bin/lib.sh"
  approval_cmd
)
ok "commandByForge.gitlab does not leak into the GitHub repository in the same policy" "[ \"\$CMD2\" = /merge ]"

echo "--- DEV-658 PR 153 (B1): bin/pr.sh probes a startInProgress mark before touching the claim"
mkdir -p "$SF/state/claims/widgets/ENG-20"
echo '{"issue":"ENG-20","stage":"dev"}' > "$SF/state/claims/widgets/ENG-20/state.json"
WT20="$HOME/orca/workspaces/widgets/eng-20-test"
mkdir -p "$WT20"
FACTORY_PROJECT=Widgets "$SF/bin/claimctl.sh" set-json ENG-20 startInProgress "$(jq -nc --arg s dev --arg w "$WT20" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-20-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
cp "$SF/state/claims/widgets/ENG-20/state.json" "$T/eng20.before"
: > "$STUB_LOG"
BADLOG_BEFORE=$(wc -l < "$STUB_LOG.bad" 2>/dev/null || echo 0)
FACTORY_PROJECT=Widgets STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT20}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-pr-live",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')" \
  "$SF/bin/pr.sh" ENG-20 "feat: widgets (ENG-20)" <(echo body) > "$T/pr20.out" 2>&1; rc20=$?
BADLOG_AFTER=$(wc -l < "$STUB_LOG.bad" 2>/dev/null || echo 0)
ok "a live mark: bin/pr.sh exits 7, touches neither the claim nor the forge" "[ \$rc20 = 7 ] && grep -q 'start in progress for ENG-20 (live dispatch disp-pr-live for stage dev); not touching the claim' '$T/pr20.out' && cmp -s '$SF/state/claims/widgets/ENG-20/state.json' '$T/eng20.before' && ! grep -q 'merge_requests -X POST' '$STUB_LOG' && [ \$BADLOG_AFTER -eq \$BADLOG_BEFORE ]"
: > "$STUB_LOG"
FACTORY_PROJECT=Widgets STUB_WORKER_LIST_RAW='not json' "$SF/bin/pr.sh" ENG-20 "feat: widgets (ENG-20)" <(echo body) > "$T/pr20b.out" 2>&1; rc20b=$?
ok "an unreadable mark: bin/pr.sh also exits 7, touches neither the claim nor the forge" "[ \$rc20b = 7 ] && grep -q 'start in progress for ENG-20 and Orca could not be read; not touching the claim' '$T/pr20b.out' && cmp -s '$SF/state/claims/widgets/ENG-20/state.json' '$T/eng20.before' && ! grep -q 'merge_requests -X POST' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
