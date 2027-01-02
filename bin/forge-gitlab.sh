#!/bin/bash
# forge-gitlab.sh: the GitLab implementation of the cr_* functions in forge.sh, using glab 1.134.0. Sourced by forge.sh;
# call cr_* instead of these forge_gitlab_* functions directly, so FORGE_READONLY and the forge dispatch stay in one place.
# After this file, only this file, shim/glab and bin/nodash.sh (which the shim runs glab through) may run the glab command.
#
# Repository identifier: a full URL "https://<host>/<group[/sub]/project>". Every call in this file is "glab api",
# never a "glab mr"/"glab label" subcommand: glab 1.134.0's own "mr create" was confirmed live to inspect the current
# directory's own git remotes even when -R is given, and refuse with "none of the git remotes configured for this
# repository point to a known GitLab host" when none of them do (exactly the folder the Software Factory runs its
# scripts from: a GitHub checkout). "glab api ... --hostname" needs the host and the URL-encoded project path split
# out by hand (it resolves :fullpath from the current git directory too, which this file never relies on).
#
# Live-verified against glab 1.134.0 (GitLab 19.7.0-pre):
#   - "glab mr create -R <url>" refuses outright from a directory whose own git remotes do not include a GitLab one,
#     even though -R names the project explicitly; every write in this file goes through "glab api" instead, which
#     never consults local git state at all.
#   - "glab mr note create" defaults --resolvable to true, turning every posted comment into an unresolved discussion
#     thread; every comment in this file is posted through the notes endpoint directly ("glab api ... /notes"),
#     which has no such concept, instead of through that subcommand.
#   - read only, against the throwaway test project:
#   - "glab api ... --jq ..." does not exist in this version ("unknown flag: --jq"); every call here pipes its own raw
#     response into a separate jq instead, and checks glab's own exit status before doing so (never through a bare pipe,
#     which would silently replace glab's exit code with jq's).
#   - "glab api ... --paginate" with the default json output prints one complete JSON array literal per page, back to
#     back with no separator ("[...][...]"), which is not valid as one JSON document; "--output ndjson" instead prints
#     one array element per line across every page, which "jq -s" reassembles into a single array.
#   - "glab api ... --paginate" ignores per_page as a result cap: it always fetches every page. A cr_list caller that
#     passed --limit got that value used as the page size only, with every page still being fetched and returned.
#   - merge_requests/:iid notes are returned newest first by default; sort=asc&order_by=created_at is required for the
#     oldest-first order bin/merge.sh's "last approved review wins" logic depends on.
#   - a merge request's rebase_in_progress field reads back as null, not false, unless the request is made with
#     include_rebase_in_progress=true.
# FG_CHECKS_FATAL: forge_gitlab_checks' own exit code for a permanent result (a pipeline that has definitively ended
# with no jobs at all, most commonly an unverified account), never for a transient read failure. bin/lib.sh's retry()
# does not repeat this one exit code; bin/merge.sh's wait_ci stops at once on it instead of waiting out its ~40 minute
# budget, but keeps looping on every other nonzero exit (a dropped connection, a 403, and so on), the same as a
# GitHub outage always has. Chosen as 3 since nothing else in this file or retry()'s other callers (grep confirmed
# across bin/) ever returns or expects that exit code for anything else.
FG_CHECKS_FATAL=3
# FG_COMPARE_DIFF_REFUSED: forge_gitlab_compare_diff's own exit code for a permanent forge refusal to produce the
# comparison (GitLab marked a file collapsed or too_large, a file's diff is a binary marker, or the compare endpoint
# itself hit its own size limit, compare_timeout) -- a result that will never change on retry, as opposed to the
# plain exit 1 the same function returns for a real API or network error (an unreachable host, a bad response body,
# and so on), which can succeed on the next attempt. bin/merge.sh's gh_try checks for this exact code only when the
# call it just ran was cr_compare_diff, and stops retrying at once instead of spending its usual 3 attempts on a
# result that cannot change; base_only_carry_ok then voids the approval carry-over on it rather than retrying
# forever (PR 19 discussion r4941172543). Chosen as 2 since nothing else gh_try wraps (cr_view, cr_diff,
# cr_merge_base, cr_compare_files, cr_list_comments, cr_unresolved_threads, cr_comment) ever returns 2 for
# cr_compare_diff specifically; other forge-gitlab.sh functions reuse 2 for their own, unrelated meaning, which is
# safe because gh_try only treats it as permanent for cr_compare_diff by name, never for any other call it wraps.
FG_COMPARE_DIFF_REFUSED=2
_gl_split() { # REPO -> sets GL_HOST, GL_PROJECT, GL_ENC
  local rest="${1#https://}"; rest="${rest#http://}"
  GL_HOST="${rest%%/*}"; GL_PROJECT="${rest#*/}"
  GL_ENC=$(printf '%s' "$GL_PROJECT" | sed 's#/#%2F#g')
}
# _gl_get ENDPOINT -> the raw JSON body of one non-paginated GET, on stdout, on exit 0; glab's own combined stdout and
# stderr (so a caller can grep it, e.g. for "HTTP 404") on any nonzero exit. On success, stdout and stderr are kept
# strictly apart (stderr goes to a temp file, read only if glab failed): glab 1.134.0 can print a notice to stderr on
# an otherwise successful call (an update-available check, for one), and merging the two streams would corrupt the
# JSON on stdout on any call that happened to print one, silently, since nothing downstream would notice. Captures
# glab's own exit status with no pipe in between (a pipe into jq would silently hide a glab failure behind jq's own,
# usually successful, exit code). A caller must read this through its own command substitution, never a shared
# variable: command substitution runs in a subshell, so a variable this function set would never be visible back in
# the caller after it returns.
_gl_get() {
  local out rc errf err
  errf=$(mktemp "${TMPDIR:-/tmp}/glab-err.XXXXXX")
  out=$(glab api "$1" --hostname "$GL_HOST" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then printf '%s\n%s\n' "$out" "$err"; return $rc; fi
  printf '%s\n' "$out"
}
# _gl_get_all ENDPOINT -> one JSON array across every page of a paginated list endpoint, on stdout, on exit 0; the same
# combined-output-on-failure, stdout/stderr-kept-apart-on-success contract as _gl_get above. See the ndjson note above:
# --paginate's own default json output cannot be parsed as one document, so this always asks for ndjson and slurps the
# lines back into a single array; a failure to parse that (never expected, but checked instead of assumed) is returned
# as a failure too, never as an empty array.
_gl_get_all() {
  local out rc errf err res
  errf=$(mktemp "${TMPDIR:-/tmp}/glab-err.XXXXXX")
  out=$(glab api "$1" --hostname "$GL_HOST" --paginate --output ndjson 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then printf '%s\n%s\n' "$out" "$err"; return $rc; fi
  [ -n "$out" ] || { printf '[]\n'; return 0; }
  res=$(printf '%s' "$out" | jq -s '.'); rc=$?
  [ $rc -eq 0 ] || { echo "_gl_get_all: could not parse the paginated ndjson response from $1"; return $rc; }
  printf '%s\n' "$res"
}
# Every GitLab note (comment), merge request title/description and squash message this layer posts is scanned for a
# line that starts with "/": GitLab normalises note bodies by running and then stripping quick actions before saving
# them, and "/merge" is a built-in quick action that merges the merge request on its own. A leading space defeats the
# parser (a quick action is only recognised as the very first character of a line) while leaving the text visually
# unchanged. GitLab deletes every carriage return from a note before it looks for quick actions (extract_commands in
# lib/gitlab/quick_actions/extractor.rb calls content.delete!("\r")), so a line that reads "\r/merge" does not start
# with "/" as far as this sed is concerned, but GitLab itself sees a line starting with "/merge" and runs it. Quoted
# text pasted from an outsider (a CI log, an issue, another comment) can carry a bare \r, so this strips every \r
# first and only then adds the defeating leading space, on the now-plain text GitLab will actually see.
#
# Also rewrites em and en dashes to a plain hyphen. bin/nodash.sh used to do this, for every "glab mr"/"glab label"
# subcommand that posts text; now that every write in this file is a raw "glab api" call with a JSON body instead
# (see _gl_api below), nodash.sh never sees the subcommand names it used to match (api/user, not mr/create), so the
# same cleaning happens here, on every piece of text this file sends, not only the ones nodash.sh used to recognise.
_gl_safe_text() { # TEXT -> dash-cleaned, quick-action-neutralised copy on stdout
  printf '%s' "$1" | tr -d '\r' | sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' -e 's#^/# /#'
}
# _gl_api ENDPOINT METHOD JSON_BODY -> raw JSON response on stdout, on exit 0; glab's own combined stdout and stderr on
# any nonzero exit (the same contract as _gl_get). Every write in this file goes through this, never through a
# "glab mr"/"glab label" subcommand: glab 1.134.0's own "mr create" (confirmed live, running tests/live/gitlab-write.sh
# from this checkout, whose own git remote is GitHub, not GitLab) inspects the current directory's git remotes even
# when -R is given, and refuses outright with "none of the git remotes configured for this repository point to a known
# GitLab host" when none of them do; the Software Factory runs its scripts from many different folders, so nothing in
# this layer may depend on what directory the caller happens to be in. "glab api ... --hostname" never reads local git
# state at all. The body is written to a temp file and sent with --input, never -f/-F: those are glab's own
# placeholder-substitution syntax (:branch, :namespace, :repo, and so on, documented in "glab api --help"), expanded
# inside field values including inside a JSON array or object value, which a title, description or comment body could
# contain by coincidence; --input sends the body exactly as given, with no such substitution anywhere in it.
_gl_api() {
  local ep="$1" method="$2" body="$3" out rc errf err bodyfile
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glab-body.XXXXXX")
  printf '%s' "$body" > "$bodyfile"
  errf=$(mktemp "${TMPDIR:-/tmp}/glab-err.XXXXXX")
  out=$(glab api "$ep" -X "$method" -H 'Content-Type: application/json' --input "$bodyfile" --hostname "$GL_HOST" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf" "$bodyfile"
  if [ $rc -ne 0 ]; then printf '%s\n%s\n' "$out" "$err"; return $rc; fi
  printf '%s\n' "$out"
}

# ---- field mapping shared by view and list: normalised name -> jq expression reading the raw glab/GitLab MR object ----
_gl_jq() { case "$1" in
  number) echo ".iid";; url) echo ".web_url";; title) echo ".title";; body) echo ".description";;
  headSha) echo ".sha";; headBranch) echo ".source_branch";; baseBranch) echo ".target_branch";;
  labels) echo ".labels";; mergedAt) echo ".merged_at";; createdAt) echo ".created_at";; mergeCommitSha) echo ".merge_commit_sha";;
  state) echo '(if .state=="opened" then "open" elif .state=="locked" then "open" else .state end)';;
  # detailed_merge_status: every value GitLab documents today (see docs/api/merge_requests.md#merge-status). Only a
  # "still computing" value becomes "unknown", the one value bin/merge.sh retries and waits on; draft reuses the GitHub
  # vocabulary; need_rebase reuses "behind"; everything else passes through as its own raw value, lowercased, so a
  # value this layer does not yet know about is never silently hidden behind a generic bucket.
  mergeable) echo '(.detailed_merge_status as $m |
    if ($m=="checking" or $m=="unchecked" or $m=="preparing" or $m=="approvals_syncing") then "unknown"
    elif $m=="mergeable" then "clean"
    elif $m=="conflict" then "conflict"
    elif $m=="need_rebase" then "behind"
    elif $m=="draft_status" then "draft"
    else ($m // "unknown") end)';;
  diffBaseSha) echo "(.diff_refs.base_sha // null)";;
  # A missing source project id (for example a deleted source project) is not a same-repository merge request: it
  # cannot be pushed to, so it is reported as a fork with canPush false rather than a pushable same-repository request.
  isFork) echo '((.target_project_id // null) != null and ((.source_project_id // null) == null or (.source_project_id != .target_project_id)))';;
  canPush) echo '(if has("allow_collaboration") then (.allow_collaboration == true) else (.allow_maintainer_to_push == true) end)';;
  isDraft) echo '(.draft == true)';;
  *) echo "null";;
esac; }
_gl_build() { # FIELDS -> sets FG_JQOBJ (object-construction expression) for a comma list of normalised field names
  local f obj=""
  IFS=',' read -ra parts <<< "$1"
  for f in "${parts[@]}"; do obj="${obj:+$obj,}\"$f\":$(_gl_jq "$f")"; done
  FG_JQOBJ="{$obj}"
}

forge_gitlab_view() { # REPO NUM FIELDS
  _gl_split "$1"; _gl_build "$3"
  local raw rc out files need_files=0 need_counts=0 changes_count
  raw=$(_gl_get "projects/$GL_ENC/merge_requests/$2"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read merge request $2: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -c "$FG_JQOBJ"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not map merge request $2's fields" >&2; return 1; }
  case ",$3," in *",files,"*) need_files=1;; esac
  case ",$3," in *",additions,"*|*",deletions,"*) need_counts=1;; esac
  if [ "$need_files" = 1 ] || [ "$need_counts" = 1 ]; then
    files=$(_gl_files "$2"); rc=$?
    [ $rc -eq 0 ] || return 1   # _gl_files already printed its own reason
    if [ "$need_counts" = 1 ]; then
      # A missing changes_count or one ending in "+" means GitLab has not reported a complete diff list, so the totals
      # are unknown rather than a partial sum. Any per-file null count makes both totals null for the same reason: a
      # partial sum looks like a real but too small number.
      changes_count=$(printf '%s' "$raw" | jq -r 'if (.changes_count | type) == "string" then .changes_count else "" end'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse merge request $2's change count" >&2; return 1; }
      out=$(printf '%s' "$out" | jq -c --argjson f "$files" --arg cc "$changes_count" '
        def known_count: (type == "number") and . == floor and . >= 0;
        ([ $f[].additions ]) as $a
        | ([ $f[].deletions ]) as $d
        | (($cc == "") or ($cc | endswith("+")) or any($a[]; known_count | not) or any($d[]; known_count | not)) as $unknown
        | (if $unknown then null else ($a | add // 0) end) as $add
        | (if $unknown then null else ($d | add // 0) end) as $del
        | (if has("additions") then .additions = $add else . end)
        | (if has("deletions") then .deletions = $del else . end)
      '); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not attach the line counts to merge request $2" >&2; return 1; }
    fi
    if [ "$need_files" = 1 ]; then
      out=$(printf '%s' "$out" | jq -c --argjson f "$files" '.files=$f'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not attach the file list to merge request $2" >&2; return 1; }
    fi
  fi
  printf '%s\n' "$out"
}
# _gl_files NUM -> [{path, previousPath, additions, deletions}]. The MR object has no file list (unlike GitHub's PR object), so this
# reads the per-file diffs and counts added/removed lines itself. GitLab's diffs endpoint returns only each file's hunk lines,
# with no "+++"/"---" file headers, so every line starting with "+" or "-" is a content line, including an addition whose own
# text starts with "++" and a removal whose own text starts with "--".
# previousPath carries the source path of a rename (old_path != new_path), so callers that match paths, such as the
# overlap gate, can compare a plan against both the old and the new name; it is null when the path did not change.
# GitLab leaves "diff" empty (or short) for a file it marks collapsed or too_large, which would otherwise undercount
# or report 0 additions/deletions for a file that was, in fact, changed a great deal; additions/deletions is null for
# such a file instead, so a caller can tell "nothing changed" (0) apart from "GitLab would not say how much changed"
# (null). Collapsed/too_large exist only since GitLab 18.4, so on an older instance an empty diff that is not a pure
# rename is treated as incomplete too, the same way _gl_diffs_unsafe already does for diff reconstruction; otherwise
# a truncated file would be counted as 0. score-pr.sh (the only caller that reads these fields) prints
# "size not available" for null rather than a false "+0 -0".
_gl_files() {
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$1/diffs?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the diffs of merge request $1: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -c \
    '[.[] | {path: (.new_path // .old_path),
             previousPath: (if (.old_path // null) != null and .old_path != (.new_path // .old_path) then .old_path else null end),
             diff, collapsed: (.collapsed // false), too_large: (.too_large // false),
             unsafe: ((.collapsed // false) or (.too_large // false) or ((((.diff // "") == "") and ((.old_path // "x") == (.new_path // "y")))))}] |
     [.[] | if .unsafe
       then {path, previousPath, additions: null, deletions: null}
       else {path, previousPath, additions: ([(.diff // "")|splits("\n")|select(startswith("+"))]|length), deletions: ([(.diff // "")|splits("\n")|select(startswith("-"))]|length)} end]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the diffs of merge request $1" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_gitlab_list() { # REPO FIELDS [--head B] [--state S] [--limit N]
  local repo=$1 fields=$2 head="" state="" limit=""
  shift 2
  while [ $# -gt 0 ]; do case "$1" in --head) head=$2; shift;; --state) state=$2; shift;; --limit) limit=$2; shift;; esac; shift; done
  _gl_split "$repo"; _gl_build "$fields"
  case "$state" in open) state=opened;; esac
  local q="" page acc chunk per got
  [ -n "$head" ] && q="$q&source_branch=$(printf '%s' "$head" | sed 's/ /%20/g')"
  [ -n "$state" ] && q="$q&state=$state"
  local raw rc
  # GitLab caps per_page at 100. A caller-given --limit is a total result cap, never a page size: up to 100 results
  # fit one page; a larger limit walks pages of 100 until it has enough results or a short page arrives, then trims to
  # the limit, so a limit above 100 never silently truncates to a single 100-result page.
  if [ -n "$limit" ] && [ "$limit" -gt 100 ] 2>/dev/null; then
    acc='[]'; page=1
    while :; do
      raw=$(_gl_get "projects/$GL_ENC/merge_requests?per_page=100&page=$page$q"); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not list merge requests for $repo: $raw" >&2; return 1; }
      chunk=$(printf '%s' "$raw" | jq -c 'if type == "array" then . else error("not an array") end'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the merge request list page $page for $repo" >&2; return 1; }
      # Pipe both arrays on stdin instead of passing a whole page as a jq argument: 100 real merge requests can
      # exceed Linux's 128 KB per-argument limit.
      acc=$(printf '%s\n%s\n' "$acc" "$chunk" | jq -cs '.[0] + .[1]'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not combine the merge request list pages for $repo" >&2; return 1; }
      got=$(printf '%s' "$acc" | jq 'length'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not count the merge request list results for $repo" >&2; return 1; }
      per=$(printf '%s' "$chunk" | jq 'length'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not count the merge request list page $page for $repo" >&2; return 1; }
      [ "$got" -lt "$limit" ] || break
      [ "$per" -eq 100 ] || break
      page=$((page+1))
    done
    raw=$(printf '%s' "$acc" | jq -c --argjson n "$limit" '.[0:$n]'); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not trim the merge request list to the limit for $repo" >&2; return 1; }
  else
    if [ -n "$limit" ]; then raw=$(_gl_get "projects/$GL_ENC/merge_requests?per_page=${limit}$q"); rc=$?
    else raw=$(_gl_get_all "projects/$GL_ENC/merge_requests?per_page=100$q"); rc=$?
    fi
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not list merge requests for $repo: $raw" >&2; return 1; }
  fi
  local out; out=$(printf '%s' "$raw" | jq -c "[.[] | $FG_JQOBJ]"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not map the merge request list for $repo" >&2; return 1; }
  printf '%s\n' "$out"
}

# _gl_raw_diff NUM -> the complete raw diff on stdout, exit 0; glab's own combined stdout and stderr on any nonzero
# exit (never piped through jq: the raw_diffs endpoint returns plain text, not JSON, so this is _gl_get's own
# contract with the jq step removed).
_gl_raw_diff() {
  local out rc errf err
  errf=$(mktemp "${TMPDIR:-/tmp}/glab-err.XXXXXX")
  out=$(glab api "projects/$GL_ENC/merge_requests/$1/raw_diffs" --hostname "$GL_HOST" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then printf '%s\n%s\n' "$out" "$err"; return $rc; fi
  printf '%s\n' "$out"
}
# SECURITY: bin/merge.sh and bin/review-comment.sh hash this function's own output to decide whether an earlier
# review (and the owner's approval) still covers the current code. The merge_requests/:iid/diffs endpoint (what this
# used to reconstruct a diff from, and what _gl_files above still uses for line counts) leaves "diff" empty for a
# file GitLab marks collapsed or too_large, and never includes index lines at all; a change to a binary file, a mode
# change, or a large file could then land after review with the hash unchanged, letting it merge unreviewed. GitLab's
# own raw_diffs endpoint (GET .../merge_requests/:iid/raw_diffs, confirmed live) returns the complete diff, including
# index lines, with none of those gaps, and is used here instead, read only, never reconstructed by hand, with the
# "glab mr diff" subcommand not used either (not known to share "mr create"'s current-directory bug, but never relied
# on to keep behaving that way). raw_diffs is recent enough that an older, self-hosted GitLab can still 404 on it: the
# fallback below only reconstructs a diff from /diffs when no file in it is collapsed, too_large, binary, or a pure
# mode change (every case /diffs itself is known not to represent completely), and refuses outright otherwise. Even
# with raw_diffs, a file /diffs flags as collapsed or too_large must still appear somewhere in what raw_diffs
# returned; a merge request with changed files must never produce an empty diff either. Any of these refusals is a
# real error for the caller to handle (bin/merge.sh treats a failed cr_diff as "cannot read the diff", never as "no
# changes"), not a silently approved review.
forge_gitlab_diff() { # REPO NUM -> raw unified diff
  _gl_split "$1"
  local files rc raw out nfiles flagged n i oldp newp header
  files=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/diffs?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the diffs of merge request $2: $files" >&2; return 1; }
  raw=$(_gl_raw_diff "$2"); rc=$?
  if [ $rc -eq 0 ]; then
    out="$raw"
  elif printf '%s' "$raw" | grep -qE 'HTTP 404|404 Not Found'; then
    # Round 9 (item 5): collapsed/too_large exist only since GitLab 18.4; on an older instance that is missing both
    # fields entirely, not false, so the check below them (mode change, binary marker) could not have caught a file
    # GitLab silently truncated to an empty diff -- the exact same security gap all over again. Any file with an
    # empty diff is refused too now, unless it is a pure rename (old_path != new_path, which legitimately carries no
    # diff text when nothing inside the file itself changed). A new or deleted file's a_mode/b_mode reads "0" (not
    # absent), which made the mode-change check below refuse every merge request that only adds or only deletes a
    # file; mode is compared only for a file that is neither new nor deleted now.
    local mode_changed flagged_path
    mode_changed=$(printf '%s' "$files" | jq '[.[] | select(
        ((.new_file//false)|not) and ((.deleted_file//false)|not) and ((.a_mode//"")!=(.b_mode//""))
      )] | length')
    flagged_path=$(_gl_diffs_unsafe "$files")
    if [ -n "$flagged_path" ] || [ "$mode_changed" != 0 ]; then
      echo "forge-gitlab: cannot build a complete diff for merge request $2 on this GitLab version (raw_diffs is missing, 404, and a file is collapsed, too large, binary, a mode change, or has an empty diff without being a pure rename, none of which /diffs represents completely)" >&2
      return 1
    fi
    out=$(printf '%s' "$files" | jq -r '
      .[] |
      (if .new_file then "/dev/null" else "a/" + .old_path end) as $a |
      (if .deleted_file then "/dev/null" else "b/" + .new_path end) as $b |
      "diff --git a/" + .old_path + " b/" + .new_path + "\n--- " + $a + "\n+++ " + $b + "\n" + .diff')
  else
    echo "forge-gitlab: could not read the raw diff of merge request $2: $raw" >&2
    return 1
  fi
  # Round 9 (item 6): a flagged file's path alone could appear anywhere in the raw diff text, including inside the
  # body of some other, unrelated file's own changes; only its own "diff --git a/OLD b/NEW" header line, matched in
  # full and exactly (grep -xF, not a substring search), actually proves this diff carries that file's own entry.
  flagged=$(printf '%s' "$files" | jq -c '[.[] | select(.collapsed==true or .too_large==true) | {old: (.old_path//""), new: (.new_path//"")}]')
  n=$(printf '%s' "$flagged" | jq 'length')
  i=0
  while [ "$i" -lt "$n" ]; do
    oldp=$(printf '%s' "$flagged" | jq -r ".[$i].old"); newp=$(printf '%s' "$flagged" | jq -r ".[$i].new")
    header="diff --git a/$oldp b/$newp"
    printf '%s' "$out" | grep -qxF -- "$header" || { echo "forge-gitlab: merge request $2 has a collapsed or too-large file ($newp) missing from its own diff; refusing an incomplete diff" >&2; return 1; }
    i=$((i+1))
  done
  if [ -z "$out" ]; then
    nfiles=$(printf '%s' "$files" | jq 'length')
    if [ "$nfiles" != 0 ]; then
      echo "forge-gitlab: merge request $2 has $nfiles changed file(s) but an empty diff; refusing" >&2
      return 1
    fi
  fi
  printf '%s\n' "$out"
}

# _gl_diffs_unsafe DIFFS_JSON -> nothing on stdout and exit 1 when every entry is a usable, complete fingerprint; the
# first flagged file's path on stdout and exit 0 when GitLab marked an entry collapsed or too_large, its diff text is a
# binary marker, or its diff is empty without the entry being a pure rename (old_path==new_path). Shared by
# forge_gitlab_diff's own /diffs fallback (below) and forge_gitlab_compare_diff's repository/compare reconstruction:
# GitLab's own Repositories API docs (the "Compare branches, tags, or commits" endpoint, confirmed against the live
# GitLab 19.7 reference) list collapsed and too_large on diffs[] there with the exact same meaning and shape as on
# merge_requests/:iid/diffs, so the same rejection logic applies unchanged to either endpoint's diffs array; a caller
# must treat exit 0 here as "refuse this comparison", never reconstruct the flagged entry anyway.
_gl_diffs_unsafe() {
  local first
  first=$(printf '%s' "$1" | jq -r '
    [.[] | select(
        (.collapsed==true) or (.too_large==true) or
        ((.diff//"")|test("^Binary files")) or
        (((.diff//"")=="") and ((.old_path//"x")==(.new_path//"y")))
      ) | (.new_path // .old_path)] | .[0] // empty')
  [ -n "$first" ] || return 1
  printf '%s\n' "$first"
  return 0
}
# _gl_compare FROM TO -> the raw GET projects/:id/repository/compare response on stdout, on exit 0; glab's own combined
# stdout and stderr on any nonzero exit (the same contract as _gl_get). straight is left at its default (false), the same
# merge-base-relative semantics as GitHub's own three-dot compare (GitLab docs: "straight" false uses "from...to").
_gl_compare() {
  local from to
  from=$(printf '%s' "$1" | sed 's/ /%20/g'); to=$(printf '%s' "$2" | sed 's/ /%20/g')
  _gl_get "projects/$GL_ENC/repository/compare?from=$from&to=$to"
}
# forge_gitlab_compare_diff REPO BASE HEAD -> raw unified diff of BASE...HEAD reconstructed from the compare endpoint's
# own diffs array (old_path/new_path/a_mode/b_mode/new_file/deleted_file/diff, the same per-file shape as the merge
# request diffs endpoint _gl_files already reads). GitLab's repository/compare endpoint has no raw-diff counterpart to
# the merge request's own raw_diffs endpoint (used by forge_gitlab_diff above for the primary review hash, with the
# collapsed/too-large/binary safety checks that reconstruction needs there); this function is only ever used by
# bin/merge.sh for the secondary patch-id fingerprint of an arbitrary ref pair (not tied to one merge request), where a
# diff that could not be fully reconstructed still fails safe: a missing or mismatched fingerprint voids the approval
# carry-over, it never lets one merge on an under-read diff.
#
# A file that is neither new nor deleted but whose a_mode differs from its b_mode (its executable bit, typically) gets
# an "old mode <a_mode>\nnew mode <b_mode>" pair inserted right after its "diff --git" line, the same two header lines
# real git itself emits for a mode change (see "git diff" on a chmod). Without this, a_mode/b_mode were discarded
# outright and a mode-only change produced byte-identical reconstructed text (and so an identical git patch-id) to a
# comparison where the mode never changed at all, letting an already-approved review or owner approval carry over to
# an unreviewed mode change (confirmed live: git patch-id --verbatim differs once these two lines are present, even
# when the file's own content hunks are unchanged).
#
# A newly added file (new_file true) with a b_mode gets a "new file mode <b_mode>" header line inserted right after its
# "diff --git" line, the same single header line real git emits when a new file is added (confirmed live: git patch-id
# --verbatim differs between a new file added with mode 100644 and the same new file added with mode 100755, so without
# this line the mode was discarded and a later executable-bit change on a still-new file carried the same patch id).
# forge_gitlab_diff's primary raw_diffs path takes GitLab's own complete diff text, which already carries GitLab's real
# new-file mode line; this reconstruction is the one that has to emit it explicitly. A new file with no b_mode adds no
# such line, and a new file's a_mode of "0" is never treated as an old mode/new mode change.
#
# PR 19 discussion r4940999956: a file GitLab marks collapsed or too_large on this endpoint, same as on the merge
# request diffs endpoint, has its "diff" left empty here too; reconstructing it anyway produced an identical-looking
# header (and so an identical patch id and hunk shape) for two heads whose hidden content actually differed, letting
# base_only_carry_ok keep a review or owner approval for a change nobody re-read. _gl_diffs_unsafe (shared with
# forge_gitlab_diff above; GitLab's own API docs confirm this endpoint's diffs[] carries the identical
# collapsed/too_large fields) refuses the whole comparison instead. compare_timeout is GitLab's own signal that the
# comparison itself exceeded a size limit or timed out, where the docs say the diffs array "might be incomplete" with
# some entries left with an empty diff string that is not necessarily flagged collapsed or too_large on its own; this
# is refused outright too, since there is no per-file way to tell a genuinely empty diff apart from a truncated one.
#
# PR 19 discussion r4941172543: both of those refusals (compare_timeout and a collapsed/too_large/binary file) are a
# permanent result on GitLab's own data for this exact ref pair, never worth retrying, unlike a real API or network
# error (an unreachable host, a malformed response) reading the same endpoint, which can succeed on a later attempt.
# They return FG_COMPARE_DIFF_REFUSED (2) instead of the plain 1 every other failure here returns, so bin/merge.sh's
# gh_try can stop retrying at once and base_only_carry_ok can void the approval carry-over instead of treating an
# unreadable new head as an unknown, forever-retried API error.
forge_gitlab_compare_diff() { # REPO BASE HEAD -> raw unified diff on stdout; FG_COMPARE_DIFF_REFUSED (2) on a permanent
                               # forge refusal (collapsed/too_large/binary file or compare_timeout), 1 on any other error
  _gl_split "$1"
  local raw rc out diffs timed_out flagged_path
  raw=$(_gl_compare "$2" "$3"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not compare $2...$3 on $GL_PROJECT: $raw" >&2; return 1; }
  timed_out=$(printf '%s' "$raw" | jq -r '.compare_timeout // false' 2>/dev/null)
  if [ "$timed_out" = true ]; then
    echo "forge-gitlab: the comparison of $2...$3 on $GL_PROJECT exceeded GitLab's own size limit (compare_timeout); its diffs array can be incomplete with no reliable per-file flag, so refusing rather than fingerprinting a partial comparison" >&2
    return $FG_COMPARE_DIFF_REFUSED
  fi
  diffs=$(printf '%s' "$raw" | jq -c '.diffs // []'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the comparison of $2...$3 on $GL_PROJECT" >&2; return 1; }
  flagged_path=$(_gl_diffs_unsafe "$diffs")
  if [ -n "$flagged_path" ]; then
    echo "forge-gitlab: the comparison of $2...$3 on $GL_PROJECT has a collapsed, too-large, binary, or incompletely-reported file ($flagged_path); refusing rather than fingerprinting a reconstructed, incomplete entry" >&2
    return $FG_COMPARE_DIFF_REFUSED
  fi
  out=$(printf '%s' "$diffs" | jq -r '
    .[] |
    (if .new_file then "/dev/null" else "a/" + .old_path end) as $a |
    (if .deleted_file then "/dev/null" else "b/" + .new_path end) as $b |
    (if ((.new_file//false) and ((.b_mode//"")!=""))
      then "new file mode " + .b_mode + "\n"
      elif ((.new_file//false)|not) and ((.deleted_file//false)|not) and ((.a_mode//"")!="") and ((.b_mode//"")!="") and (.a_mode!=.b_mode)
      then "old mode " + .a_mode + "\nnew mode " + .b_mode + "\n" else "" end) as $modeLines |
    "diff --git a/" + .old_path + " b/" + .new_path + "\n" + $modeLines + "--- " + $a + "\n+++ " + $b + "\n" + .diff'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the comparison of $2...$3 on $GL_PROJECT" >&2; return 1; }
  printf '%s\n' "$out"
}
# forge_gitlab_branch_tip REPO BRANCH -> the current head commit sha of BRANCH, from GitLab's own branch endpoint.
# Used to compare a merge request's diff base against its target branch's current head, the same comparison
# forge_gitlab_update_from_base makes to confirm a rebase caught the source branch up with its target.
forge_gitlab_branch_tip() { # REPO BRANCH -> head commit sha on stdout
  _gl_split "$1"
  local branch=$2 enc raw rc out
  enc=$(printf '%s' "$branch" | sed 's#/#%2F#g')
  raw=$(_gl_get "projects/$GL_ENC/repository/branches/$enc"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the $branch branch head: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -r '.commit.id // empty'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the $branch branch head" >&2; return 1; }
  [ -n "$out" ] || { echo "forge-gitlab: branch $branch has no head commit" >&2; return 1; }
  printf '%s\n' "$out"
}
# forge_gitlab_merge_base REPO BASE HEAD -> the merge-base commit sha of BASE and HEAD, from GitLab's own
# GET /projects/:id/repository/merge_base?refs[]=X&refs[]=Y endpoint (the common ancestor of two or more refs).
forge_gitlab_merge_base() { # REPO BASE HEAD -> merge base sha on stdout
  _gl_split "$1"
  local base head raw rc out
  base=$(printf '%s' "$2" | sed 's/ /%20/g'); head=$(printf '%s' "$3" | sed 's/ /%20/g')
  raw=$(_gl_get "projects/$GL_ENC/repository/merge_base?refs[]=$base&refs[]=$head"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the merge base of $2 and $3 on $GL_PROJECT: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -r '.id // empty'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the merge base of $2 and $3 on $GL_PROJECT" >&2; return 1; }
  [ -n "$out" ] || { echo "forge-gitlab: $GL_PROJECT has no merge base for $2 and $3" >&2; return 1; }
  printf '%s\n' "$out"
}
forge_gitlab_compare_files() { # REPO FROM TO -> newline-separated changed file paths, merge-base relative
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_compare "$2" "$3"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not compare $2...$3 on $GL_PROJECT: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -r '.diffs[]? | (.new_path // .old_path)'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the comparison of $2...$3 on $GL_PROJECT" >&2; return 1; }
  printf '%s\n' "$out"
}

# Pipeline jobs for the merge request's current head only (bin/merge.sh is the merge gate): the detailed merge request's
# head_pipeline, verified against the live head sha, its jobs (the "only the latest attempt" rule is the default of the
# jobs endpoint, which excludes retried jobs unless include_retried=true is passed, so it is never passed), plus one
# level of child pipelines reached through trigger (bridge) jobs. A missing or stale head_pipeline returns an empty
# list: no pipeline for the current head must never look like a passed check.
forge_gitlab_checks() { # REPO NUM -> [{name,state: pass|fail|pending|other,at: ISO-8601|null}]; exits nonzero with a clear reason on
  # stderr for a pipeline that has definitively ended (failed, canceled or skipped) without ever creating a single
  # job, including one of its own child pipelines: GitLab can mark a pipeline failed in the same instant it is
  # created, with no job and no runner ever involved, most commonly because the account that owns it has not been
  # verified for CI minutes. An empty [] (this function's own signal for "no pipeline at all yet") would make
  # bin/merge.sh's wait_ci wait out its full 40 minute budget for jobs that will never appear; this is a real,
  # permanent error instead, so merge.sh stops immediately with the reason instead of waiting and then timing out.
  _gl_split "$1"
  local raw rc snap head pid psha pstatus jobs njobs reason
  raw=$(_gl_get "projects/$GL_ENC/merge_requests/$2"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read merge request $2: $raw" >&2; return 1; }
  # One combined read (head sha, head_pipeline id, sha and status), checked once: separate jq calls on the same blob
  # would each need their own check anyway, and a tab-separated single read is simpler to get right every time.
  # Joined with "~", not @tsv's tab: bash 3.2's "read" (macOS's default /bin/bash) treats a lone tab in IFS as IFS
  # whitespace and collapses consecutive delimiters, silently shifting every field once any one of them (commonly
  # head_pipeline.id or .sha here) is empty; a control character such as \x01 does not split at all in bash 3.2's
  # read, confirmed directly, so the delimiter must be an ordinary, non-whitespace, printable character. "~" never
  # appears in a sha, a pipeline id, a pipeline status, or a GitLab web URL.
  snap=$(printf '%s' "$raw" | jq -r '[(.sha//""), (.head_pipeline.id//""), (.head_pipeline.sha//""), (.head_pipeline.status//"")] | join("~")'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse merge request $2's head pipeline fields" >&2; return 1; }
  IFS='~' read -r head pid psha pstatus <<< "$snap"
  if [ -z "$pid" ] || [ "$psha" != "$head" ]; then echo "[]"; return 0; fi
  # _gl_pipeline_jobs already printed its own reason straight to stderr on a failure (it is a real stream, not a
  # value this command substitution captures); re-printing $jobs here would only print an empty string after a colon,
  # exactly the "the reason is lost" bug this round's item 2 is, for a different function than wait_ci.
  jobs=$(_gl_pipeline_jobs "$GL_ENC" "$pid" 0); rc=$?
  if [ $rc -ne 0 ]; then
    # Confirmed live: once a project's CI is switched off, reading an existing pipeline's own jobs (one that ran
    # before CI was switched off; the merge request's head_pipeline id never changes on its own) can 404, not only
    # a brand-new pipeline failing instantly with zero jobs. Both are the same underlying cause from the caller's
    # point of view (bin/merge.sh needs to stop, not wait out its own CI budget), so this is the same permanent
    # result (FG_CHECKS_FATAL), with CI-off confirmed independently rather than guessed from the 404 alone.
    local projraw ce
    projraw=$(_gl_get "projects/$GL_ENC"); [ $? -eq 0 ] || projraw=""
    ce=$(printf '%s' "$projraw" | jq -r '(.builds_access_level // "disabled") != "disabled"' 2>/dev/null)
    if [ "$ce" = false ]; then
      echo "forge-gitlab: CI is switched off in this project (builds_access_level is disabled); its own jobs for pipeline $pid could not be read as a result (reason above)" >&2
      return $FG_CHECKS_FATAL
    fi
    echo "forge-gitlab: cr_checks for merge request $2 failed reading pipeline $pid's jobs (reason above)" >&2
    return 1
  fi
  case "$pstatus" in
    failed|canceled|skipped)
      njobs=$(printf '%s' "$jobs" | jq 'length'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not count the jobs of pipeline $pid for merge request $2" >&2; return 1; }
      if [ "$njobs" = 0 ]; then
        reason=$(_gl_pipeline_failure_reason "$2")
        case "$reason" in
          *"not being verified"*|*"not verified"*)
            echo "forge-gitlab: the pipeline for merge request $2 failed ($pstatus) with no jobs because the GitLab account is not verified; the owner must verify it before CI can run" >&2;;
          "") echo "forge-gitlab: the pipeline for merge request $2 ended ($pstatus) with no jobs at all" >&2;;
          *) echo "forge-gitlab: the pipeline for merge request $2 ended ($pstatus) with no jobs at all: $reason" >&2;;
        esac
        return $FG_CHECKS_FATAL
      fi
      ;;
  esac
  printf '%s\n' "$jobs"
}
# _gl_graphql BODYFILE -> raw GraphQL JSON response on stdout, exit 0; glab's own combined stdout and stderr on any
# nonzero exit (same contract as _gl_get). Sent as a plain JSON POST body via --input, the same as every other write
# in this file, never through -f/-F's own query/variable fields (which would expose the usual placeholder
# substitution risk for no benefit here).
_gl_graphql() {
  local out rc errf err
  errf=$(mktemp "${TMPDIR:-/tmp}/glab-err.XXXXXX")
  out=$(glab api graphql -X POST -H 'Content-Type: application/json' --input "$1" --hostname "$GL_HOST" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then printf '%s\n%s\n' "$out" "$err"; return $rc; fi
  printf '%s\n' "$out"
}
# _gl_pipeline_failure_reason NUM -> the head pipeline's own failureReason text on stdout, or empty. REST has no
# pipeline-level failure reason field at all (only a per-job one, useless here since there are no jobs); GraphQL's
# Pipeline.failureReason does ("The pipeline failed due to the user not being verified.", confirmed live). Best
# effort only: never treated as fatal, since the GraphQL schema or this query's own shape could be wrong on a GitLab
# version this layer has not seen, and the caller already has a correct, if less specific, message without it.
_gl_pipeline_failure_reason() {
  local num="$1" bodyfile raw rc reason
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glab-gql.XXXXXX")
  jq -nc --arg q 'query($fullPath: ID!, $iid: String!) { project(fullPath: $fullPath) { mergeRequest(iid: $iid) { headPipeline { failureReason } } } }' \
    --arg fp "$GL_PROJECT" --arg i "$num" '{query:$q, variables:{fullPath:$fp, iid:$i}}' > "$bodyfile"
  raw=$(_gl_graphql "$bodyfile" 2>/dev/null); rc=$?
  rm -f "$bodyfile"
  [ $rc -eq 0 ] || return 0
  reason=$(printf '%s' "$raw" | jq -r '.data.project.mergeRequest.headPipeline.failureReason // empty' 2>/dev/null)
  printf '%s' "$reason"
}
# The shape every job-like object (a real pipeline job, or a trigger/bridge job) maps through: success -> pass. failed,
# canceled, canceling -> fail, with no allow_failure exception: a job matched by checksRe is a required check, and a
# required check that failed is a fail regardless of whether GitLab's own pipeline treats it as blocking. manual,
# skipped -> other (terminal, but neither a pass nor one of the fail-fast results; checks_ok treats this the same as
# pending, so the gate waits rather than guessing). every other status (pending, running, created, preparing,
# scheduled, waiting_for_callback, waiting_for_resource) -> pending.
# queued is true for pending and waiting_for_resource: GitLab's pending is exactly waiting for a runner, and
# waiting_for_resource has not started either. created stays queued false because it can also mean the job is waiting
# for an earlier stage rather than a runner, and preparing, running, scheduled and waiting_for_callback stay queued
# false, so they keep the ordinary CI timeout running.
# at is when the job began (started_at, falling back to created_at for a job that has not started yet), never
# finished_at: ordering runs by finish time lets an older run that finished late override a newer one and turn a real
# failure into a false green. The zero timestamp "0001-01-01T00:00:00Z" is treated as missing, never as a real time.
_GL_JOB_STATE_FILTER='[.[] | {name, state: (if .status=="success" then "pass" elif .status=="failed" or .status=="canceled" or .status=="canceling" then "fail" elif .status=="manual" or .status=="skipped" then "other" else "pending" end), queued: (.status=="pending" or .status=="waiting_for_resource"), at: ([.started_at, .created_at] | map(select(. != null and . != "" and . != "0001-01-01T00:00:00Z")) | first // null)}]'
# _gl_pipeline_jobs PROJECT_REF PID DEPTH -> normalised [{name,state}] for that pipeline's own jobs, plus, at depth 0
# only, one level of child (downstream) pipelines reached through trigger (bridge) jobs. PROJECT_REF is either the
# current repository's URL-encoded path or a bare numeric project id (GitLab's :id placeholder accepts either); a
# child pipeline can live in another project, read through its numeric id, never assumed to be the same project.
# DEPTH is 0 on the merge request's own pipeline and 1 once inside a child: child pipelines are expanded exactly one
# level deep, never recursively, so children are only looked for when called with depth 0. A trigger (bridge) job is
# itself a check entry, by its own name and status, next to whatever jobs its child pipeline has: a trigger job can
# fail, or still be waiting, before its child pipeline even exists, and that must show up on its own, not be silently
# dropped in favour of only the child's (possibly nonexistent yet, possibly all-green) jobs.
_gl_pipeline_jobs() {
  local proj=$1 pid=$2 depth=$3 jobs rc out
  jobs=$(_gl_get_all "projects/$proj/pipelines/$pid/jobs?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the jobs of pipeline $pid: $jobs" >&2; return 1; }
  out=$(printf '%s' "$jobs" | jq -c "$_GL_JOB_STATE_FILTER"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the jobs of pipeline $pid" >&2; return 1; }
  [ "$depth" = 0 ] || { printf '%s\n' "$out"; return 0; }
  local bridges brc bjobs children n i cid cproj cjobs
  bridges=$(_gl_trigger_jobs "$proj" "$pid"); brc=$?
  [ $brc -eq 0 ] || return $brc   # _gl_trigger_jobs already prints its own reason on a real failure
  bjobs=$(printf '%s' "$bridges" | jq -c "$_GL_JOB_STATE_FILTER"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the trigger jobs of pipeline $pid" >&2; return 1; }
  out=$(jq -cn --argjson a "$out" --argjson b "$bjobs" '$a+$b'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not combine the jobs of pipeline $pid with its trigger jobs" >&2; return 1; }
  children=$(printf '%s' "$bridges" | jq -c '[.[] | select(.downstream_pipeline) | {id: .downstream_pipeline.id, project: (.downstream_pipeline.project_id // null)}]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the child pipelines of pipeline $pid" >&2; return 1; }
  n=$(printf '%s' "$children" | jq 'length'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not count the child pipelines of pipeline $pid" >&2; return 1; }
  i=0
  while [ "$i" -lt "$n" ]; do
    cid=$(printf '%s' "$children" | jq -r ".[$i].id"); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not read child pipeline $i of pipeline $pid" >&2; return 1; }
    cproj=$(printf '%s' "$children" | jq -r ".[$i].project // empty"); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the project of child pipeline $i of pipeline $pid" >&2; return 1; }
    [ -n "$cproj" ] && [ "$cproj" != "null" ] || cproj="$proj"
    cjobs=$(_gl_pipeline_jobs "$cproj" "$cid" 1); rc=$?
    [ $rc -eq 0 ] || return 1   # the recursive call already printed its own reason
    out=$(jq -cn --argjson a "$out" --argjson b "$cjobs" '$a+$b'); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not combine the jobs of pipeline $pid with child pipeline $cid" >&2; return 1; }
    i=$((i+1))
  done
  printf '%s\n' "$out"
}
# _gl_trigger_jobs PROJECT_REF PID -> the raw bridge/trigger job objects for one pipeline (each one has its own
# name/status/allow_failure, the same shape as a real job, plus a downstream_pipeline once its child pipeline exists).
# trigger_jobs exists only since GitLab 19.2 (this instance is 19.7.0-pre); a 404 matched as the exact phrase GitLab's
# own error text uses ("HTTP 404" on stderr, or "404 Not Found" in the JSON error body on stdout; never a bare "404",
# which a pipeline id such as 24041 would also match) falls back to the pre-19.2 bridges route. Any other failure --
# 403 (feature disabled), 5xx, a network error -- is a real API error, not "no trigger jobs", and is returned to the
# caller instead of being swallowed into an empty list, which would hide a failing or still-waiting trigger job behind
# a clean-looking result.
_gl_trigger_jobs() {
  local proj=$1 pid=$2 out rc
  out=$(_gl_get_all "projects/$proj/pipelines/$pid/trigger_jobs?per_page=100"); rc=$?
  if [ $rc -ne 0 ]; then
    if printf '%s' "$out" | grep -qE 'HTTP 404|404 Not Found'; then
      out=$(_gl_get_all "projects/$proj/pipelines/$pid/bridges?per_page=100"); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the bridges of pipeline $pid (fallback from trigger_jobs 404): $out" >&2; return 1; }
    else
      echo "forge-gitlab: could not read the trigger jobs of pipeline $pid: $out" >&2
      return 1
    fi
  fi
  printf '%s\n' "$out"
}

forge_gitlab_list_comments() { # REPO NUM -> [{id,author,authorIsBot,body,createdAt}], oldest first
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/notes?per_page=100&sort=asc&order_by=created_at"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the comments of merge request $2: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -c '[.[] | select(.system|not) | {id, author: .author.username, authorIsBot: (.author.username|test("^(project|group)_[0-9]+_bot_|-bot$")), body, createdAt: .created_at}]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the comments of merge request $2" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_gitlab_list_reviews() { printf '[]\n'; } # unsupported; merge.reviewWait is ignored on GitLab
forge_gitlab_head_pushed() { :; }                # unsupported (no push time); merge.reviewWait is ignored on GitLab
forge_gitlab_commit_status() { # REPO SHA CONTEXT -> unsupported; bin/merge.sh skips the gate on GitLab
  echo "forge-gitlab: commit status contexts are not supported on GitLab (cr_commit_status)" >&2
  return 1
}

forge_gitlab_commit_status_url() { # REPO SHA CONTEXT -> unsupported
  echo "forge-gitlab: commit status contexts are not supported on GitLab (cr_commit_status_url)" >&2
  return 1
}

forge_gitlab_commit_status_detail() { # REPO SHA CONTEXT -> unsupported
  echo "forge-gitlab: commit status contexts are not supported on GitLab (cr_commit_status_detail)" >&2
  return 1
}

forge_gitlab_run_state() { # REPO RUN_ID -> unsupported
  echo "forge-gitlab: reading a workflow run state is not supported on GitLab (cr_run_state)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_cancel_run() { # REPO RUN_ID -> unsupported
  echo "forge-gitlab: cancelling workflow runs is not supported on GitLab (cr_cancel_run)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_commit_runs() { # REPO SHA -> unsupported
  echo "forge-gitlab: reading workflow runs for a commit is not supported on GitLab (cr_commit_runs)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_run_detail() { # REPO RUN_ID -> unsupported
  echo "forge-gitlab: reading a workflow run is not supported on GitLab (cr_run_detail)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_run_jobs() { # REPO RUN_ID -> unsupported
  echo "forge-gitlab: reading workflow run jobs is not supported on GitLab (cr_run_jobs)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_job_log() { # REPO JOB_ID -> unsupported
  echo "forge-gitlab: reading a job log is not supported on GitLab (cr_job_log)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_rerun_failed() { # REPO RUN_ID -> unsupported
  echo "forge-gitlab: rerunning failed jobs is not supported on GitLab (cr_rerun_failed)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_unresolved_threads() { # REPO NUM -> integer
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/discussions?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the discussions of merge request $2: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq '[.[] | select(any(.notes[]; .resolvable==true and .resolved==false))] | length'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the discussions of merge request $2" >&2; return 1; }
  printf '%s\n' "$out"
}

# _gl_bot_ids IDS -> JSON array of the ids among IDS whose Users API record says bot is true. IDS is a whitespace-separated
# list of numeric user ids. A failed lookup or a record without a boolean bot field never confirms a bot, so that
# author's thread stays open (fail closed) instead of being classified from a username suffix.
_gl_bot_ids() {
  local ids=$1 id raw isbot out='[]'
  for id in $ids; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    raw=$(_gl_get "users/$id") || continue
    isbot=$(printf '%s' "$raw" | jq -r 'if (.bot|type)=="boolean" then .bot else false end' 2>/dev/null) || isbot=false
    if [ "$isbot" = true ]; then
      out=$(printf '%s' "$out" | jq -c --arg id "$id" '. + [$id]') || return 1
    fi
  done
  printf '%s' "$out"
}
# forge_gitlab_list_review_threads REPO NUM -> [{id,author,authorIsBot,isResolved,path,line,repliesOk,replies}]. Only
# resolvable discussions are kept (a plain, non-resolvable note -- a system note or a regular comment that is not part
# of a review thread -- is never a review thread to resolve); author/path/line come from the discussion's first note,
# replies from every later note. authorIsBot (first note and every reply) is confirmed through each author's Users
# API bot field, never a username pattern. repliesOk is always true: GitLab's discussions endpoint returns every note
# of a discussion already, with no separate pagination of notes within one discussion to miss. $raw (the review text
# itself, through every note's body) is always piped to jq on stdin, never handed to it as a command-line argument,
# the same discipline bin/forge-github.sh's thread combine step and bin/resolve-threads.sh's own matching use; only
# $bots, a short list of confirmed bot user ids, is ever passed as a jq argument here.
forge_gitlab_list_review_threads() { # REPO NUM
  _gl_split "$1"
  local raw rc out ids bots
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/discussions?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the discussions of merge request $2: $raw" >&2; return 1; }
  ids=$(printf '%s' "$raw" | jq -r '[.[] | select(any(.notes[]; .resolvable == true)) | .notes[] | .author.id // empty] | unique | .[]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the discussion authors of merge request $2" >&2; return 1; }
  ids=$(printf '%s' "$ids" | tr '\n' ' ')
  bots=$(_gl_bot_ids "$ids") || { echo "forge-gitlab: could not confirm the discussion authors of merge request $2" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -c --argjson bots "$bots" --arg repo "$1" --arg num "$2" '[.[] | select(any(.notes[]; .resolvable == true)) | {
    id,
    author: (.notes[0].author.username // null),
    authorIsBot: (((.notes[0].author.id // null) as $aid | ($aid != null) and (($bots | index($aid|tostring)) != null))),
    isResolved: ([.notes[] | select(.resolvable == true) | (.resolved // false)] | all),
    path: (.notes[0].position.new_path // .notes[0].position.old_path // null),
    line: (.notes[0].position.new_line // .notes[0].position.old_line // null),
    url: (if (.notes[0].id // null) != null then ($repo + "/-/merge_requests/" + $num + "#note_" + (.notes[0].id | tostring)) else null end),
    body: (.notes[0].body // null),
    createdAt: (.notes[0].created_at // null),
    repliesOk: true,
    replies: [.notes[1:][] | {
      author: (.author.username // null),
      authorIsBot: (((.author.id // null) as $aid | ($aid != null) and (($bots | index($aid|tostring)) != null))),
      body: (.body // "")
    }]
  }]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the discussions of merge request $2" >&2; return 1; }
  printf '%s\n' "$out"
}
# forge_gitlab_resolve_thread REPO NUM THREAD_ID -> resolves one discussion through PUT .../discussions/:id, the
# GitLab endpoint documented to resolve every resolvable note of a discussion at once. Only a 405 Method Not Allowed
# on this route (an instance old enough not to support the method) is reported as FG_RESOLVE_UNSUPPORTED, matched with
# the exact phrase glab/GitLab use, never a bare "405" (a discussion id could contain those digits). A 404 is never
# treated as unsupported: a deleted discussion or a not-found access error answers the same 404, and masking that as
# a clean skip would report failure as success and leave the thread unresolved without an error. Every other failure
# is a real failure (exit 1) so the caller leaves the thread open and exits nonzero.
forge_gitlab_resolve_thread() {
  _gl_split "$1"
  local out rc
  out=$(_gl_api "projects/$GL_ENC/merge_requests/$2/discussions/$3" PUT '{"resolved":true}'); rc=$?
  if [ $rc -ne 0 ]; then
    if printf '%s' "$out" | grep -qE 'HTTP 405|405 Method Not Allowed'; then return $FG_RESOLVE_UNSUPPORTED; fi
    echo "forge-gitlab: could not resolve discussion $3 on merge request $2: $out" >&2
    return 1
  fi
  [ "$(printf '%s' "$out" | jq -r '.notes[0].resolved // false' 2>/dev/null)" = true ] || { echo "forge-gitlab: resolving discussion $3 on merge request $2 did not confirm resolved" >&2; return 1; }
}

forge_gitlab_latest_reviews() { :; } # GitLab has no per-reviewer review state; the merge gate reads nothing here

forge_gitlab_pr_commits() { return $FG_UNSUPPORTED; } # GitLab rebases instead of merging the base in, so there is no merge commit to count

forge_gitlab_ci_runs() { # REPO NUM -> [{id,name,createdAt,startedAt,completedAt,headSha,conclusion,jobs}], startedAt null and jobs []
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/pipelines?per_page=100"); rc=$?
  if [ $rc -ne 0 ]; then
    echo "forge-gitlab: could not read the pipelines of merge request $2: $raw" >&2
    # GitLab answers 403 on /pipelines for a project with CI switched off (confirmed live). Return the dedicated exit
    # code only for that documented refusal shape, so a token or network failure stays a real error.
    if printf '%s' "$raw" | grep -qE '403 Forbidden|HTTP 403|"message":"403'; then return $FG_CI_REFUSED; fi
    return 1
  fi
  out=$(printf '%s' "$raw" | jq -c '[.[] | {id, name: (.name // .source // null), createdAt: .created_at, startedAt: null, completedAt: (.finished_at // .updated_at // null), headSha: .sha, conclusion: .status, jobs: []}]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the pipelines of merge request $2" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_gitlab_label_events() { # REPO NUM LABEL -> [{label,action,at}]
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/merge_requests/$2/resource_label_events?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the label events of merge request $2: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -c --arg label "$3" '[.[] | select((.label.name // "") == $label) | {label: .label.name, action: (if .action=="add" then "labeled" elif .action=="remove" then "unlabeled" else .action end), at: .created_at}]'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the label events of merge request $2" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_gitlab_label_list() { # REPO -> newline-separated label names
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get_all "projects/$GL_ENC/labels?per_page=100"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the labels of $GL_PROJECT: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -r '.[].name'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the labels of $GL_PROJECT" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_gitlab_repo_info() { # REPO -> {defaultBranch, permission, mergePipelines, ciEnabled, latestPipelineStatus, latestPipelineFailureReason}
  _gl_split "$1"
  local raw rc out ciEnabled pl plrc status piid reason
  raw=$(_gl_get "projects/$GL_ENC"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read project $GL_PROJECT: $raw" >&2; return 1; }
  # mergePipelines: true when the project uses merged-results pipelines or merge trains, where the pipeline attached
  # to a merge request runs against a synthetic merge commit, not the branch head; cr_checks compares head_pipeline's
  # own sha to the merge request's head sha exactly, so that comparison never matches on such a project and the merge
  # gate can never see a pipeline for the current head. setup/doctor.sh warns on this; see docs/guide/forge.md.
  # ciEnabled/latestPipelineStatus/latestPipelineFailureReason: setup/doctor.sh's own two new GitLab warnings, CI
  # switched off in the project, and the newest pipeline having failed because the account is not verified (not
  # tied to any one merge request, unlike forge_gitlab_checks' own detection of the same failure shape).
  #
  # Round 9 (item 3): GitLab answers 403 on /pipelines for a project with CI switched off (confirmed live), so the
  # pipelines read is only attempted when builds_access_level says CI is on; a 403 (or any other failure) there is
  # printed but never allowed to fail the whole function -- defaultBranch and permission still come back, with the
  # pipeline fields left null, instead of doctor.sh never being able to show its own "CI is switched off" warning at
  # all because this whole call died first. Also: "glab api ... --paginate" ignores per_page as a result cap and
  # always walks every page (confirmed live and in bin/forge-gitlab.sh's own header notes); _gl_get_all's own
  # per_page=1 was fetching every pipeline in the project's history, one page at a time, for a single value this
  # function only ever reads index [0] of. A single _gl_get (no --paginate) honours per_page=1 as an actual cap.
  ciEnabled=$(printf '%s' "$raw" | jq -r '(.builds_access_level // "disabled") != "disabled"')
  status=""; piid=""; reason=""
  if [ "$ciEnabled" = true ]; then
    pl=$(_gl_get "projects/$GL_ENC/pipelines?per_page=1&order_by=id&sort=desc"); plrc=$?
    if [ $plrc -eq 0 ]; then
      status=$(printf '%s' "$pl" | jq -r '.[0].status // empty')
      piid=$(printf '%s' "$pl" | jq -r '.[0].iid // empty')
      case "$status" in failed|canceled) [ -n "$piid" ] && reason=$(_gl_project_pipeline_failure_reason "$piid");; esac
    else
      echo "forge-gitlab: could not read the newest pipeline of $GL_PROJECT (CI is on): $pl" >&2
    fi
  fi
  out=$(printf '%s' "$raw" | jq -c --argjson ce "$ciEnabled" --arg st "$status" --arg r "$reason" \
    '{defaultBranch: .default_branch, permission: ((.permissions.project_access.access_level // .permissions.group_access.access_level // 0) as $a |
      if $a>=50 then "admin" elif $a>=40 then "maintain" elif $a>=30 then "write" elif $a>=20 then "read" else "none" end),
      mergePipelines: ((.merge_pipelines_enabled // false) or (.merge_trains_enabled // false)),
      ciEnabled: $ce,
      latestPipelineStatus: (if $st=="" then null else $st end),
      latestPipelineFailureReason: (if $r=="" then null else $r end)}'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not build the repo info for $GL_PROJECT" >&2; return 1; }
  printf '%s\n' "$out"
}
# _gl_project_pipeline_failure_reason PIPELINE_IID -> failureReason text on stdout, or empty. Same best-effort
# GraphQL lookup as _gl_pipeline_failure_reason above, but by the project's own pipeline iid directly (Project.pipeline),
# not through a merge request, since setup/doctor.sh's check is not tied to any one merge request.
_gl_project_pipeline_failure_reason() {
  local piid="$1" bodyfile raw rc reason
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glab-gql.XXXXXX")
  jq -nc --arg q 'query($fullPath: ID!, $iid: ID!) { project(fullPath: $fullPath) { pipeline(iid: $iid) { failureReason } } }' \
    --arg fp "$GL_PROJECT" --arg i "$piid" '{query:$q, variables:{fullPath:$fp, iid:$i}}' > "$bodyfile"
  raw=$(_gl_graphql "$bodyfile" 2>/dev/null); rc=$?
  rm -f "$bodyfile"
  [ $rc -eq 0 ] || return 0
  reason=$(printf '%s' "$raw" | jq -r '.data.project.pipeline.failureReason // empty' 2>/dev/null)
  printf '%s' "$reason"
}

forge_gitlab_auth_check() { # REPO -> exit 0 if signed in to that repository's host
  _gl_split "$1"
  glab auth status --hostname "$GL_HOST" >/dev/null 2>&1
}
forge_gitlab_whoami() { # REPO -> the signed-in username on that host
  _gl_split "$1"
  local raw rc out
  raw=$(_gl_get "user"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the signed-in user on $GL_HOST: $raw" >&2; return 1; }
  out=$(printf '%s' "$raw" | jq -r .username); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the signed-in user on $GL_HOST" >&2; return 1; }
  [ -n "$out" ] && [ "$out" != null ] || { echo "forge-gitlab: the signed-in user on $GL_HOST has no username" >&2; return 1; }
  printf '%s\n' "$out"
}

# ---- writes ----
forge_gitlab_create() { # REPO BASE HEAD TITLE BODYFILE [--draft] -> the new merge request's web_url (draft flag ignored)
  _gl_split "$1"
  local title body raw rc url
  title=$(_gl_safe_text "$4")
  body=$(_gl_safe_text "$(cat "$5")")
  raw=$(_gl_api "projects/$GL_ENC/merge_requests" POST "$(jq -nc --arg s "$3" --arg t "$2" --arg ti "$title" --arg d "$body" '{source_branch:$s, target_branch:$t, title:$ti, description:$d}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not create a merge request on $GL_PROJECT: $raw" >&2; return 1; }
  url=$(printf '%s' "$raw" | jq -r '.web_url // empty'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the new merge request on $GL_PROJECT" >&2; return 1; }
  [ -n "$url" ] || { echo "forge-gitlab: the new merge request on $GL_PROJECT has no web_url" >&2; return 1; }
  printf '%s\n' "$url"
}

forge_gitlab_set_title_body() { # REPO NUM TITLE BODYFILE
  _gl_split "$1"
  local num=$2 title body raw rc
  title=$(_gl_safe_text "$3")
  body=$(_gl_safe_text "$(cat "$4")")
  raw=$(_gl_api "projects/$GL_ENC/merge_requests/$num" PUT "$(jq -nc --arg ti "$title" --arg d "$body" '{title:$ti, description:$d}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not set the title and description of merge request $num on $GL_PROJECT: $raw" >&2; return 1; }
}

forge_gitlab_mark_ready() { # REPO NUM -> unsupported: GitLab keeps its existing merge request flow
  echo "forge-gitlab: marking a merge request ready for review is not supported on GitLab (cr_mark_ready)" >&2
  return "$FG_UNSUPPORTED"
}

forge_gitlab_comment() { # REPO NUM --body TEXT | --body-file FILE
  _gl_split "$1"
  local num=$2 flag=$3 val=$4 text raw rc
  case "$flag" in
    --body) text=$(_gl_safe_text "$val");;
    --body-file) text=$(_gl_safe_text "$(cat "$val")");;
    *) echo "forge-gitlab: unsupported comment flag $flag" >&2; return 2;;
  esac
  # A plain note (POST .../notes), never a discussion (POST .../discussions): "glab mr note create" defaults
  # --resolvable to true (confirmed in "glab mr note create --help"), which turns every factory comment into an
  # unresolved discussion thread; cr_unresolved_threads then counts the factory's own review and waiting-for-approval
  # comments, and bin/merge.sh's "unresolved review threads: 0" check would never pass again. The notes endpoint has
  # no such concept: a note is never resolvable, so this cannot happen here regardless of what glab's own CLI default is.
  raw=$(_gl_api "projects/$GL_ENC/merge_requests/$num/notes" POST "$(jq -nc --arg b "$text" '{body:$b}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not post a comment on merge request $num: $raw" >&2; return 1; }
  printf '%s' "$raw" | jq -e '.id' >/dev/null || { echo "forge-gitlab: the comment posted on merge request $num has no id" >&2; return 1; }
}

forge_gitlab_label_create() { # REPO NAME COLOR DESCRIPTION
  _gl_split "$1"
  local color=$3; case "$color" in \#*) ;; *) color="#$color";; esac
  local name desc raw rc
  name=$(_gl_safe_text "$2"); desc=$(_gl_safe_text "$4")
  raw=$(_gl_api "projects/$GL_ENC/labels" POST "$(jq -nc --arg n "$name" --arg c "$color" --arg d "$desc" '{name:$n, color:$c, description:$d}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not create label $name on $GL_PROJECT: $raw" >&2; return 1; }
}
# add_labels/remove_labels on the "edit merge request" endpoint: both take a comma-separated string of label names
# (not a JSON array), documented as such in the GitLab REST API reference for merge requests.
forge_gitlab_label_add() {
  _gl_split "$1"; local raw rc
  raw=$(_gl_api "projects/$GL_ENC/merge_requests/$2" PUT "$(jq -nc --arg l "$3" '{add_labels:$l}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not add label $3 to merge request $2: $raw" >&2; return 1; }
}
forge_gitlab_label_remove() {
  _gl_split "$1"; local raw rc
  raw=$(_gl_api "projects/$GL_ENC/merge_requests/$2" PUT "$(jq -nc --arg l "$3" '{remove_labels:$l}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not remove label $3 from merge request $2: $raw" >&2; return 1; }
}
# One PUT carrying both add_labels and remove_labels, so a reader of the merge request's labels never observes a
# moment where the removed label is gone and the added one has not landed yet (or the reverse).
forge_gitlab_label_swap() { # REPO NUM ADD REMOVE
  _gl_split "$1"; local raw rc
  raw=$(_gl_api "projects/$GL_ENC/merge_requests/$2" PUT "$(jq -nc --arg a "$3" --arg r "$4" '{add_labels:$a, remove_labels:$r}')"); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: could not swap label $4 for $3 on merge request $2: $raw" >&2; return 1; }
}

# update from base: GitLab's REST API has no endpoint that merges the target branch into the source branch (the
# counterpart of GitHub's update-branch); the only API mechanism to catch a merge request up with its target branch is
# the rebase endpoint ("PUT .../rebase"), which is asynchronous. This rebases, then polls
# the merge request (with include_rebase_in_progress=true: without it rebase_in_progress reads back as null, never
# false, confirmed live, so the plain field can never be trusted) until rebase_in_progress clears, and only then calls
# the result "updated" after independently confirming the source branch's diff base really is the target branch's
# current head (detailed_merge_status's need_rebase value is documented to apply to only some merge methods, so it
# cannot be relied on for this either). GitLab can also refresh diff_refs itself a little after rebase_in_progress
# clears, so the base-sha confirmation is retried within the same overall time budget as the rebase wait, not read
# just once. Every step that fails to produce a confirmed answer -- the rebase call itself, a status read, the wait
# timing out, or the base-sha confirmation never matching within the budget -- exits nonzero instead of printing
# "updated": the caller (bin/merge.sh) must treat that as an API error and retry on the next sweep, never as a
# successful update. Because GitLab updates by rebasing, its new head is never a two-parent merge commit, so the clean
# base merge proof (git_clean_base_merge_ok via bin/approval-diff.sh) simply never matches and GitLab keeps today's
# carry-over behavior.
forge_gitlab_update_from_base() { # REPO NUM -> prints updated or conflict on exit 0; exits nonzero (retry later) otherwise
  _gl_split "$1"
  local num=$2 out rc i snap rip err base tb thead rip_seen=0
  out=$(_gl_api "projects/$GL_ENC/merge_requests/$num/rebase" PUT '{}'); rc=$?
  [ $rc -eq 0 ] || { echo "forge-gitlab: rebase of $num failed: $out" >&2; return 1; }
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    snap=$(_gl_get "projects/$GL_ENC/merge_requests/$num?include_rebase_in_progress=true"); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not read merge request $num after rebase: $snap" >&2; return 1; }
    # Joined with "~", not @tsv's tab: see the matching note in forge_gitlab_checks above. merge_error is null/empty
    # for most of this function's life, which is exactly the field "read" would otherwise shift away.
    local fields; fields=$(printf '%s' "$snap" | jq -r '[(.rebase_in_progress|tostring), (.merge_error//""), (.diff_refs.base_sha//""), (.target_branch//"")] | join("~")'); rc=$?
    [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse merge request $num status after rebase" >&2; return 1; }
    IFS='~' read -r rip err base tb <<< "$fields"
    if [ "$rip" != "false" ]; then
      [ "${FORGE_GITLAB_POLL_FAST:-0}" = 1 ] || sleep 5   # test hook: skip the wait between polls
      continue
    fi
    rip_seen=1
    if printf '%s' "$err" | grep -qi 'conflict\|rebase'; then echo conflict; return 0; fi
    if [ -n "$base" ] && [ -n "$tb" ]; then
      thead=$(_gl_get "projects/$GL_ENC/repository/branches/$(printf '%s' "$tb" | sed 's#/#%2F#g')"); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not read the $tb branch head: $thead" >&2; return 1; }
      thead=$(printf '%s' "$thead" | jq -r '.commit.id // empty'); rc=$?
      [ $rc -eq 0 ] || { echo "forge-gitlab: could not parse the $tb branch head" >&2; return 1; }
      [ -n "$thead" ] && [ "$base" = "$thead" ] && { echo updated; return 0; }
    fi
    [ "${FORGE_GITLAB_POLL_FAST:-0}" = 1 ] || sleep 5   # diff_refs can refresh a little after rebase_in_progress clears: retry within the same budget
  done
  if [ "$rip_seen" = 1 ]; then
    echo "forge-gitlab: $num is not yet based on the current $tb head after rebase (base=${base:-?}, $tb head=${thead:-?})" >&2
  else
    echo "forge-gitlab: rebase of $num did not finish within the wait window" >&2
  fi
  return 1
}

# squash merge: PUT .../merge with squash true and squash_commit_message, never the merge_when_pipeline_succeeds
# field (its absence is what "no auto-merge" means on this endpoint; glab's own CLI "--auto-merge" flag, which
# defaults on in 1.134.0, has no bearing here at all since this is no longer a "glab mr merge" call). EXPECTED_HEAD_SHA
# is required, not optional: it must be the exact commit bin/merge.sh already verified clean, reviewed and approved
# (never read fresh here, which would leave a gap for an unreviewed push to slip through), and it is validated as a
# plain 40 or 64 character hex sha before any write is attempted, since passing an empty or malformed value to "sha"
# would either be rejected in a confusing way or, worse, be silently ignored. Squash message carries both the subject
# and body, since a squash merge has one resulting commit message, not GitHub's separate --subject/--body. GitLab's
# own documented failure responses for this endpoint are 405 (not mergeable: closed, already merged, has conflicts),
# 406 (the given sha no longer matches the source branch's actual head) and 401/403 (not authorized); _gl_api already
# treats any nonzero glab exit as a failure and surfaces GitLab's own response text, so every one of those (405, 406,
# and any other status GitLab might return, such as 409 or 422) is reported with GitLab's own message, never silently
# taken as success.
forge_gitlab_squash_merge() { # REPO NUM SUBJECT BODY EXPECTED_HEAD_SHA
  _gl_split "$1"
  local sha="${5:-}"
  if ! [[ "$sha" =~ ^[0-9a-f]{40}$ ]] && ! [[ "$sha" =~ ^[0-9a-f]{64}$ ]]; then
    echo "forge-gitlab: refusing to squash merge $2: the expected head sha is missing or not a valid 40 or 64 character hex sha: '$sha'" >&2
    return 2
  fi
  local subj body msg out rc
  subj=$(_gl_safe_text "$3"); body=$(_gl_safe_text "$4")
  msg=$(printf '%s\n\n%s' "$subj" "$body")
  out=$(_gl_api "projects/$GL_ENC/merge_requests/$2/merge" PUT "$(jq -nc --arg m "$msg" --arg s "$sha" '{squash:true, squash_commit_message:$m, sha:$s}')"); rc=$?
  if [ $rc -ne 0 ]; then echo "forge-gitlab: squash merge of $2 failed: $out" >&2; return $rc; fi
  printf '%s' "$out" | jq -r '"state: \(.state), merge commit: \(.merge_commit_sha // "none")"'
  return 0
}

# ---- batch merge support (GitLab is never batched) ----
forge_gitlab_create_branch() { echo "forge-gitlab: cr_create_branch is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
forge_gitlab_delete_branch() { echo "forge-gitlab: cr_delete_branch is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
forge_gitlab_merge_into() { echo "forge-gitlab: cr_merge_into is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
forge_gitlab_commit_checks() { echo "forge-gitlab: cr_commit_checks is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
forge_gitlab_commit_tree() { echo "forge-gitlab: cr_commit_tree is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
forge_gitlab_base_strict() { echo "forge-gitlab: cr_base_strict is not supported on GitLab" >&2; return "$FG_UNSUPPORTED"; }
