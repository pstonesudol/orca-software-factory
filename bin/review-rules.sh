#!/bin/bash
# review-rules.sh list KEY HEAD [PR] [BASE]         write and print the canonical changed-file list cache path (reuse an existing list)
# review-rules.sh block KEY HEAD [PR] [BASE]        print the changed-files checklist and matching language rules for a review request;
#                                                  always fetches origin/<base> first and rebuilds the list for HEAD (replacing the cache)
# review-rules.sh rules LIST_FILE                  print only the language rule blocks that apply to the files in LIST_FILE
# review-rules.sh verify KEY HEAD REPLY_FILE [BASE] compare the FILE lines in REPLY_FILE with the canonical list shown by block
# review-rules.sh summary KEY HEAD REPLY_FILE [BASE] print only the one-line file summary for the posted review comment
# review-rules.sh followup HEAD VERIFY_OUTPUT_FILE print the shared send-back body for an incomplete FILE checklist,
#                                                  given the verify output (MISSING/NOREASON/EXTRA lines) in a file
#
# The optional BASE ref scopes the list to BASE..HEAD for a short review; the cache name carries
# the base so a short list never collides with the full list for the same head. The canonical list
# is a TSV cache at $TMP/review-files-<KEY>-<head12>.tsv (or ...-b<base12>.tsv with BASE) with one
# status<TAB>path row per file: A, M, D, or R <oldpath>. Git is authoritative and supplies
# the rename source; when git is unavailable and a PR number is given, the forge file list is
# used instead. block refreshes origin/<base> in the worktree and rebuilds the list to a
# temporary file before replacing the cache, so a reply is checked against the list it was
# shown; verify and summary never fetch or rebuild an existing list, and only build one when
# none exists. If the block fetch fails it warns on stderr and uses the existing ref; if the
# rebuild fails block behaves as no list and removes any old cache. Paths containing a newline
# or tab cannot be stored in the line-based cache: they are dropped, counted in
# $TMP/review-files-<KEY>-<head12>.tsv.unlistable, and reported; that side file is replaced or
# removed together with the list.
#
# Exit codes: list 0 written, 4 no list; block 0 printed (with a fallback request when no list);
# rules 0; verify 0 complete, 3 incomplete, 4 no list; summary 0 printed, 4 no list; followup always 0.
# This script is read only: it writes only under $TMP and treats every path and rule line as data.
. "$(dirname "$0")/lib.sh"

closing_rule() {
  printf '%s\n' "Report only a problem you can explain with a concrete failure (the input, the step, the wrong result). Leave out anything you cannot explain that way, so the number of weak findings does not grow."
}

cache_file() { # KEY HEAD [BASE]
  if [ -n "${3:-}" ]; then
    printf '%s/review-files-%s-%s-b%s.tsv' "$TMP" "$1" "${2:0:12}" "${3:0:12}"
  else
    printf '%s/review-files-%s-%s.tsv' "$TMP" "$1" "${2:0:12}"
  fi
}

path_listable() { # PATH -> 1 when the path holds a newline or tab the line-based cache cannot store
  case "$1" in
    *$'\n'*|*$'\t'*) return 1;;
  esac
  return 0
}

parse_git_name_status() { # RAW OUT -> prints count of unlistable paths, appends status<TAB>path rows to OUT
  local raw=$1 out=$2 status st old new path count=0
  while IFS= read -r -d '' status; do
    [ -n "$status" ] || continue
    st=${status:0:1}
    case "$st" in
      R|C)
        IFS= read -r -d '' old || old=""
        IFS= read -r -d '' new || new=""
        if [ -z "$new" ] || ! path_listable "$old" || ! path_listable "$new"; then
          count=$((count + 1))
          continue
        fi
        printf '%s %s\t%s\n' "$st" "$old" "$new" >> "$out"
        ;;
      *)
        IFS= read -r -d '' path || path=""
        if [ -z "$path" ]; then continue; fi
        if ! path_listable "$path"; then
          count=$((count + 1))
          continue
        fi
        printf '%s\t%s\n' "$st" "$path" >> "$out"
        ;;
    esac
  done < "$raw"
  printf '%s\n' "$count"
}

parse_forge_files() { # RAW OUT -> prints count of unlistable paths, appends status<TAB>path rows to OUT
  local raw=$1 out=$2 path prev count=0
  while IFS= read -r -d '' path; do
    IFS= read -r -d '' prev || prev=""
    [ -n "$path" ] || continue
    if ! path_listable "$path" || { [ -n "$prev" ] && ! path_listable "$prev"; }; then
      count=$((count + 1))
      continue
    fi
    if [ -n "$prev" ] && [ "$prev" != "$path" ]; then
      printf 'R %s\t%s\n' "$prev" "$path" >> "$out"
    else
      printf 'M\t%s\n' "$path" >> "$out"
    fi
  done < "$raw"
  printf '%s\n' "$count"
}

write_list() { # KEY HEAD [PR] [BASE] -> build the list from the worktree (or the forge) and replace the cache; prints its path
  local key=$1 head=${2:-} pr=${3:-} base=${4:-}
  local cache claim
  cache=$(cache_file "$key" "$head" "$base")
  local tmp="${cache}.tmp.$$"
  local tmp_side="${cache}.unlistable.tmp.$$"
  local raw="${cache}.raw.$$"
  local got=0 unlistable=0
  : > "$tmp" || return 4
  local w=""
  w=$(worktree_of "$key")
  if [ -n "$base" ]; then
    claim="$(claim_dir "$key")/state.json"
    if { [ -f "$TMP/$key-short-scope.tsv" ] && [ ! -s "$TMP/$key-short-scope.tsv" ] \
      && [ -f "$claim" ] && jq -e --arg b "$base" --arg h "$head" '.reviewMode=="short" and .reviewShortBase==$b and .reviewScopeHead==$h' "$claim" >/dev/null 2>&1; } \
      || { [ -x "$SF/bin/review-scope.sh" ] && [ -n "$w" ] && "$SF/bin/review-scope.sh" base-merge "$key" "$base" "$head" >/dev/null 2>&1; }; then
      got=1
    elif [ -n "$w" ] && [ -d "$w" ] && [ -n "$head" ]; then
      if git -C "$w" diff --name-status -M -z "$base..$head" > "$raw" 2>/dev/null; then
        got=1
        unlistable=$(parse_git_name_status "$raw" "$tmp")
      fi
    fi
  elif [ -n "$w" ] && [ -d "$w" ] && [ -n "$head" ]; then
    if git -C "$w" diff --name-status -M -z "origin/$BASE_BRANCH...$head" > "$raw" 2>/dev/null; then
      got=1
      unlistable=$(parse_git_name_status "$raw" "$tmp")
    fi
  fi
  rm -f "$raw"
  if [ "$got" != 1 ] && [ -n "$pr" ]; then
    local json=""
    if json=$(cr_view "$REPO_GH" "$pr" files 2>/dev/null) && printf '%s' "$json" | jq -e '((if type=="array" then . else .files end) | type)=="array"' >/dev/null 2>&1; then
      if printf '%s' "$json" | jq -j '(if type=="array" then . else .files end) | .[] | (.path // "") + "\u0000" + (.previousPath // "") + "\u0000"' > "$raw" 2>/dev/null; then
        got=1
        unlistable=$(parse_forge_files "$raw" "$tmp")
      fi
    fi
    rm -f "$raw"
  fi
  if [ "$got" != 1 ]; then
    rm -f "$tmp" "$tmp_side"
    return 4
  fi
  case "$unlistable" in ''|*[!0-9]*) unlistable=0;; esac
  if [ "$unlistable" -gt 0 ]; then
    if ! printf '%s\n' "$unlistable" > "$tmp_side"; then
      rm -f "$tmp" "$tmp_side"
      return 4
    fi
  else
    rm -f "$tmp_side"
  fi
  if ! mv "$tmp" "$cache"; then
    rm -f "$tmp" "$tmp_side"
    return 4
  fi
  if [ "$unlistable" -gt 0 ]; then
    if ! mv "$tmp_side" "${cache}.unlistable"; then
      rm -f "$tmp_side" "$cache" "${cache}.unlistable"
      return 4
    fi
  else
    rm -f "${cache}.unlistable"
  fi
  printf '%s\n' "$cache"
  return 0
}

cmd_list() { # KEY HEAD [PR] [BASE] -> reuse an existing list, otherwise build one
  local key=$1 head=${2:-} pr=${3:-} base=${4:-}
  local cache
  cache=$(cache_file "$key" "$head" "$base")
  if [ -f "$cache" ]; then
    printf '%s\n' "$cache"
    return 0
  fi
  write_list "$key" "$head" "$pr" "$base" || { rm -f "${cache}.unlistable"; return 4; }
}

key_from_list_file() { # LIST_FILE -> KEY when the name matches review-files-<KEY>-<head12>.tsv
  local base=${1##*/}
  case "$base" in
    review-files-*-*.tsv) ;;
    *) return 1;;
  esac
  base=${base#review-files-}
  base=${base%.tsv}
  base=$(printf '%s' "$base" | sed -E 's/-b[0-9a-f]+$//')
  printf '%s\n' "${base%-*}"
}

rules_shell() {
  cat <<'EOF'
### Shell review rules
Read every changed shell file and check these failure patterns:
- Failed reads: a failed command substitution, file read, forge call or label read must not be treated as an empty result or "nothing to do". Check the exit status and handle the error explicitly; an unreadable value is unknown, not false or empty.
- Input and option values: quote every variable, use -- before paths, and never let file contents, names or rule text become options, globs or executable code. Compare paths exactly as data, not as a regex or a glob.
- Parsing: handle delimiters by their type and length, not by counting characters. Keep prefixes such as list and blockquote markers on rewritten lines, preserve indented code and tables, and do not rewrite literal input.
- Lock ownership: acquire a lock for the same resource you later release, and release it only while you still own it. Renew long-held locks inside long waits, and never release a lock that another process took over or that is not yours.
- Partial state and retries: update related claim fields in one write. Apply the same hold, security and ownership guards in every predicate, scope pending work to the matching ticket or pull request, and clear stale journaled fields on reclaim.
- Progress and ordering: a retry or wake must make progress; do not loop on a state that refuses to act. Select records for the current head before taking the latest one, and check the head again before using a late result.
- Environment differences: scripts must behave the same on macOS bash 3.2 with BSD tools and on Linux GNU tools. Avoid non-portable options, and test both parsing and quoting of paths and values.
- Report only a problem you can explain with a concrete failure (the input, the step, the wrong result). Leave out anything you cannot explain that way, so the number of weak findings does not grow.
EOF
}

rules_python() {
  cat <<'EOF'
### Python review rules
Read every changed Python file and check these failure patterns:
- Failed reads: a failed request, database read, file read or parse must not become an empty list or default value that looks like "nothing there". Catch only expected exceptions, log or surface the error, and do not report success.
- Validation at boundaries: validate schemes, hosts, paths and lengths before rewriting or storing input. Do not silently prepend a scheme or coerce invalid input into a value that passes a later check; keep explicit unsupported values so validation rejects them.
- Normalize before comparing: strip whitespace, trailing slashes and case consistently on both sides of a self-reference, redirect, ownership or duplicate check. Compare normalized values with a clear rule, and keep security checks ahead of development or debug early returns.
- Locks and shared state: release a lock only in the process and scope that still holds it. Use context managers or try/finally so an exception cannot leak or release a lock owned by another request, and keep check-and-update steps atomic where concurrent requests share data.
- Save and side effects: an error from a save, redirect, email or external call must reach the caller or user. Do not swallow it, leave a success response in place, or report success after a failed write.
- Unsaved and concurrent changes: when data is reloaded or a request returns late, do not overwrite newer edits or state. Detect if the value changed since the request started, or lock the edit, before replacing it.
- Environment and defaults: do not let a development or debug branch skip checks that keep production safe. A default or fallback value must not turn an invalid configuration into an accepted one.
- Tests and edge values: cover empty input, missing fields, unsupported schemes, trailing slashes, case differences and retry paths with concrete expected results.
- Report only a problem you can explain with a concrete failure (the input, the step, the wrong result). Leave out anything you cannot explain that way, so the number of weak findings does not grow.
EOF
}

rules_typescript() {
  cat <<'EOF'
### TypeScript and JavaScript review rules
Read every changed TypeScript or JavaScript file and check these failure patterns:
- Failed reads: a failed fetch, query or parse must not render as an empty list or "nothing there". Show the load error and distinguish unknown data from empty data.
- Failed writes and actions: show every save, delete, reorder, hide and show error to the user. Do not stop a spinner or silently roll back while a success message remains. Read the real error shape, including field details, and render the reason, not only a generic message.
- Pending state and ordering: disable or serialize moves, saves and other mutations while one is pending so replies cannot arrive out of order and persist a different value or order than the screen shows. Apply late responses only if they still match the current request and state.
- Unsaved edits: initialize a form draft from server data once, and do not overwrite fields when a background refetch or a save response arrives after the user changed them. Track a dirty flag or keep edits made while a save is in progress.
- Input normalization: do not rewrite explicit schemes or invalid values into something that passes validation. Keep the original input for the server to reject, and show the server's validation details and the field that failed.
- Async cleanup and errors: handle rejected promises, ignore stale responses after unmount or a newer request, and clean up timers and subscriptions. Do not leave an unhandled rejection.
- Accessibility and visible state: errors are announced or shown near the control, and a disabled or busy state is accurate for screen readers.
- Report only a problem you can explain with a concrete failure (the input, the step, the wrong result). Leave out anything you cannot explain that way, so the number of weak findings does not grow.
EOF
}

cmd_rules() { # LIST_FILE
  local list_file=${1:-}
  [ -n "$list_file" ] && [ -f "$list_file" ] || return 0
  local lang_shell=0 lang_python=0 lang_ts=0
  local key="" w=""
  if key=$(key_from_list_file "$list_file"); then
    w=$(worktree_of "$key")
  fi
  local line status path base lower first
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      *$'\t'*) ;;
      *) continue;;
    esac
    status=${line%%$'\t'*}
    path=${line#*$'\t'}
    base=${path##*/}
    lower=$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')
    case "$lower" in
      *.sh|*.bash|*.zsh) lang_shell=1;;
      *.py) lang_python=1;;
      *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs) lang_ts=1;;
      *)
        case "$lower" in
          *.*) ;;
          *)
            if [ "$lang_shell" != 1 ] && [ -n "$w" ] && [ -f "$w/$path" ]; then
              IFS= read -r first < "$w/$path" || first=""
              if printf '%s\n' "$first" | grep -Eq '^#!.*[[:space:]/](ba|z|da|k)?sh([[:space:]]|$)'; then
                lang_shell=1
              fi
            fi;;
        esac;;
    esac
  done < "$list_file"
  [ "$lang_shell" = 1 ] && rules_shell
  [ "$lang_python" = 1 ] && rules_python
  [ "$lang_ts" = 1 ] && rules_typescript
  return 0
}

cmd_block() { # KEY HEAD [PR] [BASE]
  local key=$1 head=${2:-} pr=${3:-} base=${4:-}
  if [ -z "$base" ] && [ -n "$pr" ] && ! [[ "$pr" =~ ^[0-9]+$ ]]; then base=$pr; pr=""; fi
  local list="" rc=0 w="" cache=""
  cache=$(cache_file "$key" "$head" "$base")
  w=$(worktree_of "$key")
  if [ -n "$w" ] && [ -d "$w" ]; then
    if ! git -C "$w" fetch --quiet origin "$BASE_BRANCH" >/dev/null 2>&1; then
      printf '%s\n' "review-rules: fetch of origin/$BASE_BRANCH failed for $key head ${head:0:7}; using the existing ref" >&2
    fi
  fi
  if list=$(write_list "$key" "$head" "$pr" "$base" 2>/dev/null); then
    rc=0
  else
    rc=$?
    rm -f "$cache" "${cache}.unlistable"
    list=""
  fi
  printf '%s\n' "## Changed files checklist"
  printf '\n'
  if [ "$rc" = 0 ] && [ -n "$list" ]; then
    local total u status path note line
    total=$(wc -l < "$list" | tr -d ' ')
    if [ -n "$base" ]; then
      printf '%s\n' "The factory listed every file in the diff since ${base:0:12} ($total files). Reply with exactly one line per file, after the REVIEW, HEAD and MODEL lines and before the findings, in one of these shapes:"
    else
      printf '%s\n' "The factory listed every file in the diff against origin/$BASE_BRANCH ($total files). Reply with exactly one line per file, after the REVIEW, HEAD and MODEL lines and before the findings, in one of these shapes:"
    fi
    printf '%s\n' "FILE <path>: reviewed"
    printf '%s\n' "FILE <path>: skipped - <reason>"
    printf '%s\n' "Generated and lock files may be skipped with a reason. A deleted file is listed too. A renamed file is listed under its new path with the old path shown in brackets. Write only the path in the FILE line, without the note in brackets. The factory compares these lines with the real diff, not with your own count."
    printf '\n%s\n' "Files to account for:"
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      status=${line%%$'\t'*}
      path=${line#*$'\t'}
      note=""
      case "$status" in
        D) note=" (deleted)";;
        R\ *) note=" (renamed from ${status#R })";;
        C\ *) note=" (copied from ${status#C })";;
      esac
      printf -- '- %s%s\n' "$path" "$note"
    done < "$list"
    u=0
    [ -f "${list}.unlistable" ] && u=$(cat "${list}.unlistable" 2>/dev/null || echo 0)
    case "$u" in ''|*[!0-9]*) u=0;; esac
    if [ "$u" -gt 0 ]; then
      printf '\n%s\n' "Unlistable paths: $u path(s) contain a newline or tab and could not be listed; read the diff and include a FILE line for each."
    fi
    printf '\n%s\n' "$(closing_rule)"
    local rule_text=""
    rule_text=$(cmd_rules "$list")
    if [ -n "$rule_text" ]; then
      printf '\n%s\n' "$rule_text"
    fi
  else
    printf '%s\n' "The changed file list could not be read automatically for this review. Read the diff against origin/$BASE_BRANCH yourself and reply with exactly one line per file, after the REVIEW, HEAD and MODEL lines and before the findings, in one of these shapes:"
    printf '%s\n' "FILE <path>: reviewed"
    printf '%s\n' "FILE <path>: skipped - <reason>"
    printf '%s\n' "Generated and lock files may be skipped with a reason. A deleted file is listed too. Write only the path in the FILE line, without the note in brackets."
    printf '\n%s\n' "$(closing_rule)"
  fi
  return 0
}

parse_reply() { # REPLY_FILE -> TSV code<TAB>path rows (R reviewed, S skipped with reason, N skipped without reason)
  awk '
    {
      line=$0
      sub(/[[:space:]]+$/, "", line)
      if (substr(line, 1, 5) != "FILE ") next
      rest=substr(line, 6)
      if (length(rest) >= 10 && substr(rest, length(rest) - 9) == ": reviewed") {
        path=substr(rest, 1, length(rest) - 10)
        if (path != "") print "R\t" path
        next
      }
      pos=0; idx=0; s=rest
      while ((p=index(s, ": skipped - ")) > 0) {
        idx = pos + p
        s = substr(s, p + 12)
        pos = idx + 11
      }
      if (idx > 0) {
        path=substr(rest, 1, idx - 1)
        reason=substr(rest, idx + 12)
        if (path != "") {
          if (reason ~ /[^[:space:]]/) print "S\t" path
          else print "N\t" path
        }
        next
      }
      if (substr(rest, length(rest) - 10) == ": skipped -") {
        path=substr(rest, 1, length(rest) - 11)
        if (path != "") print "N\t" path
        next
      }
      if (length(rest) >= 9 && substr(rest, length(rest) - 8) == ": skipped") {
        path=substr(rest, 1, length(rest) - 9)
        if (path != "") print "N\t" path
        next
      }
    }
  ' "$1"
}

compare_report() { # KEY HEAD REPLY_FILE [BASE] -> MISSING/NOREASON/EXTRA/UNLISTABLE lines and final SUMMARY: line
  local key=$1 head=$2 reply=$3 base=${4:-}
  local list="" rc=0
  list=$(cmd_list "$key" "$head" "" "$base" 2>/dev/null) || rc=$?
  if [ "$rc" != 0 ] || [ -z "$list" ]; then return 4; fi
  local rp="${list}.reply.$$"
  : > "$rp" || return 4
  if [ -n "$reply" ] && [ -f "$reply" ] && [ -r "$reply" ]; then
    parse_reply "$reply" > "$rp"
  fi
  local unlist=0
  [ -f "${list}.unlistable" ] && unlist=$(cat "${list}.unlistable" 2>/dev/null || echo 0)
  case "$unlist" in ''|*[!0-9]*) unlist=0;; esac
  awk -F '\t' -v unlist="$unlist" '
    FILENAME == ARGV[1] {
      rcode[$2]=$1
      if (!($2 in rseen)) { rseen[$2]=1; rorder[++rn]=$2 }
      next
    }
    {
      n++
      inlist[$2]=1
      if ($2 in rcode) {
        c=rcode[$2]
        if (c == "R") { reviewed++; accounted++ }
        else if (c == "S") { skipped++; accounted++ }
        else { noreason++; nr[++un]=$2 }
      } else {
        missing++
        miss[++mn]=$2
      }
    }
    END {
      for (i=1; i<=mn; i++) print "MISSING " miss[i]
      for (i=1; i<=un; i++) print "NOREASON " nr[i]
      for (i=1; i<=rn; i++) if (!(rorder[i] in inlist)) { extra++; ext[++en]=rorder[i] }
      for (i=1; i<=en; i++) print "EXTRA " ext[i]
      if (unlist > 0) print "UNLISTABLE " unlist " path(s) could not be listed (contain a newline or tab); check the diff manually."
      line="SUMMARY: Files: " accounted+0 " of " n+0 " accounted for, " skipped+0 " skipped"
      bad=missing+noreason
      named=0
      if (bad > 0) {
        shown=bad; if (shown > 10) shown=10
        line=line ", " bad " not accounted for: "
        c=0
        for (i=1; i<=mn && c<shown; i++) { if (c>0) line=line ", "; line=line miss[i]; c++ }
        for (i=1; i<=un && c<shown; i++) { if (c>0) line=line ", "; line=line nr[i]; c++ }
        if (bad > shown) line=line " and " (bad-shown) " more"
        named=shown
      }
      if (extra > 0) {
        rem=10-named; if (rem < 0) rem=0
        shown=extra; if (shown > rem) shown=rem
        if (shown > 0) {
          line=line ", " extra " not in the diff: "
          c=0
          for (i=1; i<=en && c<shown; i++) { if (c>0) line=line ", "; line=line ext[i]; c++ }
          if (extra > shown) line=line " and " (extra-shown) " more"
        } else {
          line=line ", " extra " not in the diff and " extra " more"
        }
      }
      if (unlist > 0) line=line ", " unlist " unlistable path(s)"
      line=line "."
      print line
    }
  ' "$rp" "$list"
  rm -f "$rp"
  return 0
}

cmd_verify() { # KEY HEAD REPLY_FILE [BASE]
  local report="" rc=0
  report=$(compare_report "$2" "$3" "$4" "${5:-}") || rc=$?
  if [ "$rc" = 4 ] || [ -z "$report" ]; then return 4; fi
  local details summary bad
  details=$(printf '%s\n' "$report" | grep -v '^SUMMARY: ' || true)
  [ -n "$details" ] && printf '%s\n' "$details"
  summary=$(printf '%s\n' "$report" | grep -m1 '^SUMMARY: ' || true)
  [ -n "$summary" ] && printf '%s\n' "$summary"
  bad=$(printf '%s\n' "$report" | grep -c -E '^(MISSING|NOREASON|EXTRA) ' || true)
  case "$bad" in ''|*[!0-9]*) bad=0;; esac
  if [ "$bad" -gt 0 ]; then return 3; fi
  return 0
}

cmd_summary() { # KEY HEAD REPLY_FILE [BASE]
  local report="" rc=0
  report=$(compare_report "$2" "$3" "$4" "${5:-}") || rc=$?
  if [ "$rc" = 4 ] || [ -z "$report" ]; then return 4; fi
  printf '%s\n' "$report" | sed -n 's/^SUMMARY: //p' | head -1
  return 0
}

cmd_followup() { # HEAD VERIFY_OUTPUT_FILE
  local head=${1:-} vfile=${2:-}
  local missing="" noreason="" extra=""
  if [ -n "$vfile" ] && [ -f "$vfile" ]; then
    missing=$(sed -n 's/^MISSING //p' "$vfile")
    noreason=$(sed -n 's/^NOREASON //p' "$vfile")
    extra=$(sed -n 's/^EXTRA //p' "$vfile")
  fi
  printf '%s\n' "The reply for head $head does not account for every changed file."
  if [ -n "$missing" ]; then printf '\n%s\n' "No FILE line:"; printf '%s\n' "$missing"; fi
  if [ -n "$noreason" ]; then printf '\n%s\n' "Skipped without a reason:"; printf '%s\n' "$noreason"; fi
  if [ -n "$extra" ]; then printf '\n%s\n' "Not in the diff:"; printf '%s\n' "$extra"; fi
  printf '\n%s\n' "Reply with exactly one line per file, in one of these shapes:"
  printf '%s\n' "FILE <path>: reviewed"
  printf '%s\n' "FILE <path>: skipped - <reason>"
  printf '\n%s\n' "Send the complete review again: the REVIEW, HEAD and MODEL lines, one FILE line for every changed file, not only the missing ones, then all findings. The second reply is what gets posted, so a reply with only the missing lines would be rejected or would lose the findings."
  printf '\n%s\n' "Write only the path in the FILE line, without the note in brackets."
  printf '\n%s\n' "Read the missing files before marking them reviewed."
  return 0
}

CMD=${1:-}
case "$CMD" in
  list) cmd_list "${2:-}" "${3:-}" "${4:-}" "${5:-}";;
  block) cmd_block "${2:-}" "${3:-}" "${4:-}" "${5:-}";;
  rules) cmd_rules "${2:-}";;
  verify) cmd_verify "$@";;
  summary) cmd_summary "$@";;
  followup) cmd_followup "${2:-}" "${3:-}";;
  *) echo "usage: review-rules.sh list|block|rules|verify|summary|followup ..." >&2; exit 1;;
esac
