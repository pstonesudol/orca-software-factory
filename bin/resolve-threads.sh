#!/bin/bash
# resolve-threads.sh KEY PR --fixed FILE
# Resolves a review thread only when the worker names it in FILE (one FIXED-THREAD: <thread id or path:line> line
# each, read from the worker's reply). A name is the thread's id, or a path:line that matches exactly one open
# thread. A bare path (an entry with a "/" and no ":line" suffix) never resolves a thread and is always refused. A
# path:line that matches no open thread or more than one is also refused. A refused name is reported, without
# touching that thread, while every other named thread is still resolved; a refusal makes the whole run exit
# nonzero. An id-shaped entry that matches no open thread (most often because it was already resolved on an earlier
# run, or a stray leftover name) is reported as unmatched instead, without failing the run, the same as a stale
# --fixed entry always has. Never resolves a thread whose first comment is not from a bot, or is from the
# signed-in owner account. Never resolves a thread with a reply from a person: the factory posts from the owner's
# own account, so login cannot tell the two apart, and any non-bot reply whose text does not end with "Authored by
# AI" counts as a person's. A thread whose replies could not all be read (a failed read, or more reply pages than
# the forge function fetched) stays open and is reported instead of being resolved on incomplete data. A thread that
# is not named at all stays open and is listed in the output. Posts one pull request comment listing what it
# resolved and why, only when something was resolved. A failed read, resolve call or comment post leaves the
# affected threads open and exits nonzero; a failed summary comment is saved under the claim and posted on the next
# run, even when no thread is still open. A forge or instance with no resolve route is skipped with one log line
# and exit 0, after posting any summary for threads already resolved in the run. Re-running after a successful run
# resolves nothing (already-resolved threads are dropped before matching) and posts no comment.
. "$(dirname "$0")/lib.sh"

usage() { echo "usage: resolve-threads.sh KEY PR --fixed FILE" >&2; exit 2; }

K=${1:-}; PR=${2:-}
[ -n "$K" ] && [ -n "$PR" ] || usage
shift 2
FIXED=""
while [ $# -gt 0 ]; do
  case "$1" in
    --fixed) [ -n "${2:-}" ] || usage; FIXED=$2; shift 2;;
    *) usage;;
  esac
done
[[ "$PR" =~ ^[0-9]+$ ]] || usage
[ -n "$FIXED" ] || usage
[ -r "$FIXED" ] || { echo "resolve-threads.sh: cannot read --fixed file: $FIXED" >&2; exit 2; }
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

FIXED_JSON=$(jq -R -s 'split("\n") | map(sub("^\\s*FIXED-THREAD:\\s*"; "") | sub("\\s+$"; "") | select(length>0))' < "$FIXED") || { echo "resolve-threads.sh: could not read --fixed file: $FIXED" >&2; exit 1; }

RESULT=$(jq -c -n --argjson open "$OPEN" --argjson fixed "$FIXED_JSON" --arg owner "$OWNER" '
  def category($e):
    if ($e | test("^.*:[0-9]+$")) then "pathline"
    elif ($e | test("/")) then "barepath"
    else "id" end;
  def by_name($e):
    if (category($e) == "pathline") then
      ($e | capture("^(?<p>.*):(?<ln>[0-9]+)$")) as $c
      | [$open[] | select(.path != null and .path == $c.p and .line != null and (.line|tostring) == $c.ln)]
    else
      [$open[] | select(.id == $e)]
    end;
  ($fixed | map({entry: ., cat: category(.), matches: by_name(.)})) as $lookups
  | {
      refused: ([$lookups[] | select((.cat == "pathline" and (.matches|length) != 1) or .cat == "barepath") | {
        entry: .entry,
        reason: (
          if .cat == "barepath" then "a bare path never resolves a thread, name a thread id or path:line"
          elif (.matches|length) == 0 then "matches no open thread"
          else "matches more than one open thread" end)
      }]),
      unmatched: ([$lookups[] | select(.cat == "id" and (.matches|length) == 0) | .entry]),
      decided: ($open | map(
        . as $t
        | (([$lookups[] | select((.matches|length) == 1 and .matches[0].id == $t.id)] | length) > 0) as $named
        | ((.replies // []) | any(. as $r | ($r.authorIsBot|not) and (($r.body // "") | endswith("Authored by AI") | not))) as $humanreply
        | (
            if ($t.authorIsBot|not) then "human-authored thread, never resolved"
            elif ($t.author == $owner) then "the signed-in account own thread, never resolved"
            elif ($named|not) then "not named as fixed, left open"
            elif ($t.repliesOk|not) then "could not read every reply, name it again once they can be read"
            elif $humanreply then "a person replied to this thread, never resolved"
            else null end
          ) as $refuse
        | { id: $t.id, path: $t.path, line: $t.line, author: $t.author, resolve: ($refuse == null), reason: ($refuse // "named as fixed by the maintenance worker") }
      ))
    }
') || { echo "resolve-threads.sh: could not match the review threads of PR $PR" >&2; exit 1; }
DECIDED=$(printf '%s' "$RESULT" | jq -c '.decided')
REFUSED=$(printf '%s' "$RESULT" | jq -c '.refused')
UNMATCHED=$(printf '%s' "$RESULT" | jq -c '.unmatched')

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
N_REFUSED=$(printf '%s' "$REFUSED" | jq 'length')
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
printf '%s' "$REFUSED" | jq -r '.[] | "  --fixed entry refused (" + .reason + "): " + .entry'
printf '%s' "$UNMATCHED" | jq -r '.[] | "  --fixed entry matched no open thread: " + .'

if [ "$UNSUPPORTED" = 1 ] && [ "$N_RESOLVED" -eq 0 ] && [ "$N_FAILED" -eq 0 ]; then
  log "$K" resolve-threads "$MSG"
  [ "$N_REFUSED" -eq 0 ] || exit 1
  exit 0
fi
SUMMARY="resolved $N_RESOLVED thread(s) on PR $PR"
[ "$N_FAILED" -gt 0 ] && SUMMARY="$SUMMARY, failed to resolve $N_FAILED thread(s)"
[ "$N_REFUSED" -gt 0 ] && SUMMARY="$SUMMARY, refused $N_REFUSED --fixed entry(s)"
[ "$UNSUPPORTED" = 1 ] && SUMMARY="$SUMMARY; $MSG"
log "$K" resolve-threads "$SUMMARY"
[ "$N_FAILED" -eq 0 ] && [ "$N_REFUSED" -eq 0 ] || exit 1
exit 0
