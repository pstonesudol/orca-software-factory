#!/bin/bash
# resolve-threads.sh KEY PR [--since SHA] [--fixed FILE]
# Resolves every open review thread that a verified fix addressed: a thread whose path was changed by one of the fix's
# own commits since SINCE (the head the last review was posted for, read from the claim's reviewPostedHead when
# --since is not given) AND whose first comment was raised against SINCE or an earlier commit (the thread's original
# commit must be SINCE or an ancestor of it), or a thread named in the --fixed file (one FIXED-THREAD: <thread id or
# path:line> per line, read from the worker's reply). A thread raised after SINCE, or whose original commit is
# unknown, is never resolved by a file match and needs a --fixed entry. The fix's changed files are read from the
# local git history as the files touched by non-merge commits in SINCE..HEAD that are not reachable from the base
# branch head, parsed straight from raw NUL-delimited git output into JSON before sorting or matching so non-ASCII
# and newline-containing filenames match exactly: commits already on the base branch and base
# merges never count, so a base-only update or a conflict resolution in a base merge resolves nothing unless the
# worker names the thread in --fixed. Matching is per file: every open bot thread on a touched file raised at or
# before SINCE is a candidate. Never resolves a thread whose first comment is not from a bot, or is from the
# signed-in owner account, or a thread it cannot match. Posts one pull request comment listing what it resolved and
# why, only when something was resolved. A failed read, resolve call or comment post leaves the affected threads open
# and exits nonzero; a failed summary comment is saved under the claim and posted on the next run, even when no
# thread is still open. A forge or instance with no resolve route is skipped with one log line and exit 0, after
# posting any summary for threads already resolved in the run. Re-running after a successful run resolves nothing
# (already-resolved threads are dropped before matching) and posts no comment.
. "$(dirname "$0")/lib.sh"

usage() { echo "usage: resolve-threads.sh KEY PR [--since SHA] [--fixed FILE]" >&2; exit 2; }

K=${1:-}; PR=${2:-}
[ -n "$K" ] && [ -n "$PR" ] || usage
shift 2
SINCE=""; FIXED=""
while [ $# -gt 0 ]; do
  case "$1" in
    --since) [ -n "${2:-}" ] || usage; SINCE=$2; shift 2;;
    --fixed) [ -n "${2:-}" ] || usage; FIXED=$2; shift 2;;
    *) usage;;
  esac
done
[[ "$PR" =~ ^[0-9]+$ ]] || usage
if [ -n "$FIXED" ]; then [ -r "$FIXED" ] || { echo "resolve-threads.sh: cannot read --fixed file: $FIXED" >&2; exit 2; }; fi
R=$REPO_GH

# lib.sh's own retry() short-circuits only on exit 3 (a different, GitLab-checks-specific meaning); reusing it
# unchanged for cr_resolve_thread would spend three extra attempts retrying a permanent "this forge has no resolve
# route" result and then report it as a generic failure (exit 1), losing the FG_RESOLVE_UNSUPPORTED signal this
# script needs to stop the whole run cleanly instead of failing it.
resolve_retry() {
  local n=0 rc
  until "$@"; do
    rc=$?
    { [ "$rc" = 3 ] || [ "$rc" = "$FG_RESOLVE_UNSUPPORTED" ]; } && return "$rc"
    n=$((n + 1)); [ "$n" -ge 4 ] && return 1
    [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5
  done
}

OWNER=$(retry cr_whoami "$R") || { echo "resolve-threads.sh: cannot read the signed-in account for $R" >&2; exit 1; }
[ -n "$OWNER" ] || { echo "resolve-threads.sh: the signed-in account for $R is empty" >&2; exit 1; }

THREADS=$(retry cr_list_review_threads "$R" "$PR") || { echo "resolve-threads.sh: cannot read the review threads of PR $PR" >&2; exit 1; }
printf '%s' "$THREADS" | jq -e 'type=="array"' >/dev/null 2>&1 || { echo "resolve-threads.sh: cannot parse the review threads of PR $PR" >&2; exit 1; }
OPEN=$(printf '%s' "$THREADS" | jq -c '[.[] | select(.isResolved|not)]')

if [ -z "$SINCE" ]; then
  CF="$(claim_dir "$K")/state.json"
  [ -f "$CF" ] && SINCE=$(jq -r '.reviewPostedHead // empty' "$CF" 2>/dev/null)
fi

CLAIM_D="$(claim_dir "$K")"
PENDING="$CLAIM_D/resolve-threads-$PR.pending.md"
if [ -f "$PENDING" ]; then
  if retry cr_comment "$R" "$PR" --body-file "$PENDING" >/dev/null; then
    rm -f "$PENDING"
    echo "posted the pending summary comment from an earlier run on PR $PR"
  else
    echo "resolve-threads.sh: could not post the pending summary comment on PR $PR" >&2
    exit 1
  fi
fi

# ensure_commit SHA REF LABEL: make SHA a local commit, fetching REF (or the sha itself) from origin only when the
# checkout does not already have it. A read that still fails exits the script so no thread is matched on partial data.
ensure_commit() {
  local sha=$1 ref=$2 label=$3
  git -C "$CHECKOUT" cat-file -e "$sha^{commit}" 2>/dev/null && return 0
  if [ -n "$ref" ]; then git -C "$CHECKOUT" fetch -q origin "$ref" >/dev/null 2>&1 || true; fi
  git -C "$CHECKOUT" cat-file -e "$sha^{commit}" 2>/dev/null && return 0
  git -C "$CHECKOUT" fetch -q origin "$sha" >/dev/null 2>&1 || true
  git -C "$CHECKOUT" cat-file -e "$sha^{commit}" 2>/dev/null && return 0
  echo "resolve-threads.sh: cannot read the $label commit $sha for PR $PR from $CHECKOUT" >&2
  return 1
}

FILES_JSON='[]'
if [ -n "$SINCE" ]; then
  HEADJSON=$(retry cr_view "$R" "$PR" headSha,headBranch) || { echo "resolve-threads.sh: cannot read the head of PR $PR" >&2; exit 1; }
  HEAD=$(printf '%s' "$HEADJSON" | jq -r '.headSha // empty')
  [ -n "$HEAD" ] || { echo "resolve-threads.sh: PR $PR's head is missing from the response" >&2; exit 1; }
  HEAD_BRANCH=$(printf '%s' "$HEADJSON" | jq -r '.headBranch // empty' 2>/dev/null) || HEAD_BRANCH=""
  HEAD_BRANCH=${HEAD_BRANCH:-factory/$K}
  BASE_TIP=$(retry cr_branch_tip "$R" "$BASE_BRANCH") || { echo "resolve-threads.sh: cannot read the head of base branch $BASE_BRANCH for PR $PR" >&2; exit 1; }
  [ -n "$BASE_TIP" ] || { echo "resolve-threads.sh: the head of base branch $BASE_BRANCH is empty for PR $PR" >&2; exit 1; }
  ensure_commit "$HEAD" "$HEAD_BRANCH" "PR head" || exit 1
  ensure_commit "$BASE_TIP" "$BASE_BRANCH" "base branch" || exit 1
  ensure_commit "$SINCE" "$HEAD_BRANCH" "reviewed head" || exit 1
  FILES_TMP="$TMP/resolve-threads-$K-$PR.files"
  git -C "$CHECKOUT" -c core.quotepath=false log -z --no-merges --pretty=format: --name-only "$SINCE..$HEAD" "^$BASE_TIP" > "$FILES_TMP" 2>/dev/null || { rm -f "$FILES_TMP"; echo "resolve-threads.sh: cannot read the files changed since $SINCE for PR $PR" >&2; exit 1; }
  FILES_JSON=$(jq -c -Rs 'split("\u0000") | map(select(length>0)) | unique' < "$FILES_TMP") || { rm -f "$FILES_TMP"; echo "resolve-threads.sh: could not parse the files changed since $SINCE for PR $PR" >&2; exit 1; }
  rm -f "$FILES_TMP"
  NEWER_RAW=$(git -C "$CHECKOUT" rev-list "$SINCE..$HEAD" 2>/dev/null) || { echo "resolve-threads.sh: cannot read the commits since $SINCE for PR $PR" >&2; exit 1; }
  NEWER_COMMITS=$(printf '%s\n' "$NEWER_RAW" | jq -R -s 'split("\n") | map(select(length>0))') || { echo "resolve-threads.sh: could not parse the commits since $SINCE for PR $PR" >&2; exit 1; }
  ALLOWED_COMMITS='[]'
  THREAD_COMMITS=$(printf '%s' "$OPEN" | jq -r '.[] | (.originalCommit // empty) | select(length>0)' 2>/dev/null | sort -u)
  while IFS= read -r tc; do
    [ -n "$tc" ] || continue
    if git -C "$CHECKOUT" cat-file -e "$tc^{commit}" 2>/dev/null && git -C "$CHECKOUT" merge-base --is-ancestor "$tc" "$SINCE" 2>/dev/null; then
      ALLOWED_COMMITS=$(printf '%s' "$ALLOWED_COMMITS" | jq -c --arg c "$tc" '. + [$c]') || { echo "resolve-threads.sh: could not record the original commit $tc for PR $PR" >&2; exit 1; }
    fi
  done <<< "$THREAD_COMMITS"
else
  NEWER_COMMITS='[]'
  ALLOWED_COMMITS='[]'
  echo "resolve-threads.sh: no --since value and no reviewPostedHead on the claim; only named threads can be matched"
fi
FIXED_JSON='[]'
[ -n "$FIXED" ] && FIXED_JSON=$(jq -R -s 'split("\n") | map(sub("^\\s*FIXED-THREAD:\\s*"; "") | sub("\\s+$"; "") | select(length>0))' < "$FIXED")

RESULT=$(jq -c -n --argjson open "$OPEN" --argjson files "$FILES_JSON" --argjson fixed "$FIXED_JSON" --argjson allowed "$ALLOWED_COMMITS" --argjson newer "$NEWER_COMMITS" --arg owner "$OWNER" '
  def entry_matches($t; $e):
    ($e == $t.id) or
    (($t.path != null) and ($e == $t.path)) or
    (($t.path != null) and ($t.line != null) and
      ($e | test("^(.*):([0-9]+)$")) and
      ($e | capture("^(?<p>.*):(?<ln>[0-9]+)$") | .p == $t.path and .ln == ($t.line|tostring)));
  {
    decided: ($open | map(
      . as $t
      | (($t.path != null) and (($files | index($t.path)) != null)) as $pathtouched
      | ((($t.originalCommit // "") != "") and (($allowed | index($t.originalCommit)) != null)) as $sinceok
      | ($pathtouched and $sinceok) as $filematch
      | ($fixed | any(. as $e | entry_matches($t; $e))) as $namedmatch
      | (
          if ($t.authorIsBot|not) then "human-authored thread, never resolved"
          elif ($t.author == $owner) then "the signed-in account own thread, never resolved"
          elif (($t.path == null) and ($namedmatch|not)) then "no path to match against and not named"
          elif ($namedmatch) then null
          elif ($pathtouched|not) then "unmatched: not in the changed files and not named"
          elif (($t.originalCommit // "") == "") then "thread has no original commit, name it with --fixed"
          elif ($sinceok|not) then
            if (($newer | index($t.originalCommit)) != null) then
              "thread was raised after the reviewed head, name it with --fixed"
            else
              "thread original commit is not at or before the reviewed head, name it with --fixed"
            end
          else null end
        ) as $refuse
      | {
          id: $t.id, path: $t.path, line: $t.line, author: $t.author,
          resolve: ($refuse == null),
          reason: (
            if $refuse != null then $refuse
            elif $filematch then "the fix changed `" + $t.path + "`"
            else "named as fixed by the maintenance worker" end)
        }
    )),
    unmatchedFixed: ($fixed | map(select(. as $e | (($open | any(. as $t | entry_matches($t; $e)))|not))))
  }
') || { echo "resolve-threads.sh: could not match the review threads of PR $PR" >&2; exit 1; }
DECIDED=$(printf '%s' "$RESULT" | jq -c '.decided')
UNMATCHED_FIXED=$(printf '%s' "$RESULT" | jq -c '.unmatchedFixed')

RESOLVED='[]'; FAILED='[]'; UNSUPPORTED=0; UNSUPPORTED_LEFT=0; UNSUPPORTED_NAMES=""
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  [ "$(printf '%s' "$entry" | jq -r '.resolve')" = true ] || continue
  NAME=$(printf '%s' "$entry" | jq -r 'if .path then .path + (if .line then ":" + (.line|tostring) else "" end) else .id end')
  if [ "$UNSUPPORTED" = 1 ]; then
    UNSUPPORTED_LEFT=$((UNSUPPORTED_LEFT + 1))
    UNSUPPORTED_NAMES="${UNSUPPORTED_NAMES:+$UNSUPPORTED_NAMES, }$NAME"
    continue
  fi
  ID=$(printf '%s' "$entry" | jq -r '.id')
  resolve_retry cr_resolve_thread "$R" "$PR" "$ID"; RC=$?
  case $RC in
    0) RESOLVED=$(printf '%s' "$RESOLVED" | jq -c --argjson e "$entry" '. + [$e]');;
    "$FG_RESOLVE_UNSUPPORTED") UNSUPPORTED=1; UNSUPPORTED_LEFT=1; UNSUPPORTED_NAMES=$NAME;;
    *) FAILED=$(printf '%s' "$FAILED" | jq -c --argjson e "$entry" '. + [$e]');;
  esac
done < <(printf '%s' "$DECIDED" | jq -c '.[]')

MSG=""
if [ "$UNSUPPORTED" = 1 ]; then
  MSG="forge $FORGE has no route to resolve review threads on PR $PR; left $UNSUPPORTED_LEFT matched thread(s) open: $UNSUPPORTED_NAMES"
  echo "$MSG"
fi

N_RESOLVED=$(printf '%s' "$RESOLVED" | jq 'length')
N_FAILED=$(printf '%s' "$FAILED" | jq 'length')
if [ "$N_RESOLVED" -gt 0 ]; then
  BODY="$TMP/resolve-threads-$K-$PR.md"
  {
    echo "## Review threads resolved"
    echo
    printf '%s' "$RESOLVED" | jq -r '.[] | "- " + (if .path then "`" + .path + (if .line then ":" + (.line|tostring) else "" end) + "`" else "thread `" + .id + "`" end) + ": " + .reason'
    if [ "$N_FAILED" -gt 0 ] || { [ "$UNSUPPORTED" = 1 ] && [ "$UNSUPPORTED_LEFT" -gt 0 ]; }; then
      echo
      echo "Could not resolve (left open):"
      [ "$N_FAILED" -gt 0 ] && printf '%s' "$FAILED" | jq -r '.[] | "- " + (if .path then "`" + .path + (if .line then ":" + (.line|tostring) else "" end) + "`" else "thread `" + .id + "`" end)'
      if [ "$UNSUPPORTED" = 1 ] && [ "$UNSUPPORTED_LEFT" -gt 0 ]; then
        echo "- forge $FORGE has no route to resolve review threads: $UNSUPPORTED_NAMES"
      fi
    fi
    echo
    echo "Authored by AI"
  } > "$BODY"
  # Sanitize the generated summary the same way review-comment.sh does before enforcing the dash restriction: a
  # filename containing an em or en dash is valid and must not abort after the threads were already resolved.
  sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$BODY" > "$BODY.clean" || { echo "resolve-threads.sh: could not sanitize the summary comment" >&2; exit 1; }
  mv "$BODY.clean" "$BODY" || { echo "resolve-threads.sh: could not sanitize the summary comment" >&2; exit 1; }
  if grep -q -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' "$BODY"; then
    echo "resolve-threads.sh: em dash found in the comment body, refusing to post" >&2
    exit 1
  fi
  mkdir -p "$CLAIM_D" || { echo "resolve-threads.sh: could not save the summary comment under $CLAIM_D" >&2; exit 1; }
  cp "$BODY" "$PENDING" || { echo "resolve-threads.sh: could not save the pending summary comment under $CLAIM_D" >&2; exit 1; }
  if ! retry cr_comment "$R" "$PR" --body-file "$BODY" >/dev/null; then
    echo "resolve-threads.sh: could not post the summary comment on PR $PR; saved it to post on the next run" >&2
    exit 1
  fi
  rm -f "$PENDING"
fi

echo "resolved $N_RESOLVED thread(s) on PR $PR"
printf '%s' "$RESOLVED" | jq -r '.[] | "  resolved " + (.path // ("thread " + .id)) + ": " + .reason'
printf '%s' "$DECIDED" | jq -r '.[] | select(.resolve|not) | "  left open (" + .reason + "): " + (.path // ("thread " + .id))'
printf '%s' "$FAILED" | jq -r '.[] | "  failed to resolve " + (.path // ("thread " + .id)) + "; left open"'
printf '%s' "$UNMATCHED_FIXED" | jq -r '.[] | "  --fixed entry matched no open thread: " + .'

if [ "$UNSUPPORTED" = 1 ] && [ "$N_RESOLVED" -eq 0 ] && [ "$N_FAILED" -eq 0 ]; then
  log "$K" resolve-threads "$MSG"
  exit 0
fi
SUMMARY="resolved $N_RESOLVED thread(s) on PR $PR"
[ "$N_FAILED" -gt 0 ] && SUMMARY="$SUMMARY, failed to resolve $N_FAILED thread(s)"
[ "$UNSUPPORTED" = 1 ] && SUMMARY="$SUMMARY; $MSG"
log "$K" resolve-threads "$SUMMARY"
[ "$N_FAILED" -eq 0 ] || exit 1
exit 0
