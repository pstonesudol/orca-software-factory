#!/bin/bash
# resolve-threads.sh KEY PR [--since SHA] [--fixed FILE]
# Resolves every open review thread that a verified fix addressed: a thread whose path is among the files changed
# since SINCE (the head the last review was posted for, read from the claim's reviewPostedHead when --since is not
# given), or a thread named in the --fixed file (one FIXED-THREAD: <thread id or path:line> per line, read from the
# worker's reply). Never resolves a thread whose first comment is not from a bot, or is from the signed-in owner
# account, or a thread it cannot match. Posts one pull request comment listing what it resolved and why, only when
# something was resolved. A failed read, resolve call or comment post leaves the affected threads open and exits
# nonzero; a forge or instance with no resolve route is skipped with one log line and exit 0. Re-running after a
# successful run resolves nothing (already-resolved threads are dropped before matching) and posts no comment.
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

FILES=""
if [ -n "$SINCE" ]; then
  HEADJSON=$(retry cr_view "$R" "$PR" headSha) || { echo "resolve-threads.sh: cannot read the head of PR $PR" >&2; exit 1; }
  HEAD=$(printf '%s' "$HEADJSON" | jq -r '.headSha // empty')
  [ -n "$HEAD" ] || { echo "resolve-threads.sh: PR $PR's head is missing from the response" >&2; exit 1; }
  FILES=$(retry cr_compare_files "$R" "$SINCE" "$HEAD") || { echo "resolve-threads.sh: cannot read the files changed since $SINCE for PR $PR" >&2; exit 1; }
else
  echo "resolve-threads.sh: no --since value and no reviewPostedHead on the claim; only named threads can be matched"
fi
FILES_JSON=$(printf '%s\n' "$FILES" | jq -R -s 'split("\n") | map(select(length>0))')

FIXED_JSON='[]'
[ -n "$FIXED" ] && FIXED_JSON=$(jq -R -s 'split("\n") | map(sub("^\\s*FIXED-THREAD:\\s*"; "") | sub("\\s+$"; "") | select(length>0))' < "$FIXED")

RESULT=$(jq -c -n --argjson open "$OPEN" --argjson files "$FILES_JSON" --argjson fixed "$FIXED_JSON" --arg owner "$OWNER" '
  def entry_matches($t; $e):
    ($e == $t.id) or
    (($t.path != null) and ($e == $t.path)) or
    (($t.path != null) and ($t.line != null) and
      ($e | test("^(.*):([0-9]+)$")) and
      ($e | capture("^(?<p>.*):(?<ln>[0-9]+)$") | .p == $t.path and .ln == ($t.line|tostring)));
  {
    decided: ($open | map(
      . as $t
      | (($t.path != null) and (($files | index($t.path)) != null)) as $filematch
      | ($fixed | any(. as $e | entry_matches($t; $e))) as $namedmatch
      | ($filematch or $namedmatch) as $candidate
      | (
          if ($t.authorIsBot|not) then "human-authored thread, never resolved"
          elif ($t.author == $owner) then "the signed-in account own thread, never resolved"
          elif (($t.path == null) and ($namedmatch|not)) then "no path to match against and not named"
          elif ($candidate|not) then "unmatched: not in the changed files and not named"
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

if [ "$UNSUPPORTED" = 1 ]; then
  MSG="forge $FORGE has no route to resolve review threads on PR $PR; left $UNSUPPORTED_LEFT matched thread(s) open: $UNSUPPORTED_NAMES"
  log "$K" resolve-threads "$MSG"
  echo "$MSG"
  exit 0
fi

N_RESOLVED=$(printf '%s' "$RESOLVED" | jq 'length')
N_FAILED=$(printf '%s' "$FAILED" | jq 'length')
if [ "$N_RESOLVED" -gt 0 ]; then
  BODY="$TMP/resolve-threads-$K-$PR.md"
  {
    echo "## Review threads resolved"
    echo
    printf '%s' "$RESOLVED" | jq -r '.[] | "- " + (if .path then "`" + .path + (if .line then ":" + (.line|tostring) else "" end) + "`" else "thread `" + .id + "`" end) + ": " + .reason'
    if [ "$N_FAILED" -gt 0 ]; then
      echo
      echo "Could not resolve (left open):"
      printf '%s' "$FAILED" | jq -r '.[] | "- " + (if .path then "`" + .path + (if .line then ":" + (.line|tostring) else "" end) + "`" else "thread `" + .id + "`" end)'
    fi
    echo
    echo "Authored by AI"
  } > "$BODY"
  if grep -q -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' "$BODY"; then
    echo "resolve-threads.sh: em dash found in the comment body, refusing to post" >&2
    exit 1
  fi
  retry cr_comment "$R" "$PR" --body-file "$BODY" >/dev/null || { echo "resolve-threads.sh: could not post the summary comment on PR $PR" >&2; exit 1; }
fi

echo "resolved $N_RESOLVED thread(s) on PR $PR"
printf '%s' "$RESOLVED" | jq -r '.[] | "  resolved " + (.path // ("thread " + .id)) + ": " + .reason'
printf '%s' "$DECIDED" | jq -r '.[] | select(.resolve|not) | "  left open (" + .reason + "): " + (.path // ("thread " + .id))'
printf '%s' "$FAILED" | jq -r '.[] | "  failed to resolve " + (.path // ("thread " + .id)) + "; left open"'
printf '%s' "$UNMATCHED_FIXED" | jq -r '.[] | "  --fixed entry matched no open thread: " + .'

SUMMARY="resolved $N_RESOLVED thread(s) on PR $PR"
[ "$N_FAILED" -gt 0 ] && SUMMARY="$SUMMARY, failed to resolve $N_FAILED thread(s)"
log "$K" resolve-threads "$SUMMARY"
[ "$N_FAILED" -eq 0 ] || exit 1
exit 0
