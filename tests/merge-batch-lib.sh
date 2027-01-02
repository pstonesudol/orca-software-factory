#!/bin/bash
# tests/merge-batch-lib.sh [not a suite; sourced by tests/merge-batch*-suite.sh]
# Shared stubs, fixture, assertions and helpers for the merge-batch suite files. Each suite sets D to the repository root
# and sources this file, so every tests/merge-batch*-suite.sh file can run on its own.
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-batch-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/ctrl"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export STUB_LOG="$T/calls" STUB_CTRL="$T/ctrl" STUB_ACTIONS_DIR="$T/actions"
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
    rsuf=""
    case "$branch" in *-r[0-9]|*-r[0-9][0-9]) rsuf="${branch##*-r}";; esac
    if [ -n "$bhook" ] && [ -n "$rsuf" ] && [ -f "$(cpath "$bhook-r$rsuf")" ]; then bhook="$bhook-r$rsuf"; fi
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
    sfx=$(printf '%s' "$base" | sed -n 's/.*\(-r[0-9][0-9]*\)$/\1/p')
    tip="$STUB_BUILD_TIP"
    if [ -n "$sfx" ]; then
      if [ -f "$(cpath "build-tip$sfx")" ]; then tip=$(cat "$(cpath "build-tip$sfx")"); fi
      if [ "$sfx" = "-r2" ] && [ -n "${STUB_BUILD_TIP_R2:-}" ]; then tip="$STUB_BUILD_TIP_R2"; fi
    fi
    if [ -f "$(cpath conflict-head)" ] && [ "$(cat "$(cpath conflict-head)")" = "$head" ]; then
      echo "gh: Merge conflict (HTTP 409)" >&2
      exit 1
    fi
    if [ -n "$sfx" ] && [ -f "$(cpath "conflict-head$sfx")" ] && [ "$(cat "$(cpath "conflict-head$sfx")")" = "$head" ]; then
      echo "gh: Merge conflict (HTTP 409)" >&2
      exit 1
    fi
    printf '%s' "$tip" > "$(cpath "branch-$(safe "$base")")"
    echo "merge-into $base $head" >> "$STUB_LOG.mi"
    echo '{"sha":"'"$tip"'"}'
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
  "api repos/acme/test-app/actions/runs?head_sha="*" --paginate --jq "*)
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/runs-$sha.fail" ] && { echo "gh: stub commit runs failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/runs-$sha.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/runs-$sha.raw"; else cat "$STUB_ACTIONS_DIR/runs-$sha.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api repos/acme/test-app/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/actions/runs/}; rid=${rest%%/jobs*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.fail" ] && { echo "gh: stub run jobs failure" >&2; exit 1; }
      if [ -n "${STUB_RUN_JOBS_SEQ:-}" ]; then
        n=$(cat "$STUB_ACTIONS_DIR/run-jobs-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-jobs-$rid.count"
        jf="$STUB_ACTIONS_DIR/run-jobs-$rid-$n.raw"; [ -f "$jf" ] || jf="$STUB_ACTIONS_DIR/run-jobs-$rid.raw"
        if [ -f "$jf" ]; then
          if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$jf"; else cat "$jf"; fi
          exit $?
        fi
      elif [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; else cat "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api --allow-escape-sequences repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/rerun-failed-jobs")
    rest=${4#repos/acme/test-app/actions/runs/}; rid=${rest%/rerun-failed-jobs}
    echo "$rid" >> "$STUB_LOG.rerun"
    [ -f "$(cpath fail-rerun)" ] && { echo "gh: stub rerun failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api repos/acme/test-app/actions/runs/"*)
    rid=${2#repos/acme/test-app/actions/runs/}; rid=${rid%%/*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -n "$rid" ]; then
      if [ -f "$STUB_ACTIONS_DIR/run-detail-$rid.fail" ]; then echo "gh: stub run detail failure" >&2; exit 1; fi
      if compgen -G "$STUB_ACTIONS_DIR/run-detail-$rid*.json" >/dev/null 2>&1; then
        n=$(cat "$STUB_ACTIONS_DIR/run-detail-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-detail-$rid.count"
        f="$STUB_ACTIONS_DIR/run-detail-$rid-$n.json"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-detail-$rid.json"
        if [ -f "$f" ]; then cat "$f"; exit 0; fi
      fi
    fi
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/cancel")
    rid="${4#repos/acme/test-app/actions/runs/}"; rid="${rid%/cancel}"
    echo "$rid" >> "$STUB_LOG.cancel"
    [ -f "$(cpath fail-cancel)" ] && { echo "gh: HTTP 500" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api repos/acme/test-app/commits/"*"/status")
    rest=${2#repos/acme/test-app/commits/}; sha=${rest%/status}
    st="${STUB_COMMIT_STATUS:-success}"
    [ -f "$(cpath status-$sha)" ] && st=$(cat "$(cpath status-$sha)")
    url=""
    [ -f "$(cpath status-url-$sha)" ] && url=$(cat "$(cpath status-url-$sha)")
    if [ -f "$(cpath status-seq-$sha)" ]; then
      sqn=$(cat "$(cpath status-seq-count-$sha)" 2>/dev/null || echo 0); sqn=$((sqn+1)); echo "$sqn" > "$(cpath status-seq-count-$sha)"
      [ -f "$(cpath status-$sha-$sqn)" ] && st=$(cat "$(cpath status-$sha-$sqn)")
      [ -f "$(cpath status-url-$sha-$sqn)" ] && url=$(cat "$(cpath status-url-$sha-$sqn)")
    fi
    if [ -n "$url" ] && [ -f "$(cpath url-after-status)" ]; then
      n=$(cat "$(cpath url-after-status)")
      sc=$(cat "$(cpath commit-status-count)" 2>/dev/null || echo 0); sc=$((sc+1)); echo "$sc" > "$(cpath commit-status-count)"
      [ "$sc" -le "$n" ] && url=""
    fi
    if [ -n "$url" ]; then
      printf '{"state":"%s","statuses":[{"context":"tests macOS","state":"%s","target_url":"%s"}]}\n' "$st" "$st" "$url"
    else
      printf '{"state":"%s","statuses":[{"context":"tests macOS","state":"%s","target_url":null}]}\n' "$st" "$st"
    fi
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
    [ -f "$(cpath "pr-$num.noreview")" ] && exit 0
    head=$(cat "$(cpath "pr-$num.head")" 2>/dev/null)
    hash=$(cat "$(cpath "pr-$num.hash")" 2>/dev/null || shasum -a 256 < "$(cpath "pr-$num.diff")" | cut -c1-16)
    verdict=$(cat "$(cpath "pr-$num.verdict")" 2>/dev/null || echo APPROVED)
    printf '{"id":1,"author":"owner","authorIsBot":false,"body":"<!-- factory-review:v1 head=%s diff=%s verdict=%s -->\\nReview recorded for %s. Authored by AI","createdAt":"2026-01-01T00:00:00Z"}\n' "$head" "$hash" "$verdict" "$head"
    exit 0;;
  "api graphql "*)
    num=$(printf '%s' "$*" | sed -n 's/.*pullRequest(number:\([0-9][0-9]*\)).*/\1/p')
    if [[ "$*" == *"pageInfo{hasNextPage endCursor}"* ]]; then
      if [ -n "$num" ] && [ -f "$(cpath "fail-graphql-$num")" ]; then echo "gh: HTTP 500" >&2; exit 1; fi
      n=0
      if [ -n "$num" ]; then
        n=$(cat "$(cpath "threads-count-$num")" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$(cpath "threads-count-$num")"
      fi
      ff="$(cpath "threads-fail-$num")"
      if [ -n "$num" ] && [ -f "$ff" ]; then
        lim=$(cat "$ff" 2>/dev/null)
        if [ -z "$lim" ] || [ "$lim" = always ] || { [[ "$lim" =~ ^[0-9]+$ ]] && [ "$n" -le "$lim" ]; }; then
          echo "gh: HTTP 500" >&2; exit 1
        fi
      fi
      mf="$(cpath "threads-malformed-$num")"
      if [ -n "$num" ] && [ -f "$mf" ]; then
        lim=$(cat "$mf" 2>/dev/null)
        if [ -z "$lim" ] || [ "$lim" = always ] || { [[ "$lim" =~ ^[0-9]+$ ]] && [ "$n" -le "$lim" ]; }; then
          echo 'not json'; exit 0
        fi
      fi
      oa="$(cpath "threads-open-after-$num")"
      if [ -n "$num" ] && [ -f "$oa" ]; then
        lim=$(cat "$oa" 2>/dev/null)
        if [[ ! "$lim" =~ ^[0-9]+$ ]] || [ "$n" -gt "$lim" ]; then
          cnt=1
          cf="$(cpath "threads-open-count-$num")"
          [ -f "$cf" ] && cnt=$(cat "$cf" 2>/dev/null)
          [[ "$cnt" =~ ^[0-9]+$ ]] && [ "$cnt" -ge 1 ] || cnt=1
          author=alice; [ -f "$(cpath "threads-author-$num")" ] && author=$(cat "$(cpath "threads-author-$num")")
          path=src/app.sh; [ -f "$(cpath "threads-path-$num")" ] && path=$(cat "$(cpath "threads-path-$num")")
          line=42; [ -f "$(cpath "threads-line-$num")" ] && line=$(cat "$(cpath "threads-line-$num")")
          turl="https://github.com/acme/test-app/pull/$num#discussion_r1"
          if [ -f "$(cpath "threads-url-$num")" ]; then turl=$(cat "$(cpath "threads-url-$num")"); fi
          nodes='[]'
          k=0
          while [ "$k" -lt "$cnt" ]; do
            k=$((k+1))
            node=$(jq -cn --arg id "PRRT_${num}_${k}" --arg author "$author" --arg path "$path" --argjson line "$line" \
              --arg url "$turl" --arg body "stub thread body $num $k" \
              '{id:$id,isResolved:false,path:$path,line:$line,comments:{pageInfo:{hasNextPage:false},nodes:[{url:(if $url=="" then null else $url end),body:$body,author:{login:$author,__typename:"User"}}]}}')
            nodes=$(printf '%s' "$nodes" | jq -c --argjson n "$node" '. + [$n]')
          done
          jq -cn --argjson nodes "$nodes" '{pageInfo:{hasNextPage:false,endCursor:null},nodes:$nodes}'
          exit 0
        fi
      fi
      printf '{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}\n'
      exit 0
    fi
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
    # Answer the fixed view expressions directly and keep jq only for the richer check rollup expression. Starting jq
    # three times for every pull request view was the bulk of the stub time.
    case "$JQEXPR" in
      '{"headSha":.headRefOid}')
        printf '{"headSha":"%s"}\n' "$head"; exit 0;;
      '{"labels":[.labels[].name]}')
        printf '{"labels":%s}\n' "$labels"; exit 0;;
      '{"baseBranch":.baseRefName}')
        printf '{"baseBranch":"main"}\n'; exit 0;;
      '{"mergeable":'*)
        printf '{"mergeable":"%s"}\n' "$mergeable"; exit 0;;
      '{"state":(.state|ascii_downcase),"mergeCommitSha":(.mergeCommit.oid // null),"headSha":.headRefOid}')
        st_lc=$(printf '%s' "$st" | tr 'A-Z' 'a-z')
        if [ "$st" = MERGED ]; then
          msha=$(cat "$(cpath "pr-$num.merge-sha")" 2>/dev/null || echo "d00000000000000000000000000000000000000$num")
          mc="\"$msha\""
        else mc=null; fi
        printf '{"state":"%s","mergeCommitSha":%s,"headSha":"%s"}\n' "$st_lc" "$mc" "$head"; exit 0;;
    esac
    labels_obj='[]'
    if [ "$labels" = '["merge-approved"]' ]; then labels_obj='[{"name":"merge-approved"}]'
    elif [ "$labels" = '["needs-human"]' ]; then labels_obj='[{"name":"needs-human"}]'
    elif [ "$labels" != '[]' ]; then labels_obj=$(printf '%s' "$labels" | jq -c '[.[] | {name:.}]'); fi
    merge_obj='null'
    if [ "$st" = MERGED ]; then
      msha=$(cat "$(cpath "pr-$num.merge-sha")" 2>/dev/null || echo "d00000000000000000000000000000000000000$num")
      merge_obj='{"oid":"'"$msha"'"}'
    fi
    raw='{"number":'"$num"',"state":"'"$st"'","title":"t","body":"","headRefName":"factory/feature","headRefOid":"'"$head"'","baseRefName":"main","labels":'"$labels_obj"',"mergeStateStatus":"'"$MSS"'","mergeable":"'"$MRG"'","mergedAt":null,"createdAt":"2026-01-01T00:00:00Z","mergeCommit":'"$merge_obj"',"files":[],"statusCheckRollup":'"$checks"'}'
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
    if [ -f "$(cpath "hook-after-merge-$num")" ]; then
      mv "$(cpath "hook-after-merge-$num")" "$(cpath "hook-after-merge-$num.ran")"
      bash "$(cpath "hook-after-merge-$num.ran")" >/dev/null 2>&1 || true
    fi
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
    case "$labels" in
      '[]') labels_obj='[]';;
      '[\"'*'\"]') lname=${labels#'[\"'}; lname=${lname%'\"]'}; labels_obj='[{"name":"'"$lname"'"}]';;
      *) labels_obj=$(printf '%s' "$labels" | jq -c 'map({name:.})');;
    esac
    printf '{"result":{"issue":{"identifier":"%s","title":"Test","state":{"name":"In Progress"},"labels":%s,"description":"Test"}}}\n' "$key" "$labels_obj"
    exit 0;;
  "linear comment"*) echo "commented"; exit 0;;
  "linear status"*) echo "Set $3 to ${5:-Done}"; exit 0;;
  "orchestration worker-list")
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_WORKER_LIST_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n'; exit 0;;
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
  rm -f "$STUB_CTRL/single-started-$1"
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
# Mark the single start before logging its line so wait_for_lines cannot observe the line before the marker exists;
# a previous test's background launch then cannot leave a late marker in the next test's reset fixture.
: > "$STUB_CTRL/single-started-$1"
echo "single $1 $2 $3 lock=$lock" >> "$STUB_LOG.single"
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
# Wrap the installed approval.sh so a test can make the Nth call for a pull request fail as a read error (exit 2)
# without changing bin/approval.sh. With no flag file the wrapper counts nothing and just runs the real script.
mv "$SF/bin/approval.sh" "$SF/bin/approval.sh.real"
cat > "$SF/bin/approval.sh" <<'EOS'
#!/bin/bash
d=$(cd "$(dirname "$0")" && pwd)
pr=${2:-}
if [ -n "${STUB_CTRL:-}" ] && [ -f "$STUB_CTRL/approval-exit2-$pr" ]; then
  nfile="$STUB_CTRL/approval-calls-$pr"
  n=0
  [ -f "$nfile" ] && n=$(cat "$nfile" 2>/dev/null)
  case "$n" in ''|*[!0-9]*) n=0;; esac
  n=$((n + 1))
  printf '%s' "$n" > "$nfile"
  limit=$(cat "$STUB_CTRL/approval-exit2-$pr" 2>/dev/null)
  case "$limit" in ''|*[!0-9]*) limit=0;; esac
  if [ "$n" -gt "$limit" ]; then
    echo "approval.sh: simulated failed read for PR $pr" >&2
    exit 2
  fi
fi
exec "$d/approval.sh.real" "$@"
EOS
chmod +x "$SF/bin/approval.sh"

reset_all() {
  local i=0 pending f
  while [ $i -lt 200 ]; do
    pending=0
    for f in "$STUB_CTRL"/single-started-*; do
      [ -e "$f" ] && pending=1
    done
    [ "$pending" = 0 ] && break
    /bin/sleep 0.05; i=$((i+1))
  done
  rm -rf "$STUB_CTRL"; mkdir -p "$STUB_CTRL"
  rm -f "$STUB_LOG" "$STUB_LOG.cancel" "$STUB_LOG.merges" "$STUB_LOG.finish" "$STUB_LOG.single" "$STUB_LOG.singlefinish" "$STUB_LOG.refs" "$STUB_LOG.mi" "$STUB_LOG.bad" "$STUB_LOG.rerun"
  rm -rf "$T/actions"; mkdir -p "$T/actions"; : > "$STUB_LOG.rerun"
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
# The fixture diff and its approval fingerprint depend only on the key; compute each known key once instead of
# starting shasum and jq on every reset and add_claim call.
DIFF_HASH_ENG1=$(printf 'diff --git a/ENG-1 b/ENG-1\n+change ENG-1\n' | shasum -a 256 | cut -c1-16)
DIFF_HASH_ENG2=$(printf 'diff --git a/ENG-2 b/ENG-2\n+change ENG-2\n' | shasum -a 256 | cut -c1-16)
DIFF_HASH_ENG3=$(printf 'diff --git a/ENG-3 b/ENG-3\n+change ENG-3\n' | shasum -a 256 | cut -c1-16)
# add_claim KEY PR HEAD SINCE [LABEL_AT]
add_claim() {
  local key=$1 pr=$2 head=$3 since=$4 label_at=${5:-} hash
  mkdir -p "$SF/state/claims/test-app/$key"
  printf 'diff --git a/%s b/%s\n+change %s\n' "$key" "$key" "$key" > "$STUB_CTRL/pr-$pr.diff"
  case "$key" in
    ENG-1) hash=$DIFF_HASH_ENG1;;
    ENG-2) hash=$DIFF_HASH_ENG2;;
    ENG-3) hash=$DIFF_HASH_ENG3;;
    *) hash=$(shasum -a 256 < "$STUB_CTRL/pr-$pr.diff" | cut -c1-16);;
  esac
  printf '%s' "$hash" > "$STUB_CTRL/pr-$pr.hash"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"merge-queue","prNumber":%s,"reviewApproved":true,"awaitingSince":"%s","awaitingDiffSha":"%s","awaitingPatchId":"pid%s","awaitingPatchShape":"shape%s","awaitingHead":"%s"}\n' \
    "$key" "$pr" "$since" "$hash" "$pr" "$pr" "$head" > "$SF/state/claims/test-app/$key/state.json"
  printf '%s' "$head" > "$STUB_CTRL/pr-$pr.head"
  printf 'open' > "$STUB_CTRL/pr-$pr.state"
  printf '["merge-approved"]' > "$STUB_CTRL/pr-$pr.labels"
  printf 'clean' > "$STUB_CTRL/pr-$pr.mergeable"
  if [ -n "$label_at" ]; then
    printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"%s"}]\n' "$label_at" > "$STUB_CTRL/events-$pr.json"
  fi
}
cand() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$T/candidates"; }
actions_reset() { rm -rf "$T/actions"; mkdir -p "$T/actions"; : > "$STUB_LOG.rerun"; : > "$STUB_LOG.cancel"; }
actions_run_obj() { # RID ATTEMPT STATUS CONCLUSION [HEAD]
  jq -cn --argjson id "$1" --argjson a "$2" --arg st "$3" --arg c "$4" --arg h "${5:-$BUILD_TIP}" '{id:$id,name:"CI",run_attempt:$a,status:$st,conclusion:(if $c=="" then null else $c end),head_sha:$h,created_at:"2026-01-01T00:00:00Z"}'
}
actions_set_runs() { # SHA RUN_OBJ...
  local sha=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, workflow_runs:.}' > "$T/actions/runs-$sha.raw"
}
actions_detail() { # RID ATTEMPT STATUS CONCLUSION [SEQ] [HEAD]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-} h=${6:-$BUILD_TIP}
  actions_run_obj "$rid" "$a" "$st" "$c" "$h" > "$T/actions/run-detail-$rid${n:+-$n}.json"
}
actions_job_obj() { # ID NAME STATUS CONCLUSION
  jq -cn --argjson id "$1" --arg name "$2" --arg st "$3" --arg c "$4" '{id:$id,name:$name,status:$st,conclusion:(if $c=="" then null else $c end)}'
}
actions_jobs() { # RID JOB_OBJ...
  local rid=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, jobs:.}' > "$T/actions/run-jobs-$rid.raw"
}
actions_log() { # JID TEXT
  printf '%s\n' "$2" > "$T/actions/job-log-$1.txt"
}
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


# recheck_setup / recheck_assert: fixture and four assertions shared by the re-verification cases in several suite files.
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

# finish_suite: print the suite result line and exit with its status.
finish_suite() {
  echo; echo "RESULT: $pass passed, $fail failed"
  [ "$fail" = 0 ]
}
