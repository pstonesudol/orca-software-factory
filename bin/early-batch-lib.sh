#!/bin/bash
# early-batch-lib.sh: shared state, cancellation and adoption helpers for early trial batches (testWhileWaiting).
# Sourced after lib.sh, diff-checks.sh, approval-diff.sh, merge-queue.sh and the forge layer. Every function here
# expects the current repository's globals (SF, POL, REPO_GH, BASE_BRANCH, PROJECT_SLUG, FORGE) from lib.sh.
# Records live under state/early-batch/<slug>.json, cancel markers under state/early-batch/cancel/<sha>.json and
# the poll timestamp under state/early-batch/<slug>.tick. A process holding that repository's merge-queue lock is
# the only writer or remover of its record; any process may write a cancel marker.

early_dir() { printf '%s/state/early-batch\n' "$SF"; }
early_record_file() { printf '%s/%s.json\n' "$(early_dir)" "${PROJECT_SLUG:-}"; }
early_cancel_dir() { printf '%s/cancel\n' "$(early_dir)"; }
early_cancel_file() { printf '%s/%s.json\n' "$(early_cancel_dir)" "$1"; }
early_tick_file() { printf '%s/%s.tick\n' "$(early_dir)" "${PROJECT_SLUG:-}"; }

# early_log_change MESSAGE: one output line and one log line for a real trial state change.
early_log_change() {
  echo "early-batch: $1"
  log "" early-batch "$1"
}

# early_record_valid FILE: true when FILE holds a readable record object with every required field and shape.
early_record_valid() {
  local f=$1
  [ -f "$f" ] && [ -r "$f" ] || return 1
  jq -e '
    type == "object" and
    (.repo | type) == "string" and (.repo | length) > 0 and
    (.base | type) == "string" and (.base | length) > 0 and
    (.baseTip | type) == "string" and (.baseTip | length) > 0 and
    (.state == "testing" or .state == "passed" or .state == "failed" or .state == "skipped") and
    (.branch | type) == "string" and
    (.sha | type) == "string" and
    (.startedAt | type) == "string" and
    (.considered | type) == "array" and
    all(.considered[]; type == "object" and (.key | type) == "string" and (.key | length) > 0 and
      (.pr | type) == "number" and .pr >= 1 and .pr == (.pr | floor) and
      (.head | type) == "string") and
    (.members | type) == "array" and
    all(.members[]; type == "object" and (.key | type) == "string" and (.key | length) > 0 and
      (.pr | type) == "number" and .pr >= 1 and .pr == (.pr | floor) and
      (.head | type) == "string") and
    ((has("capped") | not) or (.capped | type) == "boolean")
  ' "$f" >/dev/null 2>&1
}

# early_write_record JSON: replace this repository's record atomically.
early_write_record() {
  local json=$1 dir tmp
  dir=$(early_dir)
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp=$(mktemp "$dir/.record.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$json" > "$tmp" 2>/dev/null && mv -f "$tmp" "$(early_record_file)" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

# early_write_cancel REPO SHA BRANCH: write the cancel marker atomically (any process may do this).
early_write_cancel() {
  local repo=$1 sha=$2 branch=$3 dir f tmp at
  [ -n "$sha" ] || return 1
  dir=$(early_cancel_dir)
  mkdir -p "$dir" 2>/dev/null || return 1
  f=$(early_cancel_file "$sha")
  tmp=$(mktemp "$dir/.cancel.XXXXXX" 2>/dev/null) || return 1
  at=$(date -u +%FT%TZ)
  if jq -cn --arg repo "$repo" --arg sha "$sha" --arg branch "$branch" --arg at "$at" \
      '{repo:$repo,sha:$sha,branch:$branch,at:$at}' > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

# early_cancel_tick REPO SHA BRANCH: one retry of cancelling every unfinished run on SHA and deleting BRANCH.
# Sets EARLY_CANCEL_RUN_COUNT to the number of runs listed when the run list was read. Returns 0 when the run list
# was read and every listed run is completed, 1 otherwise. Never waits and never writes a cancel marker.
early_cancel_tick() {
  local repo=$1 sha=$2 branch=$3 out rc n id st unfinished=0
  EARLY_CANCEL_RUN_COUNT=""
  out=$(cr_commit_runs "$repo" "$sha" 2>/dev/null); rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    n=$(printf '%s' "$out" | jq 'length' 2>/dev/null) || n=""
    if [[ "$n" =~ ^[0-9]+$ ]]; then
      EARLY_CANCEL_RUN_COUNT=$n
      while IFS=$'\t' read -r id st; do
        [ -n "$id" ] || continue
        if [ "$st" != completed ]; then
          unfinished=$((unfinished + 1))
          cr_cancel_run "$repo" "$id" >/dev/null 2>&1 || true
        fi
      done < <(printf '%s' "$out" | jq -r '.[] | [(.id|tostring),(.status // "")] | @tsv' 2>/dev/null)
    fi
  fi
  if [ -n "$branch" ]; then
    cr_delete_branch "$repo" "$branch" >/dev/null 2>&1 || true
  fi
  [ -n "$EARLY_CANCEL_RUN_COUNT" ] && [ "$unfinished" -eq 0 ]
}

# early_void SHA BRANCH REPO: write the cancel marker first, then try once without waiting to cancel every
# unfinished run on SHA and delete BRANCH. Always returns 0.
early_void() {
  local sha=$1 branch=$2 repo=$3
  [ -n "$sha" ] || return 0
  [ -n "$repo" ] || repo=${REPO_GH:-}
  early_write_cancel "$repo" "$sha" "$branch" >/dev/null 2>&1 || true
  early_cancel_tick "$repo" "$sha" "$branch" >/dev/null 2>&1 || true
  return 0
}

# early_yield: called under the repository's merge-queue lock right after a merge takes it and before wait_ci.
# Returns at once with no forge call when state/early-batch is absent or the forge is not GitHub. For this repository
# it voids and removes the record whatever its state; for another GitHub repository it voids only a testing record.
early_yield() {
  local dir f rec sha branch repo state slug other_repo
  dir=$(early_dir)
  [ -d "$dir" ] || return 0
  [ "${FORGE:-github}" = github ] || return 0
  f=$(early_record_file)
  if [ -f "$f" ]; then
    rec=$(cat "$f" 2>/dev/null) || rec=""
    sha=$(printf '%s' "$rec" | jq -r 'if (.sha|type)=="string" then .sha else empty end' 2>/dev/null) || sha=""
    branch=$(printf '%s' "$rec" | jq -r 'if (.branch|type)=="string" then .branch else empty end' 2>/dev/null) || branch=""
    repo=$(printf '%s' "$rec" | jq -r 'if (.repo|type)=="string" and length>0 then .repo else empty end' 2>/dev/null) || repo=""
    [ -n "$repo" ] || repo=${REPO_GH:-}
    if [[ "$sha" =~ ^[0-9a-f]+$ ]]; then
      early_void "$sha" "$branch" "$repo" >/dev/null 2>&1 || true
    fi
    rm -f "$f" 2>/dev/null || true
  fi
  while IFS=$'\t' read -r slug other_repo; do
    [ -n "$slug" ] || continue
    [ "$slug" != "${PROJECT_SLUG:-}" ] || continue
    f="$dir/$slug.json"
    [ -f "$f" ] || continue
    rec=$(cat "$f" 2>/dev/null) || continue
    state=$(printf '%s' "$rec" | jq -r 'if (.state|type)=="string" then .state else empty end' 2>/dev/null) || state=""
    [ "$state" = testing ] || continue
    repo=$(printf '%s' "$rec" | jq -r 'if (.repo|type)=="string" then .repo else empty end' 2>/dev/null) || repo=""
    [ "$repo" = "$other_repo" ] || continue
    sha=$(printf '%s' "$rec" | jq -r 'if (.sha|type)=="string" then .sha else empty end' 2>/dev/null) || sha=""
    branch=$(printf '%s' "$rec" | jq -r 'if (.branch|type)=="string" then .branch else empty end' 2>/dev/null) || branch=""
    if [[ "$sha" =~ ^[0-9a-f]+$ ]]; then
      early_void "$sha" "$branch" "$repo" >/dev/null 2>&1 || true
    fi
  done < <(jq -r '
    .repositories // {} | to_entries[]
    | select((.value.forge // "github") == "github")
    | [
        ((.value.slug // ((.value.github // "") | split("/")[-1] | ascii_downcase)) | tostring),
        ((.value.github // "") | tostring)
      ] | @tsv
  ' "$POL" 2>/dev/null)
  return 0
}

# early_judge_sha SHA [retry]: judge the batch commit SHA with the batch checksRe and requiredCheckCount overrides in
# a subshell. Prints pass, or fail:<reason>, pending:<reason> or error:<reason>.
early_judge_sha() {
  local sha=$1 mode=${2:-once}
  (
    local cfg ov_re ov_count out rc lines ctx st
    cfg=$(batch_config 2>/dev/null) || cfg=""
    ov_re=$(printf '%s' "$cfg" | jq -r 'if (.checksRe|type)=="string" and (.checksRe|length)>0 then .checksRe else empty end' 2>/dev/null)
    # shellcheck disable=SC2034 # read by checks_by_name from bin/lib.sh
    if [ -n "$ov_re" ]; then CHECKS_RE="$ov_re"; fi
    ov_count=$(printf '%s' "$cfg" | jq -r 'if (.requiredCheckCount|type)=="number" and .requiredCheckCount>=1 and .requiredCheckCount==(.requiredCheckCount|floor) then (.requiredCheckCount|floor|tostring) else empty end' 2>/dev/null)
    # shellcheck disable=SC2034 # read by checks_ok from bin/lib.sh
    if [ -n "$ov_count" ]; then REQUIRED_COUNT="$ov_count"; fi
    if [ "$mode" = retry ]; then
      out=$(retry cr_commit_checks "$R" "$sha" 2>/dev/null); rc=$?
    else
      out=$(cr_commit_checks "$R" "$sha" 2>/dev/null); rc=$?
    fi
    local cstate cmsg sstate smsg
    if [ $rc -ne 0 ] || ! printf '%s' "$out" | jq -e 'type=="array"' >/dev/null 2>&1; then
      cstate=error; cmsg="could not read required checks on ${sha:0:12}"
    else
      lines=$(printf '%s' "$out" | checks_by_name)
      if printf '%s\n' "$lines" | grep -q $'^fail\t'; then
        cstate=fail; cmsg="CI failed: $(checks_brief "$lines")"
      elif checks_ok "$lines"; then
        cstate=pass; cmsg=""
      else
        cstate=pending; cmsg="CI pending: $(checks_brief "$lines")"
      fi
    fi
    sstate=pass; smsg=""
    ctx=$(pre_merge_status)
    if [ -n "$ctx" ]; then
      if [ "$mode" = retry ]; then
        st=$(retry cr_commit_status "$R" "$sha" "$ctx" 2>/dev/null); rc=$?
      else
        st=$(cr_commit_status "$R" "$sha" "$ctx" 2>/dev/null); rc=$?
      fi
      if [ $rc -ne 0 ]; then
        sstate=error; smsg="could not read commit status $ctx on ${sha:0:12}"
      else
        case "$st" in
          pass) ;;
          fail) sstate=fail; smsg="preMergeStatus $ctx failed on ${sha:0:12}";;
          pending) sstate=pending; smsg="preMergeStatus $ctx is still pending on ${sha:0:12}";;
          none) sstate=pending; smsg="preMergeStatus $ctx is missing on ${sha:0:12}";;
          *) sstate=error; smsg="unexpected commit status state $st on ${sha:0:12}";;
        esac
      fi
    fi
    if [ "$cstate" = fail ]; then printf 'fail:%s\n' "$cmsg"; return 0; fi
    if [ "$sstate" = fail ]; then printf 'fail:%s\n' "$smsg"; return 0; fi
    if [ "$cstate" = error ]; then printf 'error:%s\n' "$cmsg"; return 0; fi
    if [ "$sstate" = error ]; then printf 'error:%s\n' "$smsg"; return 0; fi
    if [ "$cstate" = pending ]; then printf 'pending:%s\n' "$cmsg"; return 0; fi
    if [ "$sstate" = pending ]; then printf 'pending:%s\n' "$smsg"; return 0; fi
    printf 'pass\n'
  )
}

# _early_take_fail REC SHA BRANCH REPO FILE: void the record and return 1. Sets no take variables.
_early_take_fail() {
  local rec=$1 sha=$2 branch=$3 repo=$4 file=$5
  if [ -z "$sha" ] && [ -n "$rec" ]; then
    sha=$(printf '%s' "$rec" | jq -r 'if (.sha|type)=="string" then .sha else empty end' 2>/dev/null) || sha=""
  fi
  if [ -z "$branch" ] && [ -n "$rec" ]; then
    branch=$(printf '%s' "$rec" | jq -r 'if (.branch|type)=="string" then .branch else empty end' 2>/dev/null) || branch=""
  fi
  if [ -z "$repo" ] && [ -n "$rec" ]; then
    repo=$(printf '%s' "$rec" | jq -r 'if (.repo|type)=="string" and length>0 then .repo else empty end' 2>/dev/null) || repo=""
  fi
  [ -n "$repo" ] || repo=${REPO_GH:-}
  if [[ "$sha" =~ ^[0-9a-f]+$ ]]; then
    early_void "$sha" "$branch" "$repo" >/dev/null 2>&1 || true
  fi
  rm -f "$file" 2>/dev/null || true
  return 1
}

# early_take BASE_TIP ITEM...: called by bin/merge-batch.sh under the merge-queue lock. Each ITEM is KEY:PR:HEAD.
# Succeeds only when the switch is on, the record is passed, no cancel marker names its sha, repo, base branch and
# base tip match, the member set equals the given set exactly and a fresh single read shows the required checks and
# any preMergeStatus passing on the sha. On success, removes the record and sets EARLY_TAKE_SHA, EARLY_TAKE_BRANCH
# and EARLY_TAKE_ORDER (newline-separated KEY<TAB>PR<TAB>HEAD in tested order). On any mismatch or failed read it
# voids the record and returns 1.
early_take() {
  local base_tip=$1; shift
  local f rec sha branch repo rbase rbase_tip state given_sorted member_sorted item result
  EARLY_TAKE_SHA=""; EARLY_TAKE_BRANCH=""; EARLY_TAKE_ORDER=""
  f=$(early_record_file)
  [ -f "$f" ] || return 1
  rec=$(cat "$f" 2>/dev/null) || rec=""
  if [ -z "$rec" ]; then
    rm -f "$f" 2>/dev/null || true
    return 1
  fi
  if ! early_batch_enabled; then
    _early_take_fail "$rec" "" "" "" "$f"
    return 1
  fi
  if ! early_record_valid "$f"; then
    _early_take_fail "$rec" "" "" "" "$f"
    return 1
  fi
  sha=$(printf '%s' "$rec" | jq -r '.sha' 2>/dev/null) || sha=""
  branch=$(printf '%s' "$rec" | jq -r '.branch' 2>/dev/null) || branch=""
  repo=$(printf '%s' "$rec" | jq -r '.repo' 2>/dev/null) || repo=""
  rbase=$(printf '%s' "$rec" | jq -r '.base' 2>/dev/null) || rbase=""
  rbase_tip=$(printf '%s' "$rec" | jq -r '.baseTip' 2>/dev/null) || rbase_tip=""
  state=$(printf '%s' "$rec" | jq -r '.state' 2>/dev/null) || state=""
  if [ "$state" != passed ] || [ "$repo" != "$REPO_GH" ] || [ "$rbase" != "$BASE_BRANCH" ] || [ "$rbase_tip" != "$base_tip" ]; then
    _early_take_fail "$rec" "$sha" "$branch" "$repo" "$f"
    return 1
  fi
  if [[ ! "$sha" =~ ^[0-9a-f]+$ ]] || [ -z "$branch" ]; then
    _early_take_fail "$rec" "$sha" "$branch" "$repo" "$f"
    return 1
  fi
  if [ -f "$(early_cancel_file "$sha")" ]; then
    _early_take_fail "$rec" "$sha" "$branch" "$repo" "$f"
    return 1
  fi
  given_sorted=$(for item in "$@"; do printf '%s\n' "$item"; done | LC_ALL=C sort)
  member_sorted=$(printf '%s' "$rec" | jq -r '.members[] | "\(.key):\(.pr):\(.head)"' 2>/dev/null | LC_ALL=C sort) || member_sorted=""
  if [ -z "$given_sorted" ] || [ "$given_sorted" != "$member_sorted" ]; then
    _early_take_fail "$rec" "$sha" "$branch" "$repo" "$f"
    return 1
  fi
  result=$(early_judge_sha "$sha" once)
  if [ "$result" != pass ]; then
    _early_take_fail "$rec" "$sha" "$branch" "$repo" "$f"
    return 1
  fi
  rm -f "$f" 2>/dev/null || true
  # shellcheck disable=SC2034 # read by bin/merge-batch.sh after early_take returns
  EARLY_TAKE_SHA=$sha
  # shellcheck disable=SC2034 # read by bin/merge-batch.sh after early_take returns
  EARLY_TAKE_BRANCH=$branch
  # shellcheck disable=SC2034 # read by bin/merge-batch.sh after early_take returns
  EARLY_TAKE_ORDER=$(printf '%s' "$rec" | jq -r '.members[] | [.key, (.pr|tostring), .head] | @tsv' 2>/dev/null)
  return 0
}

# early_spared_branches: print the branches of this repository's testing and passed records that have no cancel
# marker, one per line. An unreadable record is never spared.
early_spared_branches() {
  local dir f rec repo state branch sha
  dir=$(early_dir)
  [ -d "$dir" ] || return 0
  for f in "$dir"/*.json; do
    [ -f "$f" ] || continue
    early_record_valid "$f" || continue
    rec=$(cat "$f" 2>/dev/null) || continue
    repo=$(printf '%s' "$rec" | jq -r '.repo' 2>/dev/null) || continue
    [ "$repo" = "${REPO_GH:-}" ] || continue
    state=$(printf '%s' "$rec" | jq -r '.state' 2>/dev/null) || continue
    case "$state" in testing|passed) ;; *) continue;; esac
    branch=$(printf '%s' "$rec" | jq -r '.branch' 2>/dev/null) || continue
    sha=$(printf '%s' "$rec" | jq -r '.sha' 2>/dev/null) || continue
    [ -n "$branch" ] || continue
    [ -n "$sha" ] || continue
    [ -f "$(early_cancel_file "$sha")" ] && continue
    printf '%s\n' "$branch"
  done
  return 0
}
