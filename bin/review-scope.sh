#!/bin/bash
# review-scope.sh decide KEY [PR] [HEAD]   decide and record the review scope for HEAD on the claim
# review-scope.sh lines KEY APPROVED [HEAD] print the changed code line count for APPROVED..HEAD
# review-scope.sh paths KEY APPROVED [HEAD] print the code files in APPROVED..HEAD, one per line
# decide runs under the per-ticket claim lock and prints either "short <approved-head>" or
# "full <reason>"; it records reviewMode, reviewScopeHead and reviewShortBase on the claim and
# writes the scoped changed-file list and diff stat to $TMP/<KEY>-short-scope.tsv and .diff.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2

fail_closed_path() { # LOWERCASE_PATH
  local p=$1 b=${1##*/}
  case "$p" in
    .github/*|.github) return 0;;
    .gitlab/*|.gitlab) return 0;;
  esac
  case "$b" in
    .gitlab-ci.yml) return 0;;
    dockerfile*|containerfile*) return 0;;
    sudoers*|*.service|*.plist|authorized_keys|known_hosts|codeowners) return 0;;
    opencode.json|opencode.jsonc|.claude.json|.mcp.json|.cursorrules|.windsurfrules) return 0;;
    *_migration.*) return 0;;
  esac
  case "/$p/" in
    */.env*/*|*/*secret*/*|*/*credential*/*|*/id_rsa*/*|*/id_ed25519*/*|*/*.pem/*|*/*.key/*) return 0;;
    */migrate/*|*/migration/*|*/migrations/*|*/alembic/versions/*) return 0;;
    */.claude/*|*/.codex/*|*/.cursor/*|*/.gemini/*|*/.opencode/*) return 0;;
  esac
  return 1
}

code_path() { # LOWERCASE_PATH
  local p=$1 ext=""
  case "$p" in
    *.*) ext=${p##*.};;
  esac
  case "$ext" in
    sh|bash|zsh|mjs|cjs|js|jsx|ts|tsx|py|rb|go|rs|java|kt|swift|c|h|cc|cpp|hpp|cs|php|sql|html|css|scss|vue|svelte|json|yml|yaml|toml|tsv|csv|ofk) return 0;;
  esac
  case "$p" in
    shim/*)
      case "${p#shim/}" in
        */*) ;;
        ?*) return 0;;
      esac;;
    automations/*.txt) return 0;;
  esac
  return 1
}

skip_path() { # LOWERCASE_PATH
  local p=$1 ext=""
  case "$p" in
    *.*) ext=${p##*.};;
  esac
  case "$ext" in
    md|rst|adoc|txt|png|jpg|jpeg|gif|webp|ico|svg) return 0;;
  esac
  return 1
}

# analyze_range W BASE HEAD: classify every changed file in BASE..HEAD. Sets ANALYZE_FAIL (0 ok, 1 full),
# ANALYZE_REASON, ANALYZE_LINES, ANALYZE_CODE_PATHS (newline separated) and ANALYZE_FILE_ROWS
# (status<TAB>path per unchanged file).
analyze_range() {
  local w=$1 base=$2 head=$3 work raw nums records line hdr oldmode newmode status p newp
  local a d lookup lp kind total=0 code_paths="" file_rows="" fail=0 reason=""
  work=$(mktemp -d "$TMP/review-scope.XXXXXX") || { ANALYZE_FAIL=1; ANALYZE_REASON="unparseable range"; return 1; }
  raw="$work/raw"; nums="$work/nums"; records="$work/records"
  : > "$raw" || { rm -rf "$work"; ANALYZE_FAIL=1; ANALYZE_REASON="unparseable range"; return 1; }
  : > "$nums" || { rm -rf "$work"; ANALYZE_FAIL=1; ANALYZE_REASON="unparseable range"; return 1; }
  : > "$records" || { rm -rf "$work"; ANALYZE_FAIL=1; ANALYZE_REASON="unparseable range"; return 1; }
  if ! git -C "$w" diff --raw -z "$base".."$head" > "$raw" 2>/dev/null; then
    rm -rf "$work"; ANALYZE_FAIL=1; ANALYZE_REASON="range-unreadable"; return 1
  fi
  while IFS= read -r -d '' hdr; do
    [ -n "$hdr" ] || continue
    case "$hdr" in
      :?*) ;;
      *) fail=1; reason="unparseable range"; break;;
    esac
    read -r oldmode newmode _ _ status <<< "$hdr"
    oldmode=${oldmode#:}
    case "$oldmode:$newmode" in
      [0-7][0-7][0-7][0-7][0-7][0-7]:[0-7][0-7][0-7][0-7][0-7][0-7]) ;;
      *) fail=1; reason="unparseable range"; break;;
    esac
    [ -n "$status" ] || { fail=1; reason="unparseable range"; break; }
    case "$status" in
      R*|C*)
        if ! IFS= read -r -d '' _ || ! IFS= read -r -d '' newp; then
          fail=1; reason="unparseable range"; break
        fi
        fail=1; reason="rename $newp"; break;;
      A|M|D) ;;
      *) fail=1; reason="unparseable range"; break;;
    esac
    if ! IFS= read -r -d '' p; then
      fail=1; reason="unparseable range"; break
    fi
    [ -n "$p" ] || { fail=1; reason="unparseable range"; break; }
    case "$p" in
      *$'\t'*|*$'\n'*) fail=1; reason="unparseable range"; break;;
    esac
    if [ "$status" = M ] || [ "$status" = A ] || [ "$status" = D ]; then
      if [ "$oldmode" = 120000 ] || [ "$newmode" = 120000 ]; then
        fail=1; reason="symlink $p"; break
      fi
      if [ "$oldmode" = 160000 ] || [ "$newmode" = 160000 ]; then
        fail=1; reason="submodule $p"; break
      fi
      if [ "$oldmode" != "$newmode" ] && [ "$oldmode" != 000000 ]; then
        fail=1; reason="mode-change $p"; break
      fi
    fi
    lp=$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')
    if fail_closed_path "$lp"; then
      fail=1; reason="fail-closed $p"; break
    fi
    if code_path "$lp"; then
      kind=code
    elif skip_path "$lp"; then
      kind=skip
    else
      fail=1; reason="unclassified $p"; break
    fi
    printf '%s\t%s\t%s\n' "$status" "$kind" "$p" >> "$records"
    file_rows="${file_rows}${status}"$'\t'"${p}"$'\n'
  done < "$raw"
  if [ "$fail" = 0 ] && ! git -C "$w" diff --numstat -z "$base".."$head" > "$nums" 2>/dev/null; then
    fail=1; reason="range-unreadable"
  fi
  if [ "$fail" = 0 ]; then
    local numnorm="$work/numnorm"
    : > "$numnorm"
    while IFS= read -r -d '' line; do
      [ -n "$line" ] || continue
      case "$line" in
        *$'\t'*$'\t'*) ;;
        *) fail=1; reason="unparseable range"; break;;
      esac
      a=${line%%$'\t'*}; line=${line#*$'\t'}; d=${line%%$'\t'*}; p=${line#*$'\t'}
      if [ -z "$p" ]; then
        if ! IFS= read -r -d '' _ || ! IFS= read -r -d '' newp; then
          fail=1; reason="unparseable range"; break
        fi
        p=$newp
      fi
      case "$p" in
        *$'\t'*|*$'\n'*) fail=1; reason="unparseable range"; break;;
      esac
      printf '%s\t%s\t%s\n' "$a" "$d" "$p" >> "$numnorm"
    done < "$nums"
  fi
  if [ "$fail" = 0 ]; then
    while IFS=$'\t' read -r status kind p; do
      [ -n "$p" ] || continue
      if [ "$kind" = code ]; then
        lookup=$(awk -F '\t' -v p="$p" '$3 == p { print $1 "\t" $2; exit }' "$numnorm" 2>/dev/null) || lookup=""
        if [ -z "$lookup" ]; then fail=1; reason="unparseable $p"; break; fi
        a=${lookup%%$'\t'*}; d=${lookup#*$'\t'}
        if [ "$a" = "-" ] || [ "$d" = "-" ]; then fail=1; reason="binary $p"; break; fi
        case "$a:$d" in
          [0-9]*:[0-9]*) ;;
          *) fail=1; reason="unparseable $p"; break;;
        esac
        if ! [[ "$a" =~ ^[0-9]+$ ]] || ! [[ "$d" =~ ^[0-9]+$ ]]; then
          fail=1; reason="unparseable $p"; break
        fi
        total=$((total + a + d))
        code_paths="${code_paths}${p}"$'\n'
      fi
    done < "$records"
  fi
  rm -rf "$work"
  ANALYZE_LINES=$total
  ANALYZE_CODE_PATHS=$code_paths
  ANALYZE_FILE_ROWS=$file_rows
  ANALYZE_REASON=$reason
  ANALYZE_FAIL=$fail
  [ "$fail" = 0 ]
}

# range_shape W APPROVED HEAD: sets SHAPE to linear, base-merge, mixed, rewritten or unreadable and SHAPE_REASON.
range_shape() {
  local w=$1 approved=$2 head=$3 lines line nf p1 n=0 merges=0 nonmerges=0 lastp1=""
  SHAPE="unreadable"; SHAPE_REASON="range-unreadable"
  [ -n "$w" ] && [ -d "$w" ] || { SHAPE="unreadable"; SHAPE_REASON="no-worktree"; return 1; }
  if ! git -C "$w" cat-file -e "$approved^{commit}" 2>/dev/null || ! git -C "$w" cat-file -e "$head^{commit}" 2>/dev/null; then
    SHAPE="unreadable"; SHAPE_REASON="missing-object"; return 1
  fi
  if ! git -C "$w" merge-base --is-ancestor "$approved" "$head" >/dev/null 2>&1; then
    SHAPE="rewritten"; SHAPE_REASON="rewritten-history"; return 1
  fi
  if ! lines=$(git -C "$w" rev-list --first-parent --parents "$approved..$head" 2>/dev/null); then
    SHAPE="unreadable"; SHAPE_REASON="range-unreadable"; return 1
  fi
  if [ -z "$lines" ]; then
    SHAPE="linear"; SHAPE_REASON=""; return 0
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    nf=0
    for _ in $line; do nf=$((nf + 1)); done
    if [ "$nf" -lt 2 ]; then SHAPE="unreadable"; SHAPE_REASON="range-unreadable"; return 1; fi
    n=$((n + 1))
    # shellcheck disable=SC2086 # split the single rev-list line into commit and parents
    set -- $line
    p1=$2
    lastp1=$p1
    if [ "$nf" -ge 3 ]; then merges=$((merges + 1)); else nonmerges=$((nonmerges + 1)); fi
  done <<< "$lines"
  if [ "$n" -gt 0 ] && [ "$lastp1" != "$approved" ]; then
    SHAPE="mixed"; SHAPE_REASON="mixed-range"; return 1
  fi
  if [ "$merges" -eq 0 ]; then
    SHAPE="linear"; SHAPE_REASON=""; return 0
  fi
  if [ "$nonmerges" -gt 0 ]; then
    SHAPE="mixed"; SHAPE_REASON="mixed-range"; return 1
  fi
  if git_clean_base_merge_ok "$w" origin "$BASE_BRANCH" "$approved" "$head"; then
    SHAPE="base-merge"; SHAPE_REASON=""; return 0
  fi
  SHAPE="unreadable"; SHAPE_REASON="base-merge-unclean"; return 1
}

write_scope_fields() { # FILE HEAD MODE [BASE]
  local f=$1 head=$2 mode=$3 base=${4:-} tmp
  tmp="$f.tmp.$$"
  if [ "$mode" = short ]; then
    jq --arg h "$head" --arg b "$base" '.reviewMode="short" | .reviewScopeHead=$h | .reviewShortBase=$b' "$f" > "$tmp" && mv "$tmp" "$f"
  else
    jq --arg h "$head" '.reviewMode="full" | .reviewScopeHead=$h | del(.reviewShortBase)' "$f" > "$tmp" && mv "$tmp" "$f"
  fi
}

decide() {
  local k=$1 head=${3:-} f w pending_kind phead pfile st approved
  local rc max lines
  f="$(claim_dir "$k")/state.json"
  if [ ! -f "$f" ] || ! jq -e 'type=="object"' "$f" >/dev/null 2>&1; then
    printf 'full no-claim\n'; return 0
  fi
  w=$(worktree_of "$k")
  if [ -z "$head" ]; then
    if [ -n "$w" ]; then head=$(git -C "$w" rev-parse HEAD 2>/dev/null) || head=""; fi
  fi
  if [ -z "$head" ]; then
    printf 'full head-unreadable\n'; return 0
  fi
  case "$head" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) write_scope_fields "$f" "$head" full || true; printf 'full head-unreadable\n'; return 0;;
  esac
  # Settle a held verdict whose head moved or whose findings file cannot be read.
  pending_kind=$(jq -r 'if (has("shortReviewPending")|not) or .shortReviewPending == null then "none" elif (.shortReviewPending|type)=="object" then "object" else "bad" end' "$f" 2>/dev/null) || pending_kind=bad
  if [ "$pending_kind" = bad ]; then
    jq 'del(.shortReviewPending)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
    write_scope_fields "$f" "$head" full || true
    printf 'full pending-unreadable\n'; return 0
  fi
  if [ "$pending_kind" = object ]; then
    phead=$(jq -r 'if (.shortReviewPending.head|type)=="string" then .shortReviewPending.head else "" end' "$f" 2>/dev/null) || phead=""
    pfile=$(jq -r 'if (.shortReviewPending.findingsFile|type)=="string" then .shortReviewPending.findingsFile else "" end' "$f" 2>/dev/null) || pfile=""
    if [ "$phead" != "$head" ] || [ -z "$phead" ] || [ -z "$pfile" ] || [ ! -f "$pfile" ] || [ ! -r "$pfile" ]; then
      jq 'del(.shortReviewPending)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
      pending_kind=none
    fi
  fi
  if [ "$pending_kind" = object ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full companion\n'; return 0
  fi
  if [ "$(jq -r '.reviewNeedsFullHead // empty' "$f" 2>/dev/null)" = "$head" ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full needs-full\n'; return 0
  fi
  # Apply any journaled short review updates first; while any remain, stay full.
  if short_review_journal_pending; then
    "$SF/bin/review-trial.sh" drain "$k" >/dev/null 2>&1 || true
  fi
  if ! short_review_enabled; then
    write_scope_fields "$f" "$head" full || true
    printf 'full disabled\n'; return 0
  fi
  if ! short_review_lock; then
    write_scope_fields "$f" "$head" full || true
    printf 'full stopped\n'; return 0
  fi
  if ! st=$(short_review_state_read); then
    short_review_unlock
    write_scope_fields "$f" "$head" full || true
    printf 'full stopped\n'; return 0
  fi
  short_review_unlock
  if printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then
    write_scope_fields "$f" "$head" full || true
    printf 'full stopped\n'; return 0
  fi
  if printf '%s' "$st" | jq -e '((.pendingReports // []) | length) > 0' >/dev/null 2>&1; then
    write_scope_fields "$f" "$head" full || true
    printf 'full owner-report-pending\n'; return 0
  fi
  if short_review_journal_pending; then
    write_scope_fields "$f" "$head" full || true
    printf 'full journal-pending\n'; return 0
  fi
  if ! jq -e '.reviewRounds | type=="object" and (.rounds|type)=="array" and (.rounds|length)>0
      and (.rounds[-1].verdict == "APPROVED")
      and ((.rounds[-1].head|type)=="string")
      and (.rounds[-1].head|test("^[0-9a-f]{40}$"))
      and (.findings|type)=="array" and (.findings|all(.[]; type=="object"))' "$f" >/dev/null 2>&1; then
    write_scope_fields "$f" "$head" full || true
    printf 'full no-approved-base\n'; return 0
  fi
  if jq -e 'any(.reviewRounds.findings[]; .status == "open" and .blocking == true)' "$f" >/dev/null 2>&1; then
    write_scope_fields "$f" "$head" full || true
    printf 'full blocking-finding\n'; return 0
  fi
  approved=$(jq -r '.reviewRounds.rounds[-1].head' "$f")
  if [ "$approved" = "$head" ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full same-head\n'; return 0
  fi
  range_shape "$w" "$approved" "$head"; rc=$?
  if [ "$rc" != 0 ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full %s\n' "$SHAPE_REASON"; return 0
  fi
  if [ "$SHAPE" = base-merge ]; then
    : > "$TMP/$k-short-scope.tsv" || { write_scope_fields "$f" "$head" full || true; printf 'full range-unreadable\n'; return 0; }
    : > "$TMP/$k-short-scope.diff" || { write_scope_fields "$f" "$head" full || true; printf 'full range-unreadable\n'; return 0; }
    write_scope_fields "$f" "$head" short "$approved" || { printf 'full claim-write-failed\n'; return 0; }
    printf 'short %s\n' "$approved"; return 0
  fi
  analyze_range "$w" "$approved" "$head"
  if [ "$ANALYZE_FAIL" != 0 ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full %s\n' "$ANALYZE_REASON"; return 0
  fi
  max=$(short_review_max_lines)
  lines=$ANALYZE_LINES
  if [ "$lines" -ge "$max" ]; then
    write_scope_fields "$f" "$head" full || true
    printf 'full line-limit\n'; return 0
  fi
  if ! printf '%s' "$ANALYZE_FILE_ROWS" > "$TMP/$k-short-scope.tsv" \
    || ! git -C "$w" diff --stat "$approved".."$head" > "$TMP/$k-short-scope.diff" 2>/dev/null; then
    write_scope_fields "$f" "$head" full || true
    printf 'full range-unreadable\n'; return 0
  fi
  write_scope_fields "$f" "$head" short "$approved" || { printf 'full claim-write-failed\n'; return 0; }
  printf 'short %s\n' "$approved"
}

lines_cmd() {
  local k=$1 approved=$2 head=${3:-} f w rc
  f="$(claim_dir "$k")/state.json"
  w=$(worktree_of "$k")
  if [ -z "$head" ] && [ -n "$w" ]; then head=$(git -C "$w" rev-parse HEAD 2>/dev/null) || head=""; fi
  if [ -z "$w" ] || [ -z "$approved" ] || [ -z "$head" ]; then printf '0\n'; return 0; fi
  range_shape "$w" "$approved" "$head"; rc=$?
  if [ "$rc" = 0 ] && [ "$SHAPE" = base-merge ]; then printf '0\n'; return 0; fi
  analyze_range "$w" "$approved" "$head" || true
  case "$ANALYZE_LINES" in ''|*[!0-9]*) ANALYZE_LINES=0;; esac
  printf '%s\n' "$ANALYZE_LINES"
}

paths_cmd() {
  local k=$1 approved=$2 head=${3:-} w rc
  w=$(worktree_of "$k")
  if [ -z "$head" ] && [ -n "$w" ]; then head=$(git -C "$w" rev-parse HEAD 2>/dev/null) || head=""; fi
  if [ -z "$w" ] || [ -z "$approved" ] || [ -z "$head" ]; then return 0; fi
  range_shape "$w" "$approved" "$head"; rc=$?
  if [ "$rc" = 0 ] && [ "$SHAPE" = base-merge ]; then return 0; fi
  analyze_range "$w" "$approved" "$head" || true
  printf '%s' "$ANALYZE_CODE_PATHS"
}

CMD=${1:-}
case "$CMD" in
  decide) decide "${2:-}" "${3:-}" "${4:-}";;
  lines) lines_cmd "${2:-}" "${3:-}" "${4:-}";;
  paths) paths_cmd "${2:-}" "${3:-}" "${4:-}";;
  base-merge)
    bm_k=${2:-}; bm_base=${3:-}; bm_head=${4:-}
    bm_w=$(worktree_of "$bm_k")
    [ -n "$bm_head" ] || { bm_head=$(git -C "$bm_w" rev-parse HEAD 2>/dev/null) || bm_head=""; }
    range_shape "$bm_w" "$bm_base" "$bm_head" >/dev/null 2>&1 || true
    [ "$SHAPE" = base-merge ] || exit 1
    exit 0;;
  *) echo "usage: review-scope.sh decide|lines|paths|base-merge ..." >&2; exit 1;;
esac
