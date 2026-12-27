#!/bin/bash
# tests/merge-batch-suite.sh [REPO_DIR]
# Stubbed suite for bin/merge-batch.sh and the batch merge acceptance criteria: three ready pull requests merge with one
# check wait, a failing batch falls back to single merges, conflicts are left out, main or head changes discard the batch,
# unapproved or failing candidates never enter, interruption and cleanup leave no branch or lock, F16/F17 create and acquire windows, lost create replies and branch delete retries, switch off/GitLab/single/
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
    if [ -f "$(cpath "branch-$(safe "$branch")")" ]; then
      echo "gh: Reference already exists (HTTP 422)" >&2
      exit 1
    fi
    printf '%s' "$sha" > "$(cpath "branch-$(safe "$branch")")"
    echo "create $branch $sha" >> "$STUB_LOG.refs"
    case "$branch" in
      factory/batch-build/*) bhook=hook-term-build-create;;
      factory/batch/*) bhook=hook-term-test-create;;
      *) bhook="";;
    esac
    if [ -n "$bhook" ] && [ -f "$(cpath "$bhook")" ]; then
      rm -f "$(cpath "$bhook")"
      kill -TERM "$STUB_BATCH_PID" 2>/dev/null || true
      echo "signalled TERM during create of $branch" >&2
    fi
    lhook=""
    if [ -f "$(cpath hook-lost-create-reply)" ]; then lhook=hook-lost-create-reply; fi
    case "$branch" in
      factory/batch/*) [ -f "$(cpath hook-lost-create-test-reply)" ] && lhook=hook-lost-create-test-reply;;
    esac
    if [ -n "$lhook" ]; then
      rm -f "$(cpath "$lhook")"
      echo "gh: HTTP 502 Bad Gateway" >&2
      exit 1
    fi
    echo '{"ref":"'"$ref"'","object":{"sha":"'"$sha"'"}}'
    exit 0;;
  "api -X DELETE repos/acme/test-app/git/refs/heads/"*)
    branch=${4#repos/acme/test-app/git/refs/heads/}
    if [ -f "$(cpath fail-delete-once)" ]; then
      rm -f "$(cpath fail-delete-once)"
      echo "gh: HTTP 502 Bad Gateway" >&2
      exit 1
    fi
    case "$branch" in
      factory/batch/*) [ -f "$(cpath fail-delete-test)" ] && { echo "gh: HTTP 502 Bad Gateway" >&2; exit 1; };;
      factory/batch-build/*) [ -f "$(cpath fail-delete-build)" ] && { echo "gh: HTTP 502 Bad Gateway" >&2; exit 1; };;
    esac
    if [ ! -f "$(cpath "branch-$(safe "$branch")")" ]; then
      echo "gh: Reference does not exist (HTTP 422)" >&2
      exit 1
    fi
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
    if [ -f "$(cpath merges-fail-always)" ]; then
      echo "gh: HTTP 502 Bad Gateway" >&2
      exit 1
    fi
    if [ -f "$(cpath merges-fail-once)" ]; then
      rm -f "$(cpath merges-fail-once)"
      echo "gh: HTTP 502 Bad Gateway" >&2
      exit 1
    fi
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
  "api repos/acme/test-app/commits/"*"/statuses?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/commits/}; sha=${rest%%/statuses*}
    if [ -f "$(cpath "statuses-fail-$sha")" ]; then echo "gh: HTTP 500" >&2; exit 1; fi
    if [ -f "$(cpath "statuses-$sha.json")" ]; then raw=$(cat "$(cpath "statuses-$sha.json")"); else raw='[]'; fi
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
    if [ -f "$(cpath fail-main-tree-after-merge)" ] && [ -f "$(cpath merged-flag)" ] && [ "$sha" = "$(cat "$(cpath main-tip)")" ]; then echo "gh: server error" >&2; exit 1; fi
    if [ -f "$(cpath fail-batch-tree-after-merge)" ] && [ -f "$(cpath merged-flag)" ] && [ "$sha" = "$STUB_BUILD_TIP" ]; then echo "gh: server error" >&2; exit 1; fi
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
      if [ -f "$(cpath fail-main-tip-after-merge)" ] && [ -f "$(cpath merged-flag)" ]; then echo "gh: server error" >&2; exit 1; fi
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
    if [ -f "$(cpath "fail-view-$num")" ]; then echo "gh: server error" >&2; exit 1; fi
    head=$(cat "$(cpath "pr-$num.head")" 2>/dev/null || echo "$STUB_BASE_TIP")
    st=$(cat "$(cpath "pr-$num.state")" 2>/dev/null || echo open)
    st=$(printf '%s' "$st" | tr 'a-z' 'A-Z')
    labels=$(cat "$(cpath "pr-$num.labels")" 2>/dev/null || echo '["merge-approved"]')
    mergeable=$(cat "$(cpath "pr-$num.mergeable")" 2>/dev/null || echo clean)
    MRG=MERGEABLE
    case "$mergeable" in
      conflict) MSS=DIRTY; MRG=CONFLICT;;
      behind) MSS=BEHIND;;
      blocked) MSS=BLOCKED;;
      unstable) MSS=UNSTABLE;;
      draft) MSS=DRAFT;;
      unknown) MSS=UNKNOWN; MRG=UNKNOWN;;
      *) MSS=CLEAN;;
    esac
    checks=$(cat "$(cpath "pr-$num.checks")" 2>/dev/null || echo '[{"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]')
    labels_obj=$(printf '%s' "$labels" | jq -c '[.[] | {name:.}]')
    merge_obj='null'
    if [ "$st" = MERGED ]; then
      msha=$(cat "$(cpath "pr-$num.merge-sha")" 2>/dev/null || echo "d00000000000000000000000000000000000000$num")
      merge_obj='{"oid":"'"$msha"'"}'
    fi
    raw=$(jq -cn --argjson num "$num" --arg st "$st" --arg head "$head" --argjson labels "$labels_obj" --arg mss "$MSS" --arg mrg "$MRG" --argjson checks "$checks" --argjson mc "$merge_obj" \
      '{number:$num,state:$st,title:"t",body:"",headRefName:"factory/feature",headRefOid:$head,baseRefName:"main",labels:$labels,mergeStateStatus:$mss,mergeable:$mrg,mergedAt:null,createdAt:"2026-01-01T00:00:00Z",mergeCommit:$mc,files:[],statusCheckRollup:$checks}')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0;;
  "pr merge "*)
    echo "$*" >> "$STUB_LOG.merges"
    num=$3
    if [ -f "$(cpath "merge-signal-$num")" ]; then
      rm -f "$(cpath "merge-signal-$num")"
      if [ -f "$(cpath "merge-signal-$num.unknown")" ]; then
        rm -f "$(cpath "merge-signal-$num.unknown")"
        : > "$(cpath "fail-view-$num")"
      fi
      kill -TERM "$STUB_BATCH_PID" 2>/dev/null || true
      echo "signalled TERM before merging PR $num" >&2
      exit 1
    fi
    if [ -f "$(cpath "refuse-once-$num")" ]; then
      rm -f "$(cpath "refuse-once-$num")"
      if [ -f "$(cpath "move-main-on-refuse-$num")" ]; then printf '%s' 'e000000000000000000000000000000000000001' > "$(cpath main-tip)"; fi
      if [ -f "$(cpath "fail-view-after-refuse-$num")" ]; then : > "$(cpath "fail-view-$num")"; fi
      echo "gh: pull request merge refused" >&2; exit 1
    fi
    if [ -f "$(cpath "refuse-merge-$num")" ]; then
      if [ -f "$(cpath "merged-despite-refuse-$num")" ]; then
        printf 'merged' > "$(cpath "pr-$num.state")"
        printf 'd%039d' "$num" > "$(cpath "pr-$num.merge-sha")"
        touch "$(cpath merged-flag)"
        printf 'd%039d' "$num" > "$(cpath main-tip)"
      fi
      if [ -f "$(cpath "move-main-on-refuse-$num")" ]; then printf '%s' 'e000000000000000000000000000000000000001' > "$(cpath main-tip)"; fi
      if [ -f "$(cpath "fail-view-after-refuse-$num")" ]; then : > "$(cpath "fail-view-$num")"; fi
      echo "gh: pull request merge refused" >&2; exit 1
    fi
    printf 'merged' > "$(cpath "pr-$num.state")"
    printf 'd%039d' "$num" > "$(cpath "pr-$num.merge-sha")"
    touch "$(cpath merged-flag)"
    printf 'd%039d' "$num" > "$(cpath "main-tip")"
    if [ -f "$(cpath "fail-view-after-merge-$num")" ]; then : > "$(cpath "fail-view-$num")"; fi
    if [ -f "$(cpath "merge-signal-after-$num")" ]; then
      rm -f "$(cpath "merge-signal-after-$num")"
      kill -TERM "$STUB_BATCH_PID" 2>/dev/null || true
      echo "signalled TERM after merging PR $num" >&2
      exit 0
    fi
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
    if [ -f "$STUB_CTRL/linear-$key.fail" ]; then echo "simulated linear read failure" >&2; exit 1; fi
    if [ -f "$STUB_CTRL/linear-$key.raw" ]; then cat "$STUB_CTRL/linear-$key.raw"; exit 0; fi
    if [ -f "$STUB_CTRL/linear-$key.empty" ]; then exit 0; fi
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
git init -q --bare "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q -u origin main
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)$' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 2; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | .merge.batch={enabled:true,maxSize:5} | .repositories["Test App"].allowBotMerge=true | .repositories["Test App"].preMergeStatus=""' "$P" > "$T/p" && mv "$T/p" "$P"
cp "$P" "$T/policy.base"
cat > "$SF/bin/finish.sh" <<'EOS'
#!/bin/bash
if [ -f "$STUB_CTRL/single-started-$1" ]; then
  echo "single-finish $1 $2" >> "$STUB_LOG.singlefinish"
else
  echo "finish $1 $2" >> "$STUB_LOG.finish"
fi
exit 0
EOS
cat > "$SF/bin/merge.sh" <<'EOS'
#!/bin/bash
lock=free
[ -d "$HOME/.orca/software-factory/state/locks/merge-queue-test-app" ] && lock=held
[ -d "$HOME/.orca/software-factory/state/locks/merge-queue" ] && lock=held
echo "single $1 $2 $3 lock=$lock" >> "$STUB_LOG.single"
: > "$STUB_CTRL/single-started-$1"
exit 0
EOS
chmod +x "$SF/bin/finish.sh" "$SF/bin/merge.sh"
# Wrap the installed lock.sh so a test can signal the batch right after a named acquire returns, during the call's
# window, without changing bin/lock.sh. Without a matching hook file the wrapper just runs the real script.
mv "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
d=$(cd "$(dirname "$0")" && pwd)
if [ "${1:-}" = acquire ] && [ -n "${STUB_BATCH_PID:-}" ] && [ -n "${STUB_CTRL:-}" ] && [ -f "$STUB_CTRL/hook-term-lock-${2:-}" ]; then
  rm -f "$STUB_CTRL/hook-term-lock-${2:-}"
  "$d/lock.sh.real" "$@"; rc=$?
  kill -TERM "$STUB_BATCH_PID" 2>/dev/null || true
  exit $rc
fi
exec "$d/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"

reset_all() {
  rm -rf "$STUB_CTRL"; mkdir -p "$STUB_CTRL"
  rm -f "$STUB_LOG" "$STUB_LOG.merges" "$STUB_LOG.finish" "$STUB_LOG.single" "$STUB_LOG.singlefinish" "$STUB_LOG.refs" "$STUB_LOG.mi" "$STUB_LOG.bad"
  rm -f "$STUB_CTRL"/single-started-* 2>/dev/null || true
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app"
  find "$SF/state/locks" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  find "$SF/state/merge-queue" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  cp "$T/policy.base" "$P"
  : > "$SF/logs/factory.jsonl"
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
run_mb_signal() {
  local rc=0
  env GH_TRY_FAST=1 FACTORY_BATCH_NO_FALLBACK=1 "$@" bash -c 'STUB_BATCH_PID=$$; export STUB_BATCH_PID; exec "$1/bin/merge-batch.sh"' _ "$SF" < "$T/candidates" > "$T/out" 2>&1 || rc=$?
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
branch_files_left() {
  find "$STUB_CTRL" -maxdepth 1 -name 'branch-factory_batch*' 2>/dev/null | wc -l | tr -d ' '
}
locks_free_except() { # LOCK_DIR_NAME_TO_KEEP
  [ -z "$(find "$SF/state/locks" -mindepth 1 -maxdepth 1 ! -name "$1" 2>/dev/null)" ] && [ -z "$(find "$SF/state/merge-queue" -mindepth 1 -name '*.json' 2>/dev/null)" ]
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
ok "test branch is created at the finished build tip" "grep -q \"^create factory/batch/test-app-[0-9]*-[0-9]* $BUILD_TIP\\$\" '$STUB_LOG.refs'"
ok "three squash merges are called, each pinned to its verified head" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && grep -q -- '--match-head-commit $H1' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H2' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H3' '$STUB_LOG.merges'"
ok "merge order follows approval time oldest first" "[ \"\$(awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ')\" = '5 6 7 ' ]"
ok "all three tickets are finished" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish' && grep -q '^finish ENG-3 7$' '$STUB_LOG.finish'"
ok "both temporary branches are deleted" "refs_cleaned"
ok "no claim, pr or merge-queue lock or queue entry remains" "locks_free"
ok "no single-path fallback ran on success" "[ ! -e '$STUB_LOG.single' ]"
ok "one merge queue turn is recorded for the batch lead" "[ \$(wc -l < '$SF/state/merge-queue/turns' | tr -d ' ') = 1 ] && jq -e '.seq==1 and .id==\"test-app-5\" and .pr==5 and .readySince==\"2026-01-01T00:00:00Z\" and .repo==\"acme/test-app\"' '$SF/state/merge-queue/turns' >/dev/null"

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
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1; ok "batch with a conflicting candidate still exits 0" "[ $rc = 0 ]"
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
  rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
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
mid_owner=$(jq -r '.owner // empty' "$SF/state/locks/merge-queue-test-app/owner.json" 2>/dev/null)
mid_pid=${mid_owner##*-}
mid_pids=$(jq -r '.pid' "$SF"/state/merge-queue/test-app-*.json 2>/dev/null | sort -u | tr '\n' ' ')
env PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" "$SF/bin/status.sh" --json --sf "$SF" > "$T/status-mid.json" 2>/dev/null || true
kill -TERM "$mbpid" 2>/dev/null || true
: > "$STUB_CTRL/release"
wait "$mbpid"; irc=$?
ok "the batch had created both branches and held locks before interruption" "[ $mid_created = 2 ] && grep -q '^create factory/batch/' '$STUB_LOG.refs'"
ok "the running batch holds the merge queue lock with the normal owner form naming the lead and its PID" "printf '%s\n' '$mid_owner' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
ok "the running batch's queue entries all carry the batch PID" "[ -n '$mid_pid' ] && [ '$mid_pids' = '$mid_pid ' ]"
ok "status --json during the running batch reports a non-null mergeLine with the lead merging and the other members in the line" "jq -e '.mergeLine != null and (.mergeLine | map(select(.status==\"merging\" and .pr==5)) | length)==1 and (.mergeLine | map(select(.pr==6)) | length)==1 and (.mergeLine | map(select(.pr==7)) | length)==1' '$T/status-mid.json' >/dev/null"
ok "the interrupted run exits nonzero and leaves both branches deleted" "[ $irc -ne 0 ] && refs_cleaned"
ok "the interrupted run leaves no lock or queue entry" "locks_free"
ok "the interrupted run merged nothing" "[ ! -s '$STUB_LOG.merges' ]"

echo "--- F16: lock.sh release and claimctl.sh unlock with a wrong owner change nothing"
reset_all
"$SF/bin/lock.sh" acquire pr-6 other-owner 90 >/dev/null 2>&1
rrc=0; "$SF/bin/lock.sh" release pr-6 batch-owner >/dev/null 2>&1 || rrc=$?
ok "F16 lock.sh release with a wrong owner returns nonzero and leaves the lock untouched" "[ $rrc -ne 0 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-6/owner.json' 2>/dev/null)\" = other-owner ]"
CLAIM_LOCK_OWNER=other-owner "$SF/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1
urc=0; "$SF/bin/claimctl.sh" unlock ENG-1 batch-owner >/dev/null 2>&1 || urc=$?
ok "F16 claimctl.sh unlock with a wrong owner returns nonzero and leaves the claim lock untouched" "[ $urc -ne 0 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-1/owner.json' 2>/dev/null)\" = other-owner ]"

echo "--- F16: TERM during each branch create and lock acquire window leaves nothing of this run held"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-build-create"
rc=$(run_mb_signal)
ok "F16 TERM during the build branch create exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the build branch create deletes the build branch" "[ \$(branch_files_left) = 0 ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs'"
ok "F16 TERM during the build branch create releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-test-create"
rc=$(run_mb_signal)
ok "F16 TERM during the test branch create exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the test branch create deletes both temporary branches" "[ \$(branch_files_left) = 0 ] && refs_cleaned"
ok "F16 TERM during the test branch create releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-merge-queue"
rc=$(run_mb_signal)
ok "F16 TERM during the queue lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the queue lock acquire leaves no temporary branch and no held queue lock" "[ \$(branch_files_left) = 0 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
ok "F16 TERM during the queue lock acquire releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-pr-5"
rc=$(run_mb_signal)
ok "F16 TERM during a pull request lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during a pull request lock acquire leaves no temporary branch and no held lock of this run" "[ \$(branch_files_left) = 0 ] && locks_free_except pr-test-app-7 && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
ok "F16 TERM during a pull request lock acquire leaves the other lock untouched" "[ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire claim-test-app-ENG-2 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-claim-test-app-ENG-1"
rc=$(run_mb_signal)
ok "F16 TERM during a claim lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during a claim lock acquire leaves no temporary branch and no held lock of this run" "[ \$(branch_files_left) = 0 ] && locks_free_except claim-test-app-ENG-2 && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"
ok "F16 TERM during a claim lock acquire leaves the other lock untouched" "[ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-2/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
"$SF/bin/lock.sh" acquire pr-5 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-pr-5"
rc=$(run_mb_signal)
ok "F16 TERM during a refused pull request lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-5/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except pr-test-app-5 && [ \$(branch_files_left) = 0 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
CLAIM_LOCK_OWNER=other-owner "$SF/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-claim-test-app-ENG-1"
rc=$(run_mb_signal)
ok "F16 TERM during a refused claim lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-1/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except claim-test-app-ENG-1 && [ \$(branch_files_left) = 0 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-merge-queue"
rc=$(run_mb_signal)
ok "F16 TERM during a refused queue lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/merge-queue-test-app/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except merge-queue-test-app && [ \$(branch_files_left) = 0 ]"

echo "--- F16: a branch create whose reply is lost exits 6 and deletes the branch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/hook-lost-create-reply"
rc=$(run_mb)
ok "F16 a lost reply on the build branch create exits 6 and deletes the build branch" "[ $rc = 6 ] && [ \$(branch_files_left) = 0 ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && ! grep -q '^create factory/batch/' '$STUB_LOG.refs' && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/hook-lost-create-test-reply"
rc=$(run_mb)
ok "F16 a lost reply on the test branch create exits 6 and deletes both temporary branches" "[ $rc = 6 ] && [ \$(branch_files_left) = 0 ] && refs_cleaned && locks_free"

echo "--- F17: a failed temporary branch delete is retried, and a delete that keeps failing is reported once"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/fail-delete-once"
rc=$(run_mb)
ok "F17 one failed delete then success retries and leaves both branches deleted with exit 0" "[ $rc = 0 ] && [ \$(branch_files_left) = 0 ] && refs_cleaned && [ \$(grep -c 'api -X DELETE repos/acme/test-app/git/refs/heads/factory/batch' '$STUB_LOG') = 3 ] && ! grep -q 'cleanup.sh removes it later' '$T/out' && ! grep -q 'cleanup.sh removes it later' '$SF/logs/factory.jsonl'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/fail-delete-test"
rc=$(run_mb)
tbranch=$(awk '$1=="create" && $2 ~ /^factory\/batch\// {print $2; exit}' "$STUB_LOG.refs")
tbranch_file="$STUB_CTRL/branch-$(printf '%s' "$tbranch" | tr '/' '_')"
ok "F17 a delete that keeps failing leaves the exit code unchanged and prints one line naming the branch" "[ $rc = 0 ] && [ -n '$tbranch' ] && [ \$(grep -c \"could not delete temporary branch $tbranch; bin/cleanup.sh removes it later\" '$T/out') = 1 ] && [ \$(grep -c 'could not delete temporary branch' '$T/out') = 1 ]"
ok "F17 the failing branch delete logs one line naming the branch" "[ \$(grep -c \"could not delete temporary branch $tbranch; bin/cleanup.sh removes it later\" '$SF/logs/factory.jsonl') = 1 ]"
ok "F17 the failed delete is retried four times, leaves that branch for cleanup and still deletes the other" "[ -f '$tbranch_file' ] && ! grep -q '^delete $tbranch\$' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && [ \$(grep -c \"api -X DELETE repos/acme/test-app/git/refs/heads/$tbranch\" '$STUB_LOG') = 4 ]"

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
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1; ok "maxSize 2 caps the batch and it still exits 0" "[ $rc = 0 ]"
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


echo "--- F2: the batch check wait reads commit statuses of the batch sha too"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '[{"context":"ci/ext","state":"failure","created_at":"2026-01-01T00:02:00Z"}]' > "$STUB_CTRL/statuses-$BUILD_TIP.json"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F2 a failing commit status matching checksRe discards the batch" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'CI failed.*ci/ext=fail' '$T/out'"
ok "F2 the failed batch still falls back to all three single merges" "[ \$(wc -l < '$STUB_LOG.single') = 3 ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '[{"context":"ci/ext","state":"pending","created_at":"2026-01-01T00:02:00Z"}]' > "$STUB_CTRL/statuses-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
c=$(cat "$STUB_CTRL/status-polls" 2>/dev/null || echo 0); c=$((c+1)); echo "$c" > "$STUB_CTRL/status-polls"
if [ "$c" -lt 2 ]; then cp "$STUB_CTRL/hook-after-checks.ran" "$STUB_CTRL/hook-after-checks"; fi
if [ "$c" -ge 2 ]; then printf '[{"context":"ci/ext","state":"success","created_at":"2026-01-01T00:05:00Z"}]' > "$STUB_CTRL/statuses-$STUB_BUILD_TIP.json"; fi
EOF
rc=$(run_mb)
ok "F2 a pending commit status keeps the wait going until it passes, then all three merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ \$(cat '$STUB_CTRL/status-polls') = 2 ] && [ \$(grep -c 'commits/$BUILD_TIP/statuses' '$STUB_LOG') -ge 2 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
: > "$STUB_CTRL/statuses-fail-$BUILD_TIP"
rc=$(run_mb FACTORY_CI_POLL_SECONDS=300); wait_for_lines "$STUB_LOG.single" 3
ok "F2 a failed commit status read does not pass the batch" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'batch checks failed: CI timeout' '$T/out'"

echo "--- F5: merge state gate accepts only clean and behind"
f5_drop_case() {
  local state=$1 rc
  reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
  printf '%s' "$state" > "$STUB_CTRL/pr-6.mergeable"
  rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
  ok "F5 $state candidate is dropped with the state in the output and log" "[ $rc = 0 ] && grep -q 'merge state is not clean: $state' '$T/out' && grep -q 'merge state is not clean: $state' '$SF/logs/factory.jsonl'"
  ok "F5 $state candidate is not merged while the other two merge" "[ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
  ok "F5 $state candidate is launched once on the single path after locks are released" "grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
}
f5_drop_case unstable
f5_drop_case blocked
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf 'behind' > "$STUB_CTRL/pr-6.mergeable"
rc=$(run_mb)
ok "F5 a behind candidate is accepted and all three merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'merge state is not clean' '$T/out'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf 'unknown' > "$STUB_CTRL/pr-6.mergeable"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F5 an unknown merge state is retried six times then dropped" "[ $rc = 0 ] && [ \$(grep -c 'pr view 6 .*--json mergeStateStatus,mergeable' '$STUB_LOG') = 6 ] && grep -q 'merge state is not clean: unknown' '$T/out'"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf 'unstable' > "$STUB_CTRL/pr-6.mergeable"
EOF
rc=$(run_mb); recheck_assert "a merge state that becomes unstable during the wait" "merge state is not clean: unstable"

echo "--- F12: an unreadable merge state after a merge call is named unknown, never open or not merged"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-view-after-merge-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F12 successful merge call then failing reads exits 2 and names PR 5 unknown" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && grep -q 'state unknown' '$SF/logs/factory.jsonl' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out'"
ok "F12 unknown PR 5 gets one Linear comment and is never called open or not merged" "[ \$(grep -c 'orca linear comment add ENG-1 ' '$STUB_LOG') = 1 ] && ! grep -Eq 'ENG-1 PR 5 (merged|open)|merge did not complete|merge call exit' '$T/out'"
ok "F12 unknown PR 5 is not started on the single path while the untried open PRs are" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/refuse-merge-5"; : > "$STUB_CTRL/fail-view-after-refuse-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 failed merge call then failing reads exits 2, names PR 5 unknown and posts one comment" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'ENG-1 PR 5 open' '$T/out' && ! grep -q 'merge call exit' '$T/out'"
ok "F12 failed merge call with unreadable state is not started on the single path and exits 2 never 9" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-view-after-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 unknown second member with the first merged gives the partial report and an unknown report" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-2 PR 6 state unknown' '$T/out' && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish'"
ok "F12 unknown second member is not started and only the untried open PR 7 starts on the single path" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && ! grep -q '^single ENG-2 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"; : > "$STUB_CTRL/fail-view-after-refuse-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 failed merge call with failing reads after an earlier merge gives both reports and exit 2" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && grep -q 'NEEDS HUMAN: batch: ENG-2 PR 6 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

echo "--- F3/F10: merge refusals of the first, second and last of three pull requests"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F10 refusal of the first of three exits 9 with none merged and no NEEDS HUMAN" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.finish' ] && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'batch merge stopped at PR 5' '$T/out'"
ok "F10 refusal of the first starts the single path once for all three" "[ \$(wc -l < '$STUB_LOG.single') = 3 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single'"
ok "F10 refusal of the first cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F10 refusal of the second of three exits 2 and reports NEEDS HUMAN in output and log" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && grep -q 'NEEDS HUMAN' '$SF/logs/factory.jsonl' && grep -q 'only part of the tested group was merged' '$T/out' && grep -q 'combination on main was not tested' '$T/out'"
ok "F10 refusal of the second finishes only the merged ticket and comments once for it" "[ \$(wc -l < '$STUB_LOG.finish') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "F10 refusal of the second starts the single path only for the two unmerged pull requests" "[ \$(wc -l < '$STUB_LOG.single') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single'"
ok "F10 refusal of the second cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-7"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F10 refusal of the last of three exits 2 and reports NEEDS HUMAN per merged ticket" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5' '$T/out' && grep -q 'NEEDS HUMAN: ENG-2 PR 6' '$T/out' && ! grep -q 'NEEDS HUMAN: ENG-3' '$T/out'"
ok "F10 refusal of the last finishes the two merged tickets and comments once each" "[ \$(wc -l < '$STUB_LOG.finish') = 2 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "F10 refusal of the last starts the single path only for the last pull request" "[ \$(wc -l < '$STUB_LOG.single') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && ! grep -q '^single ENG-2 ' '$STUB_LOG.single'"
ok "F10 refusal of the last cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"; : > "$STUB_CTRL/merged-despite-refuse-6"
rc=$(run_mb)
ok "F3 a refused merge call whose pull request is merged after all is counted as merged and the batch continues" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"

echo "--- F4: unreadable tree after the merges reports NEEDS HUMAN, finishes all tickets and exits 2"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-main-tip-after-merge"
rc=$(run_mb)
ok "F4 unreadable base tip after merges exits 2 with NEEDS HUMAN and finishes all three" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'comparison of main with the tested batch branch could not be made' '$T/out' && grep -q 'could not be made' '$SF/logs/factory.jsonl' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-main-tree-after-merge"
rc=$(run_mb)
ok "F4 unreadable main tree after merges exits 2 with NEEDS HUMAN and finishes all three" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'comparison of main with the tested batch branch could not be made' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-batch-tree-after-merge"
rc=$(run_mb)
ok "F4 unreadable tested batch tree after merges also reports NEEDS HUMAN, finishes all three and exits 2" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'could not be made' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"

echo "--- F7: dropped candidates start once on the single path after the queue lock is released; busy candidates are left alone"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 a conflicting dropped candidate starts once on the single path after the queue lock is released" "[ $rc = 0 ] && grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 a verification-failed dropped candidate starts once on the single path after locks are released" "[ $rc = 0 ] && grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 an over maxSize dropped candidate starts once on the single path after locks are released" "[ $rc = 0 ] && grep -q '^single ENG-3 7 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-6 other-owner 90 >/dev/null 2>&1
rc=$(run_mb)
"$SF/bin/lock.sh" release pr-6 other-owner >/dev/null 2>&1
ok "F7 a busy candidate is left alone and never started on the single path" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && [ ! -e '$STUB_LOG.single' ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_mb)
ok "F7 exit 8 starts no dropped candidate itself so the caller never launches one twice" "[ $rc = 8 ] && [ ! -e '$STUB_LOG.single' ] && [ ! -e '$STUB_LOG.refs' ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"; : > "$STUB_CTRL/refuse-merge-7"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F7 a dropped candidate and an unmerged kept candidate each start once with no duplicate" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.single') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.finish') = 1 ] && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && refs_cleaned && locks_free"

echo "--- F11: unreadable Linear labels in the batch are API errors, never no blocking label"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/linear-ENG-2.fail"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a failed label read drops the candidate with an API error, never treats it as no blocking label" "[ $rc = 0 ] && grep -q 'could not read the labels of ENG-2 from Linear' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' '{"result":{"issue":{"identifier":"ENG-2"}}}' > "$STUB_CTRL/linear-ENG-2.raw"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a malformed label answer drops the candidate with a parse API error" "[ $rc = 0 ] && grep -q 'could not parse the labels of ENG-2 from Linear' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/linear-ENG-2.empty"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 an empty label answer drops the candidate with an API error" "[ $rc = 0 ] && grep -q 'the answer was empty' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '[]' > "$STUB_CTRL/linear-ENG-2.labels"
rc=$(run_mb)
ok "F11 readable labels with no blocking label stay in the batch" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ ! -e '$STUB_LOG.single' ]"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a blocking label still drops the candidate" "[ $rc = 0 ] && grep -q 'blocking label on ENG-2' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/linear-ENG-2.fail"
EOF
rc=$(run_mb)
ok "F11 a failed label read during re-verification exits 6 and merges nothing" "[ $rc = 6 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'could not read the labels of ENG-2 from Linear' '$T/out' && refs_cleaned && locks_free && [ ! -e '$STUB_LOG.single' ]"

echo "--- the merge queue order is respected: an older waiter with used-up pass-overs goes first"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
mkdir -p "$SF/state/merge-queue"
jq -nc --arg now "$(date -u +%FT%TZ)" '{id:"test-app-4",status:"waiting",repo:"acme/test-app",project:"Test App",key:"ENG-4",pr:4,pid:999999,readySince:"2025-12-31T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$SF/state/merge-queue/test-app-4.json"
for i in 1 2 3; do
  jq -nc --argjson seq "$i" --arg id "test-app-$((10 + i))" --argjson pr "$((10 + i))" --arg ready "2026-01-01T00:00:0${i}Z" '{seq:$seq,id:$id,pr:$pr,readySince:$ready,repo:"acme/test-app"}' >> "$SF/state/merge-queue/turns"
done
rc=$(run_mb FACTORY_MERGE_QUEUE_WAIT_MINUTES=0)
ok "an older waiter with used-up pass-overs goes first: the batch leaves the free lock alone and times out" "[ $rc = 3 ] && grep -q 'merge queue busy' '$T/out' && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -s '$STUB_LOG.merges' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"
ok "no turn is recorded by a batch that never took the lock" "[ \$(wc -l < '$SF/state/merge-queue/turns' | tr -d ' ') = 3 ]"

echo "--- a signal during the merges reports a partial batch once and keeps the exit code"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-6"
rc=$(run_mb_signal)
ok "TERM after the first of two merges exits 143" "[ $rc = 143 ]"
ok "TERM after the first of two merges reports NEEDS HUMAN once for the merged pull request" "[ \$(grep -c 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out') = 1 ] && ! grep -q 'NEEDS HUMAN: ENG-2' '$T/out'"
ok "the signal partial report posts one Linear comment for the merged ticket" "[ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "the signal partial report finishes the merged ticket and not the open one" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish'"
ok "the interrupted partial batch deletes both branches and releases every lock" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-5"
rc=$(run_mb_signal)
ok "TERM before any merge exits 143 and reports nothing" "[ $rc = 143 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && [ ! -e '$STUB_LOG.finish' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-6"; : > "$STUB_CTRL/merge-signal-6.unknown"
rc=$(run_mb_signal)
ok "an unreadable member state after a partial signal is named unknown, never merged or open" "[ $rc = 143 ] && grep -q 'batch: ENG-2 PR 6 state unknown' '$T/out' && ! grep -Eq 'ENG-2 PR 6 (merged|open)' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-5"; : > "$STUB_CTRL/merge-signal-5.unknown"
rc=$(run_mb_signal)
ok "a signal with an unknown member and none known merged still reports the unknown member once" "[ $rc = 143 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out' && [ ! -e '$STUB_LOG.finish' ] && refs_cleaned && locks_free"

echo "--- F13: a signal after the last merge runs the tree comparison once and keeps the signal exit code"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-after-6"
rc=$(run_mb_signal)
ok "TERM after the last merge with equal trees exits 143 and finishes both tickets" "[ $rc = 143 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish'"
ok "TERM after the last merge with equal trees logs the matching tree comparison and reports no NEEDS HUMAN" "grep -q 'tree tree-ok matches the tested batch' '$SF/logs/factory.jsonl' && ! grep -q 'NEEDS HUMAN' '$T/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-after-6"
rc=$(run_mb_signal STUB_MAIN_TREE=tree-different)
ok "TERM after the last merge with different trees exits 143, reports NEEDS HUMAN and comments for both" "[ $rc = 143 ] && [ \$(grep -c 'NEEDS HUMAN: .* differs from the tested batch tree' '$T/out') = 2 ] && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

echo "--- F14: one retry of a refused merge"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-once-6"
rc=$(run_mb)
ok "F14 one refusal on the second member then success completes the group with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 4 ] && [ \$(grep -c '^pr merge 6 ' '$STUB_LOG.merges') = 2 ] && [ \$(grep -c -- '--match-head-commit $H2' '$STUB_LOG.merges') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/refuse-once-5"
rc=$(run_mb)
ok "F14 one refusal on the first member then success completes the group with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(grep -c '^pr merge 5 ' '$STUB_LOG.merges') = 2 ] && [ \$(grep -c -- '--match-head-commit $H1' '$STUB_LOG.merges') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F14 two refusals stop after the second call and never try a third" "[ $rc = 2 ] && [ \$(grep -c '^pr merge 6 ' '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 7 ' '$STUB_LOG.merges' && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-5"; : > "$STUB_CTRL/move-main-on-refuse-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F14 a refusal after the base tip moved is not retried" "[ $rc = 9 ] && [ \$(grep -c '^pr merge 5 ' '$STUB_LOG.merges') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && refs_cleaned && locks_free"

echo "--- F19: a build merge retry keeps only the last attempt result and stderr never leaks into a success"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/merges-fail-once"
rc=$(run_mb)
ok "F19 one failed merges call then merged completes the batch with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'unexpected cr_merge_into' '$T/out' && refs_cleaned && locks_free"
ok "F19 the failed attempt is retried and its stderr is not part of the merged result" "[ \$(grep -c 'api -X POST repos/acme/test-app/merges' '$STUB_LOG') = 4 ] && [ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 2 ] && ! grep -q 'HTTP 502' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/merges-fail-once"; printf '%s' "$H1" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F19 one failed merges call then conflict leaves PR 5 out and merges the other two" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q 'batch: PR 5 conflicts, left out' '$T/out' && ! grep -q 'unexpected cr_merge_into' '$T/out' && refs_cleaned && locks_free"
ok "F19 the failed attempt is retried once for the conflict result and the PR 5 retry returns conflict" "[ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 2 ] && [ \$(grep -c 'api -X POST repos/acme/test-app/merges' '$STUB_LOG') = 4 ] && ! grep -q 'HTTP 502' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merges-fail-always"
rc=$(run_mb)
ok "F19 every merges call failing exits 6, retries four times and keeps the error text in the output and log" "[ $rc = 6 ] && [ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 4 ] && grep -q 'could not merge PR 5 into' '$T/out' && grep -q 'HTTP 502 Bad Gateway' '$T/out' && grep -q 'HTTP 502 Bad Gateway' '$SF/logs/factory.jsonl' && [ ! -s '$STUB_LOG.merges' ] && [ \$(branch_files_left) = 0 ] && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && ! grep -q '^create factory/batch/' '$STUB_LOG.refs' && locks_free"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
