#!/bin/bash
# tests/merge-batch-suite.sh [REPO_DIR]
# Stubbed suite for bin/merge-batch.sh and the batch merge acceptance criteria: three ready pull requests merge with one
# check wait, a failing batch falls back to single merges, conflicts are left out, main or head changes discard the batch,
# unapproved or failing candidates never enter, interruption and cleanup leave no branch or lock, switch off/GitLab/single/
# strict/unknown exit 8 unchanged, tree mismatch exits 2, ordering and maxSize cap, and a bad maxSize falls back to 5.
# Uses stub gh and orca in a fake HOME and never touches the real tools or network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-batch-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/ctrl"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export STUB_LOG="$T/calls" STUB_CTRL="$T/ctrl"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

BASE_TIP="a000000000000000000000000000000000000001"
BUILD_TIP="b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1"
MERGED_TIP="c000000000000000000000000000000000000001"
export STUB_BASE_TIP="$BASE_TIP" STUB_BUILD_TIP="$BUILD_TIP" STUB_MERGED_TIP="$MERGED_TIP"

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; FIELDS=""; prev=""; fields_next=0
for a in "$@"; do
  if [ "$prev" = "--jq" ]; then JQEXPR="$a"; fi
  if [ "$fields_next" = 1 ]; then FIELDS="$a"; fields_next=0; fi
  if [ "$a" = "--json" ]; then fields_next=1; fi
  prev="$a"
done
cpath() { # name
  printf '%s/%s\n' "$STUB_CTRL" "$1"
}
safe() { printf '%s' "$1" | tr '/' '_'; }
case "$*" in
  "api repos/acme/test-app/rules/branches/"*)
    [ -f "$(cpath rules-fail)" ] && { echo "gh: HTTP 500" >&2; exit 1; }
    if [ -f "$(cpath rules.json)" ]; then cat "$(cpath rules.json)"; else echo '[]'; fi
    exit 0;;
  "api repos/acme/test-app/branches/"*"/protection")
    [ -f "$(cpath protection-fail)" ] && { echo "gh: HTTP 500" >&2; exit 1; }
    if [ -f "$(cpath protection.json)" ]; then cat "$(cpath protection.json)"; else echo "gh: Branch not protected (HTTP 404)" >&2; exit 1; fi
    exit 0;;
  "api -X POST repos/acme/test-app/git/refs "*)
    ref=""; sha=""
    shift 4
    while [ $# -gt 0 ]; do
      case "$1" in
        ref=*) ref=${1#ref=};;
        sha=*) sha=${1#sha=};;
      esac
      shift
    done
    branch=${ref#refs/heads/}
    printf '%s' "$sha" > "$(cpath "branch-$(safe "$branch")")"
    echo "create $branch $sha" >> "$STUB_LOG.refs"
    echo '{"ref":"'"$ref"'","object":{"sha":"'"$sha"'"}}'
    exit 0;;
  "api -X DELETE repos/acme/test-app/git/refs/heads/"*)
    branch=${4#repos/acme/test-app/git/refs/heads/}
    rm -f "$(cpath "branch-$(safe "$branch")")"
    echo "delete $branch" >> "$STUB_LOG.refs"
    exit 0;;
  "api -X POST repos/acme/test-app/merges "*)
    base=""; head=""
    shift 4
    while [ $# -gt 0 ]; do
      case "$1" in
        base=*) base=${1#base=};;
        head=*) head=${1#head=};;
      esac
      shift
    done
    if [ -f "$(cpath conflict-head)" ] && [ "$(cat "$(cpath conflict-head)")" = "$head" ]; then
      echo "gh: Merge conflict (HTTP 409)" >&2
      exit 1
    fi
    printf '%s' "$STUB_BUILD_TIP" > "$(cpath "branch-$(safe "$base")")"
    echo "merge-into $base $head" >> "$STUB_LOG.mi"
    echo '{"sha":"'"$STUB_BUILD_TIP"'"}'
    exit 0;;
  "api repos/acme/test-app/commits/"*"/check-runs?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/commits/}; sha=${rest%%/check-runs*}
    if [ -f "$(cpath "checks-$sha.json")" ]; then
      raw=$(cat "$(cpath "checks-$sha.json")")
    else
      raw='{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}'
    fi
    if [ -f "$(cpath hook-after-checks)" ]; then
      mv "$(cpath hook-after-checks)" "$(cpath hook-after-checks.ran)"
      bash "$(cpath hook-after-checks.ran)" >/dev/null 2>&1 || true
    fi
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0;;
  "api repos/acme/test-app/commits/"*"/status")
    rest=${2#repos/acme/test-app/commits/}; sha=${rest%/status}
    st="${STUB_COMMIT_STATUS:-success}"
    [ -f "$(cpath status-$sha)" ] && st=$(cat "$(cpath status-$sha)")
    printf '{"state":"%s","statuses":[{"context":"tests macOS","state":"%s"}]}\n' "$st" "$st"
    exit 0;;
  "api repos/acme/test-app/commits/"*" --jq .commit.tree.sha")
    sha=${2#repos/acme/test-app/commits/}
    if [ -f "$(cpath "tree-$(safe "$sha")")" ]; then
      cat "$(cpath "tree-$(safe "$sha")")"
    elif [ -f "$(cpath merged-flag)" ] && [ "$sha" = "$(cat "$(cpath main-tip)")" ]; then
      echo "${STUB_MAIN_TREE:-tree-ok}"
    else
      echo "${STUB_BATCH_TREE:-tree-ok}"
    fi
    exit 0;;
  "api repos/acme/test-app/branches/"*" --jq .commit.sha")
    branch=${2#repos/acme/test-app/branches/}
    if [ "$branch" = main ]; then
      if [ -f "$(cpath main-tip)" ]; then cat "$(cpath main-tip)"; else echo "$STUB_BASE_TIP"; fi
    elif [ -f "$(cpath "branch-$(safe "$branch")")" ]; then
      cat "$(cpath "branch-$(safe "$branch")")"
    else
      echo "$STUB_BASE_TIP"
    fi
    exit 0;;
  "api repos/acme/test-app/issues/"*"/events --paginate --jq "*)
    num=${2#repos/acme/test-app/issues/}; num=${num%%/events*}
    if [ -f "$(cpath "events-$num.json")" ]; then
      jq -c "$JQEXPR" "$(cpath "events-$num.json")"
    fi
    exit 0;;
  "api repos/acme/test-app/pulls/"*"/reviews --paginate --jq "*)
    num=${2#repos/acme/test-app/pulls/}; num=${num%%/reviews*}
    f="$(cpath "reviews-$num.json")"
    [ -f "$f" ] || f="$(cpath reviews-default.json)"
    [ -f "$f" ] || exit 0
    jq -c "$JQEXPR" "$f"
    exit 0;;
  "api repos/acme/test-app/issues/"*"/comments --paginate --jq "*)
    num=${2#repos/acme/test-app/issues/}; num=${num%%/comments*}
    head=$(cat "$(cpath "pr-$num.head")" 2>/dev/null)
    hash=$(shasum -a 256 < "$(cpath "pr-$num.diff")" | cut -c1-16)
    verdict=$(cat "$(cpath "pr-$num.verdict")" 2>/dev/null || echo APPROVED)
    body="<!-- factory-review:v1 head=$head diff=$hash verdict=$verdict -->
Review recorded for $head. Authored by AI"
    if [ -f "$(cpath "pr-$num.noreview")" ]; then
      arr='[]'
    else
      arr=$(jq -cn --arg body "$body" '[{id:1,user:{login:"owner",type:"User"},body:$body,created_at:"2026-01-01T00:00:00Z"}]')
    fi
    printf '%s' "$arr" | jq -c "$JQEXPR"
    exit 0;;
  "api graphql "*)
    num=$(printf '%s' "$*" | sed -n 's/.*pullRequest(number:\([0-9][0-9]*\)).*/\1/p')
    if [ -n "$num" ] && [ -f "$(cpath "fail-graphql-$num")" ]; then echo "gh: HTTP 500" >&2; exit 1; fi
    if [ -n "$num" ] && [ -f "$(cpath "unresolved-$num")" ]; then cat "$(cpath "unresolved-$num")"
    elif [ -f "$(cpath unresolved)" ]; then cat "$(cpath unresolved)"
    else echo 0; fi
    exit 0;;
  "api user"*)
    echo factory-bot; exit 0;;
  "pr diff "*)
    num=$3
    cat "$(cpath "pr-$num.diff")"
    exit 0;;
  "pr view "*)
    num=$3
    head=$(cat "$(cpath "pr-$num.head")" 2>/dev/null || echo "$STUB_BASE_TIP")
    st=$(cat "$(cpath "pr-$num.state")" 2>/dev/null || echo open)
    st=$(printf '%s' "$st" | tr 'a-z' 'A-Z')
    labels=$(cat "$(cpath "pr-$num.labels")" 2>/dev/null || echo '["merge-approved"]')
    mergeable=$(cat "$(cpath "pr-$num.mergeable")" 2>/dev/null || echo clean)
    if [ "$mergeable" = conflict ]; then MSS=DIRTY; else MSS=CLEAN; fi
    checks=$(cat "$(cpath "pr-$num.checks")" 2>/dev/null || echo '[{"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]')
    labels_obj=$(printf '%s' "$labels" | jq -c '[.[] | {name:.}]')
    merge_obj='null'
    if [ "$st" = MERGED ]; then
      msha=$(cat "$(cpath "pr-$num.merge-sha")" 2>/dev/null || echo "d00000000000000000000000000000000000000$num")
      merge_obj='{"oid":"'"$msha"'"}'
    fi
    raw=$(jq -cn --argjson num "$num" --arg st "$st" --arg head "$head" --argjson labels "$labels_obj" --arg mss "$MSS" --argjson checks "$checks" --argjson mc "$merge_obj" \
      '{number:$num,state:$st,title:"t",body:"",headRefName:"factory/feature",headRefOid:$head,baseRefName:"main",labels:$labels,mergeStateStatus:$mss,mergeable:"MERGEABLE",mergedAt:null,createdAt:"2026-01-01T00:00:00Z",mergeCommit:$mc,files:[],statusCheckRollup:$checks}')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0;;
  "pr merge "*)
    echo "$*" >> "$STUB_LOG.merges"
    num=$3
    if [ -f "$(cpath "refuse-merge-$num")" ]; then
      echo "gh: pull request merge refused" >&2; exit 1
    fi
    printf 'merged' > "$(cpath "pr-$num.state")"
    printf 'd%039d' "$num" > "$(cpath "pr-$num.merge-sha")"
    touch "$(cpath merged-flag)"
    printf '%s' "$STUB_MERGED_TIP" > "$(cpath main-tip)"
    echo "Merged pull request #$num"
    exit 0;;
  "pr edit "*|"pr comment "*|"label create "*|"label list "*)
    exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"
exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    key=$3
    if [ -f "$STUB_CTRL/linear-$key.labels" ]; then labels=$(cat "$STUB_CTRL/linear-$key.labels"); else labels='[]'; fi
    jq -nc --arg k "$key" --argjson l "$labels" '{result:{issue:{identifier:$k,title:"Test",state:{name:"In Progress"},labels:($l|map({name:.})),description:"Test"}}}'
    exit 0;;
  "linear comment"*) echo "commented"; exit 0;;
  "linear status"*) echo "Set $3 to ${5:-Done}"; exit 0;;
esac
exit 0
EOS
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
echo "sleep $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$T/stub/"*

git init -q -b main "$T/co"
git -C "$T/co" config user.email test@example.com
git -C "$T/co" config user.name Test
printf 'base\n' > "$T/co/README.md"
git -C "$T/co" add -A
git -C "$T/co" commit -qm initial
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)$' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 2; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | .merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true | .repositories["Test App"].preMergeStatus=""' "$P" > "$T/p" && mv "$T/p" "$P"
cp "$P" "$T/policy.base"
cat > "$SF/bin/finish.sh" <<'EOS'
#!/bin/bash
echo "finish $1 $2" >> "$STUB_LOG.finish"
exit 0
EOS
cat > "$SF/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "single $1 $2 $3" >> "$STUB_LOG.single"
exit 0
EOS
chmod +x "$SF/bin/finish.sh" "$SF/bin/merge.sh"

reset_all() {
  rm -rf "$STUB_CTRL"; mkdir -p "$STUB_CTRL"
  rm -f "$STUB_LOG" "$STUB_LOG.merges" "$STUB_LOG.finish" "$STUB_LOG.single" "$STUB_LOG.refs" "$STUB_LOG.mi" "$STUB_LOG.bad"
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app"
  find "$SF/state/locks" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  find "$SF/state/merge-queue" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  cp "$T/policy.base" "$P"
  printf '%s' "$BASE_TIP" > "$STUB_CTRL/main-tip"
  : > "$T/candidates"
}
# add_claim KEY PR HEAD SINCE [LABEL_AT]
add_claim() {
  local key=$1 pr=$2 head=$3 since=$4 label_at=${5:-} hash
  mkdir -p "$SF/state/claims/test-app/$key"
  printf 'diff --git a/%s b/%s\n+change %s\n' "$key" "$key" "$key" > "$STUB_CTRL/pr-$pr.diff"
  hash=$(shasum -a 256 < "$STUB_CTRL/pr-$pr.diff" | cut -c1-16)
  jq -n --arg k "$key" --arg repo acme/test-app --argjson pr "$pr" --arg since "$since" --arg diff "$hash" --arg head "$head" --arg pid "pid$pr" --arg shape "shape$pr" \
    '{issue:$k,repo:$repo,stage:"merge-queue",prNumber:$pr,reviewApproved:true,awaitingSince:$since,awaitingDiffSha:$diff,awaitingPatchId:$pid,awaitingPatchShape:$shape,awaitingHead:$head}' > "$SF/state/claims/test-app/$key/state.json"
  printf '%s' "$head" > "$STUB_CTRL/pr-$pr.head"
  printf 'open' > "$STUB_CTRL/pr-$pr.state"
  printf '["merge-approved"]' > "$STUB_CTRL/pr-$pr.labels"
  printf 'clean' > "$STUB_CTRL/pr-$pr.mergeable"
  if [ -n "$label_at" ]; then
    printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"%s"}]\n' "$label_at" > "$STUB_CTRL/events-$pr.json"
  fi
}
cand() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$T/candidates"; }
run_mb() { # [env assignments...]
  local rc=0
  env GH_TRY_FAST=1 "$@" "$SF/bin/merge-batch.sh" < "$T/candidates" > "$T/out" 2>&1 || rc=$?
  echo "$rc"
}
# wait_for_lines FILE N: wait up to 5s for N lines
wait_for_lines() {
  local f=$1 n=$2 i=0 c=0
  while [ $i -lt 600 ]; do
    if [ -f "$f" ]; then c=$(wc -l < "$f" | tr -d ' '); [ "$c" -ge "$n" ] && return 0; fi
    /bin/sleep 0.05; i=$((i+1))
  done
  return 1
}
locks_free() {
  [ -z "$(find "$SF/state/locks" -mindepth 1 -maxdepth 1 2>/dev/null)" ] && [ -z "$(find "$SF/state/merge-queue" -mindepth 1 -name '*.json' 2>/dev/null)" ]
}
refs_cleaned() {
  local created deleted
  created=$(grep -c '^create ' "$STUB_LOG.refs" 2>/dev/null || echo 0)
  deleted=$(grep -c '^delete ' "$STUB_LOG.refs" 2>/dev/null || echo 0)
  [ "$created" -ge 2 ] && [ "$created" = "$deleted" ] && grep -q '^create factory/batch-build/' "$STUB_LOG.refs" && grep -q '^create factory/batch/' "$STUB_LOG.refs" && grep -q '^delete factory/batch-build/' "$STUB_LOG.refs" && grep -q '^delete factory/batch/' "$STUB_LOG.refs"
}
H1=1000000000000000000000000000000000000001
H2=2000000000000000000000000000000000000002
H3=3000000000000000000000000000000000000003

echo "--- three ready pull requests: one check wait, three pinned squash merges, three finished tickets"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
rc=$(run_mb); ok "three ready pull requests merge in a batch with exit 0" "[ $rc = 0 ]"
ok "exactly one check wait on the batch commit sha" "[ \$(grep -c 'api repos/acme/test-app/commits/$BUILD_TIP/check-runs' '$STUB_LOG') = 1 ]"
ok "exactly one test branch and one build branch are created" "[ \$(grep -c '^create factory/batch/' '$STUB_LOG.refs') = 1 ] && [ \$(grep -c '^create factory/batch-build/' '$STUB_LOG.refs') = 1 ]"
ok "test branch is created at the finished build tip" "grep -q \"^create factory/batch/test-app-[0-9]* $BUILD_TIP\\$\" '$STUB_LOG.refs'"
ok "three squash merges are called, each pinned to its verified head" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && grep -q -- '--match-head-commit $H1' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H2' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H3' '$STUB_LOG.merges'"
ok "merge order follows approval time oldest first" "[ \"\$(awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ')\" = '5 6 7 ' ]"
ok "all three tickets are finished" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish' && grep -q '^finish ENG-3 7$' '$STUB_LOG.finish'"
ok "both temporary branches are deleted" "refs_cleaned"
ok "no claim, pr or merge-queue lock or queue entry remains" "locks_free"
ok "no single-path fallback ran on success" "[ ! -e '$STUB_LOG.single' ]"

echo "--- a failing batch merges nothing, deletes both refs and relaunches the single path for all three"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_mb); ok "failing batch exits 9" "[ $rc = 9 ]"
ok "no pull request merge call is made" "[ ! -s '$STUB_LOG.merges' ]"
ok "both temporary branches are deleted" "refs_cleaned"
ok "the failing check name is logged" "grep -q 'build=fail' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "three single-path merge relaunches are started" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single'"
ok "no lock or queue entry remains after the failed batch" "locks_free"

echo "--- a conflicting pull request is left out and the rest of the batch continues"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); ok "batch with a conflicting candidate still exits 0" "[ $rc = 0 ]"
ok "the conflicting pull request is not merged while the other two are" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
ok "only the two merged tickets are finished" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && ! grep -q 'ENG-2' '$STUB_LOG.finish'"
ok "the conflicting pull request is logged as left out" "grep -q 'PR 6 conflicts, left out' '$T/out'"
ok "branches, locks and queue entries are cleaned up" "refs_cleaned && locks_free"
ok "the conflicted candidate claim lock is released for the single path" "! find '$SF/state/locks' -mindepth 1 -maxdepth 1 -name '*ENG-2*' | grep -q ."

echo "--- a base tip change after the checks pass discards the batch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' 'e000000000000000000000000000000000000001' > "$STUB_CTRL/main-tip"
EOF
rc=$(run_mb); ok "base tip movement discards the batch with exit 9" "[ $rc = 9 ]"
ok "nothing merges after the base tip moved" "[ ! -s '$STUB_LOG.merges' ]"
ok "both temporary branches are deleted after discard" "refs_cleaned"
ok "the discard reason names the base branch move" "grep -q 'batch discarded.*main moved' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "the single path starts for all three after discard" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"
ok "no lock or queue entry remains after discard" "locks_free"

echo "--- a batched pull request head change after the checks pass discards the batch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' 'f000000000000000000000000000000000000006' > "$STUB_CTRL/pr-6.head"
EOF
rc=$(run_mb); ok "head movement discards the batch with exit 9" "[ $rc = 9 ]"
ok "nothing merges after a head moved" "[ ! -s '$STUB_LOG.merges' ]"
ok "branches are deleted after the head move discard" "refs_cleaned"
ok "the discard reason names PR 6's head move" "grep -q 'batch discarded.*PR 6 head moved' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "the single path starts for all three after a head move" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"
ok "no lock or queue entry remains after the head move discard" "locks_free"

echo "--- a candidate without approval, review, passing checks, clean threads, no changes requested or no blocking label never enters"
exclude_case() { # NAME SETUP_FN
  local name=$1 setup=$2 rc
  reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
  $setup
  rc=$(run_mb)
  ok "$name: batch still exits 0 with the two valid candidates" "[ $rc = 0 ]"
  ok "$name: the excluded candidate is never merged" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
  ok "$name: the excluded candidate is not finished by the batch" "! grep -q 'ENG-2' '$STUB_LOG.finish'"
  ok "$name: the excluded candidate's locks are released and refs cleaned" "refs_cleaned && locks_free"
  ok "$name: the drop reason is logged" "grep -q 'drop ENG-2 PR 6' '$T/out'"
}
no_approval() { printf '[]' > "$STUB_CTRL/pr-6.labels"; }
no_review() { jq '.reviewApproved=false' "$SF/state/claims/test-app/ENG-2/state.json" > "$T/s" && mv "$T/s" "$SF/state/claims/test-app/ENG-2/state.json"; }
red_check() { printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"; }
open_thread() { echo 1 > "$STUB_CTRL/unresolved-6"; }
changes_requested() { printf '[{"id":1,"user":{"login":"alice","type":"User"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z","commit_id":"%s"}]' "$H2" > "$STUB_CTRL/reviews-6.json"; }
blocking_label() { printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"; }
exclude_case "without the approval signal" no_approval
exclude_case "without reviewApproved" no_review
exclude_case "with a red check" red_check
exclude_case "with an unresolved review thread" open_thread
exclude_case "with a changes-requested review" changes_requested
exclude_case "with a blocking label" blocking_label

echo "--- re-verification after the wait discards the batch when a merge condition changes during the wait"
recheck_setup() {
  reset_all
  add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
}
recheck_assert() { # NAME EXPECTED_LOG
  local name=$1 expect=$2
  ok "$name: batch discarded with exit 9 and the reason logged" "[ $rc = 9 ] && grep -q -F '$expect' '$T/out'"
  ok "$name: nothing is merged" "[ ! -s '$STUB_LOG.merges' ]"
  ok "$name: both temporary branches are gone and locks released" "refs_cleaned && locks_free"
  wait_for_lines "$STUB_LOG.single" 3; ok "$name: the single path handles all three pull requests" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"
}

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
echo 1 > "$STUB_CTRL/unresolved-6"
EOF
rc=$(run_mb); recheck_assert "an unresolved review thread that appears during the wait" "unresolved review threads: 1"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '[{"id":1,"user":{"login":"alice","type":"User"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z","commit_id":"%s"}]' "$(cat "$STUB_CTRL/pr-6.head")" > "$STUB_CTRL/reviews-6.json"
EOF
rc=$(run_mb); recheck_assert "a CHANGES_REQUESTED review that appears during the wait" "changes requested by alice"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"
EOF
rc=$(run_mb); recheck_assert "a needs-human label that appears during the wait" "blocking label on ENG-2"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
p="$HOME/.orca/software-factory/intake-policy.json"
jq '.repositories["Test App"].allowBotMerge=false' "$p" > "$p.t" && mv "$p.t" "$p"
EOF
rc=$(run_mb); recheck_assert "allowBotMerge switched off during the wait" "policy forbids merge"

recheck_setup
jq '.merge.batch.checksRe="^batchcheck$" | .merge.batch.requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"batchcheck","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '%s' '[{"name":"batchcheck","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
EOF
rc=$(run_mb); recheck_assert "a batch checksRe override keeps the pull request's own checks on the normal values" "CI not green on PR 6"
ok "the batch checks passed under the override before re-verification discarded" "! grep -q 'batch checks failed' '$T/out'"

echo "--- a forge API error during re-verification merges nothing and exits 6"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/fail-graphql-6"
EOF
rc=$(run_mb)
ok "API error during re-verification exits 6" "[ $rc = 6 ]"
ok "API error merges nothing" "[ ! -s '$STUB_LOG.merges' ]"
ok "API error deletes both branches and releases locks" "refs_cleaned && locks_free"
ok "API error does not start the single path" "[ ! -e '$STUB_LOG.single' ]"

echo "--- an interrupted run leaves no temporary branch and no held claim, pr or queue lock"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/mid-batch"
i=0
while [ $i -lt 200 ] && [ ! -f "$STUB_CTRL/release" ]; do /bin/sleep 0.05; i=$((i+1)); done
EOF
env GH_TRY_FAST=1 "$SF/bin/merge-batch.sh" < "$T/candidates" > "$T/out" 2>&1 &
mbpid=$!
i=0; while [ $i -lt 600 ] && [ ! -f "$STUB_CTRL/mid-batch" ]; do /bin/sleep 0.05; i=$((i+1)); done
mid_created=$(grep -c '^create ' "$STUB_LOG.refs" 2>/dev/null || echo 0)
kill -TERM "$mbpid" 2>/dev/null || true
: > "$STUB_CTRL/release"
wait "$mbpid"; irc=$?
ok "the batch had created both branches and held locks before interruption" "[ $mid_created = 2 ] && grep -q '^create factory/batch/' '$STUB_LOG.refs'"
ok "the interrupted run exits nonzero and leaves both branches deleted" "[ $irc -ne 0 ] && refs_cleaned"
ok "the interrupted run leaves no lock or queue entry" "locks_free"
ok "the interrupted run merged nothing" "[ ! -s '$STUB_LOG.merges' ]"

echo "--- cleanup.sh removes an orphan batch branch when the repository queue lock is free"
git -C "$T/co" branch factory/batch/test-app-orphan >/dev/null 2>&1
git -C "$T/co" branch factory/batch-build/test-app-orphan >/dev/null 2>&1
env FACTORY_PROJECT="Test App" "$SF/bin/cleanup.sh" > "$T/cleanup.out" 2>&1; crc=$?
ok "cleanup.sh deletes local orphan batch branches and logs each deletion" "[ $crc = 0 ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch/test-app-orphan && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch-build/test-app-orphan && grep -q 'deleted orphan branch factory/batch/test-app-orphan' '$T/cleanup.out' && grep -q 'deleted orphan branch factory/batch-build/test-app-orphan' '$T/cleanup.out'"
git -C "$T/co" branch factory/batch/test-app-locked >/dev/null 2>&1
"$SF/bin/lock.sh" acquire merge-queue cleanup-owner 90 >/dev/null 2>&1
env FACTORY_PROJECT="Test App" "$SF/bin/cleanup.sh" > "$T/cleanup-locked.out" 2>&1; lrc=$?
"$SF/bin/lock.sh" release merge-queue cleanup-owner >/dev/null 2>&1
ok "cleanup.sh keeps an orphan batch branch while the merge queue lock is held" "[ $lrc = 0 ] && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch/test-app-locked && ! grep -q 'test-app-locked' '$T/cleanup-locked.out'"
git -C "$T/co" branch -D factory/batch/test-app-locked >/dev/null 2>&1 || true

echo "--- switch off, enabled missing, GitLab, single candidate, strict and unknown base rule exit 8 with a reason"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.merge.batch.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "switch off exits 8, logs batching off and changes nothing" "[ $rc = 8 ] && grep -q 'batching off' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.merge.batch={maxSize:5} | del(.repositories["Test App"].batch)' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "enabled missing exits 8, logs batching off and changes nothing" "[ $rc = 8 ] && grep -q 'batching off' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].forge="gitlab" | .repositories["Test App"].project="group/test-app" | .repositories["Test App"].host="gitlab.com"' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "GitLab exits 8, logs one line saying it is not batched and makes no batch write" "[ $rc = 8 ] && grep -q 'batching off: GitLab' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
cand ENG-1 5 "One (#5)"
rc=$(run_mb); ok "a single candidate exits 8 and changes nothing" "[ $rc = 8 ] && grep -q 'fewer than two' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
printf '[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' > "$STUB_CTRL/rules.json"
rc=$(run_mb); ok "a strict base branch exits 8 with the stated reason" "[ $rc = 8 ] && grep -q 'batching off: main still requires branches to be up to date' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/rules-fail"; : > "$STUB_CTRL/protection-fail"
rc=$(run_mb); ok "an unknown base branch rule exits 8 with the stated reason" "[ $rc = 8 ] && grep -q 'batching off: main could not be read' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"

echo "--- tree mismatch after all merges finishes the tickets, logs NEEDS HUMAN and exits 2"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
rc=$(run_mb STUB_MAIN_TREE=tree-different); ok "tree mismatch exits 2" "[ $rc = 2 ]"
ok "all three merged and all three tickets are still finished" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ]"
ok "NEEDS HUMAN is logged and one Linear comment is posted per ticket" "grep -q 'NEEDS HUMAN' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ]"
ok "refs, locks and queue entries are cleaned up on tree mismatch" "refs_cleaned && locks_free"

echo "--- ordering by approval label time and the maxSize cap"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z 2026-01-01T03:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:00:00Z 2026-01-01T01:00:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:00:00Z 2026-01-01T02:00:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "maxSize 2 caps the batch and it still exits 0" "[ $rc = 0 ]"
ok "the two oldest approvals by label event time are merged in order" "[ \"\$(awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ')\" = '6 7 ' ]"
ok "the candidate over the cap is left for the single path and not finished" "! grep -q 'ENG-1' '$STUB_LOG.finish' && grep -q 'ENG-2' '$STUB_LOG.finish' && grep -q 'ENG-3' '$STUB_LOG.finish'"
ok "branches, locks and queue entries are cleaned up after the cap" "refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=1' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "a bad maxSize (1) falls back to 5 and still batches all three" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && grep -q 'ignored merge.batch.maxSize' '$T/out' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ]"

echo "--- preMergeStatus is awaited on the batch commit without adding a label"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "preMergeStatus pass on the batch sha lets both merge" "[ $rc = 0 ] && grep -q 'commits/$BUILD_TIP/status' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
