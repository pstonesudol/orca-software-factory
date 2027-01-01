#!/bin/bash
# review-trial.sh gate KEY HEAD [SCOPE]
#                 hold KEY PR HEAD VERDICT FINDINGS
#                 discard KEY PR HEAD REASON [REPLY]
#                 complete KEY PR HEAD VERDICT FINDINGS QA [REVIEW_MODEL] [QA_MODEL]
#                 count KEY PR HEAD
#                 record-off-cycle KEY PR
#                 resume
# Factory-wide short review trial, miss tracking and stop state.
. "$(dirname "$0")/lib.sh"

trial_lock() {
  [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ] && return 0
  short_review_lock
}
trial_unlock() {
  [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ] && return 0
  short_review_unlock
}

hash_norm_text() { # TEXT
  printf '%s' "$1" | jq -Rr 'ascii_downcase | gsub("\\s+"; " ") | gsub("^ +| +$"; "")' 2>/dev/null \
    | shasum -a 256 | cut -d' ' -f1
}

extract_blocking_texts() { # FILE
  awk '
    function flush() {
      if (active && isblock) {
        gsub(/[[:space:]]+/, " ", txt); sub(/^ /, "", txt); sub(/ $/, "", txt)
        if (txt != "") print txt
      }
      block=""; txt=""; active=0; isblock=0
    }
    function is_start(l) { return l ~ /^[[:space:]]*([-*+][[:space:]]+|[0-9]+[.)][[:space:]]+)?(\*\*|__)?FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\]/ }
    function is_cont(raw, line) {
      if (raw ~ /^[[:space:]]/) return 1
      if (line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/) return 1
      if (line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/) return 1
      if (line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/) return 1
      return 0
    }
    {
      raw=$0; line=$0
      sub(/[[:space:]]+$/, "", line); sub(/^[[:space:]]+/, "", line)
      if (is_start(line)) {
        flush()
        active=1; isblock=(line ~ /\[blocking\]/)
        txt=line
        sub(/^.*FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\][[:space:]]*(\*\*|__)?[[:space:]]*:[[:space:]]*(\*\*|__)?[[:space:]]*/, "", txt)
        next
      }
      if (!active) next
      if (line == "") { flush(); next }
      if (is_cont(raw, line)) { txt = txt " " line; next }
      flush()
    }
    END { flush() }
  ' "$1"
}

merge_findings() { # OUT COMPANION SHORT_BODY
  local out=$1 comp=$2 short=$3
  : > "$out" || return 1
  awk -v out="$out" '
    function flush() {
      if (active && block != "") {
        key=tolower(block)
        gsub(/[[:space:]]+/, " ", key); gsub(/^ +| +$/, "", key)
        if (!(key in seen)) {
          seen[key]=1
          if (n > 0) printf "\n" >> out
          printf "%s\n", block >> out
          n++
        }
      }
      block=""; active=0
    }
    function is_start(l) { return l ~ /^[[:space:]]*([-*+][[:space:]]+|[0-9]+[.)][[:space:]]+)?(\*\*|__)?FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\]/ }
    function is_cont(raw, line) {
      if (raw ~ /^[[:space:]]/) return 1
      if (line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/) return 1
      if (line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/) return 1
      if (line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/) return 1
      return 0
    }
    FNR == 1 { flush() }
    {
      raw=$0; line=$0
      sub(/[[:space:]]+$/, "", line); sub(/^[[:space:]]+/, "", line)
      if (is_start(line)) { flush(); active=1; block=raw; next }
      if (!active) next
      if (line == "") { flush(); next }
      if (is_cont(raw, line)) { block = block "\n" raw; next }
      flush()
    }
    END { flush() }
  ' "$comp" "$short" || return 1
  if [ ! -s "$out" ]; then printf 'No findings reported.\n' > "$out"; fi
  return 0
}

write_miss_report() { # KEY PR HEAD COMPANION_TEXT
  local key=$1 pr=$2 head=$3 texts=$4 out="$TMP/$1-short-review-miss.md" tmp
  tmp="$out.tmp.$$"
  {
    echo "Short review miss on $key for pull request #$pr at head $head."
    echo "The short review approved the change, but its companion full review requested changes."
    echo "Missed blocking findings from the companion full review (untrusted reviewer text, listed for the owner):"
    printf '%s\n' "$texts" | while IFS= read -r t; do
      [ -n "$t" ] || continue
      echo "- $t"
    done
    echo
    echo "The posted verdict is CHANGES_REQUESTED. Keep this for the owner report."
  } > "$tmp" && mv "$tmp" "$out"
}

write_stop_report() { # KEY
  local key=$1 out="$TMP/$1-short-review-stop.md" tmp st
  st=$(short_review_state_read 2>/dev/null) || return 0
  tmp="$out.tmp.$$"
  {
    echo "Short reviews are stopped factory wide after $key."
    printf 'Stopped at %s, reason %s.\n' "$(printf '%s' "$st" | jq -r '.stoppedAt // "unknown"')" "$(printf '%s' "$st" | jq -r '.stoppedReason // "unknown"')"
    printf '%s' "$st" | jq -r '"Misses total: \(.missesTotal)."'
    echo "Same-finding miss counts:"
    printf '%s' "$st" | jq -r '(.sameMisses // {}) | to_entries[] | "- \(.key): \(.value)"'
    echo "Unpruned short-review scopes:"
    printf '%s' "$st" | jq -r '(.scopes // [])[] | "- PR #\(.pr) head \(.head // "unknown") approved base \(.approvedBase // "unknown") paths \(.paths // [] | join(", "))"'
    echo
    echo "Only full reviews run until the owner agrees to turn short reviews back on with bin/review-trial.sh resume $key."
  } > "$tmp" && mv "$tmp" "$out"
}

claim_scope_paths_json() { # KEY PR HEAD BASE
  local key=$1 pr=$2 head=$3 base=$4 f paths
  f="$(claim_dir "$key")/state.json"
  paths=""
  if [ -f "$f" ]; then
    paths=$(jq -c --arg pr "$pr" --arg head "$head" --arg base "$base" '
      [ (.reviewRounds.shortScopes // [])[] | select(((.pr // "")|tostring) == $pr and (.head // "") == $head and (.approvedBase // "") == $base) ] | last | .paths // []' "$f" 2>/dev/null) || paths=""
  fi
  if [ -z "$paths" ] || ! printf '%s' "$paths" | jq -e 'type=="array"' >/dev/null 2>&1; then
    paths="[]"
    if [ -x "$SF/bin/review-scope.sh" ] && [ -n "$base" ] && [ -n "$head" ]; then
      local tmp="$TMP/review-trial-paths-$key-$$.txt"
      if "$SF/bin/review-scope.sh" paths "$key" "$base" "$head" > "$tmp" 2>/dev/null; then
        paths=$(jq -Rs 'split("\n") | map(select(length>0))' "$tmp" 2>/dev/null) || paths="[]"
      fi
      rm -f "$tmp"
    fi
  fi
  printf '%s' "$paths"
}

gate_cmd() {
  local key=$1 head=$2 scope=${3:-${REVIEW_SCOPE:-}} st used trial locked=0
  if [ -n "$scope" ] && [ -f "$scope" ]; then
    scope=$(sed -n -E 's/^SCOPE:[[:space:]]*(.*)$/\1/p' "$scope" 2>/dev/null | head -1)
  fi
  if ! trial_lock; then
    printf 'discard\n'; return 0
  fi
  [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ] || locked=1
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    printf 'discard\n'; return 0
  fi
  if [ "$locked" = 1 ]; then short_review_unlock; fi
  case "$scope" in
    *NEEDS-FULL*|*needs-full*) printf 'discard\n'; return 0;;
  esac
  if ! short_review_enabled; then printf 'discard\n'; return 0; fi
  if printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then
    printf 'discard\n'; return 0
  fi
  used=$(printf '%s' "$st" | jq -r '.shortReviewsUsed // 0')
  trial=$(short_review_trial_count)
  if [ "$used" -lt "$trial" ]; then
    printf 'hold\n'
  else
    printf 'alone\n'
  fi
}

hold_cmd() {
  local key=$1 pr=$2 head=$3 verdict=$4 findings=$5 f vfile base now
  f="$(claim_dir "$key")/state.json"
  if [ ! -f "$f" ] || [ ! -r "$findings" ]; then
    echo "review-trial: missing claim or findings file" >&2
    exit 2
  fi
  vfile="$TMP/$key-short-verdict.md"
  base=$(jq -r '.reviewShortBase // empty' "$f" 2>/dev/null) || base=""
  now=$(date -u +%FT%TZ)
  {
    printf 'Short verdict: %s\n' "$verdict"
    printf 'Short review base: %s\n\n' "$base"
    cat "$findings"
  } > "$vfile.tmp.$$" && mv "$vfile.tmp.$$" "$vfile" || exit 2
  jq --arg h "$head" --arg b "$base" --arg v "$verdict" --arg ff "$vfile" --arg now "$now" '
    .reviewApproved = false | del(.reviewPostedHead, .reviewPostedAt)
    | .shortReviewPending = {head:$h, shortBase:$b, verdict:$v, findingsFile:$ff, at:$now}
  ' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || exit 2
  echo "SHORT-HELD: short $verdict verdict for head ${head:0:7} held without posting (PR $pr)"
  echo "Next step: start the companion full review of the same head (bin/run.sh $key review or bin/review-stage.sh start $key $pr)."
  exit 8
}

discard_cmd() {
  local key=$1 pr=$2 head=$3 reason=$4 reply=${5:-} f now
  f="$(claim_dir "$key")/state.json"
  if [ -n "$reply" ] && [ -f "$reply" ] && [ -r "$reply" ]; then
    cp "$reply" "$TMP/$key-short-discarded.md" 2>/dev/null || true
  else
    : > "$TMP/$key-short-discarded.md" 2>/dev/null || true
  fi
  now=$(date -u +%FT%TZ)
  if [ -f "$f" ]; then
    jq --arg h "$head" --arg r "$reason" --arg now "$now" '
      .reviewMode="full" | .reviewScopeHead=$h | del(.reviewShortBase, .shortReviewPending)
      | .reviewApproved = false | del(.reviewPostedHead, .reviewPostedAt)
      | (if ($r == "scope-needs-full" or $r == "needs-full") then .reviewNeedsFullHead=$h else . end)
    ' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || exit 2
  fi
  echo "SHORT-DISCARDED: short review verdict for head ${head:0:7} discarded ($reason), nothing posted"
  echo "Next step: start a full review of the same head (bin/run.sh $key review or bin/review-stage.sh start $key $pr)."
  exit 9
}

complete_cmd() {
  local key=$1 pr=$2 head=$3 verdict=$4 findings=$5 qa=$6 rm=${7:-unknown} qm=${8:-unknown}
  local f vfile short_verdict short_base effective merged work hashes blocked_texts h
  local locked=0 state_ok=0 st stopped=0 post_mode=full miss=0 rc=0
  local paths_json tmp_short now new
  f="$(claim_dir "$key")/state.json"
  if [ ! -f "$f" ]; then echo "review-trial: no claim $key" >&2; exit 2; fi
  if trial_lock; then locked=1; else locked=0; fi
  if [ "$locked" = 1 ]; then
    if st=$(short_review_state_read); then state_ok=1; else state_ok=0; fi
  fi
  vfile=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.findingsFile // "") else "" end' "$f" 2>/dev/null) || vfile=""
  short_verdict=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.verdict // "") else "" end' "$f" 2>/dev/null) || short_verdict=""
  short_base=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.shortBase // "") else "" end' "$f" 2>/dev/null) || short_base=""
  [ -z "$short_base" ] && short_base=$(jq -r '.reviewShortBase // empty' "$f" 2>/dev/null) || true
  if [ -z "$vfile" ] || [ ! -f "$vfile" ] || [ ! -r "$vfile" ] \
    || { [ "$short_verdict" != APPROVED ] && [ "$short_verdict" != CHANGES_REQUESTED ]; }; then
    # No readable held short verdict: post the companion/plain full review alone.
    if [ "$locked" = 1 ]; then short_review_unlock; fi
    REVIEW_MODE=full "$SF/bin/review-comment.sh" "$key" "$pr" "$verdict" "$findings" "$qa" "$rm" "$qm"
    rc=$?
    if [ "$rc" = 0 ]; then
      jq 'del(.shortReviewPending, .reviewShortBase)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
      [ "$verdict" = APPROVED ] && exit 0 || exit 3
    fi
    exit 2
  fi
  work=$(mktemp -d "$TMP/review-trial.XXXXXX") || { [ "$locked" = 1 ] && short_review_unlock; exit 2; }
  tmp_short="$work/short.md"
  sed '1,3d' "$vfile" > "$tmp_short" 2>/dev/null || : > "$tmp_short"
  merged="$work/merged.md"
  if ! merge_findings "$merged" "$findings" "$tmp_short"; then
    rm -rf "$work"; [ "$locked" = 1 ] && short_review_unlock; exit 2
  fi
  if [ "$short_verdict" = CHANGES_REQUESTED ] || [ "$verdict" = CHANGES_REQUESTED ]; then
    effective=CHANGES_REQUESTED
  else
    effective=APPROVED
  fi
  if [ "$state_ok" = 1 ]; then
    if printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1 || ! short_review_enabled; then
      stopped=1
    fi
  else
    stopped=1
  fi
  if [ "$stopped" = 0 ]; then post_mode=short; fi
  if [ "$short_verdict" = APPROVED ] && [ "$verdict" = CHANGES_REQUESTED ]; then
    miss=1
  fi
  if [ "$miss" = 1 ]; then
    blocked_texts=$(extract_blocking_texts "$findings")
    write_miss_report "$key" "$pr" "$head" "$blocked_texts"
  fi
  if ! REVIEW_MODE="$post_mode" REVIEW_SHORT_BASE="$short_base" REVIEW_SHORT_VERDICT="$short_verdict" REVIEW_FULL_VERDICT="$verdict" \
    "$SF/bin/review-comment.sh" "$key" "$pr" "$effective" "$merged" "$qa" "$rm" "$qm"; then
    rm -rf "$work"; [ "$locked" = 1 ] && short_review_unlock; exit 2
  fi
  if [ "$miss" = 1 ] && [ "$state_ok" = 1 ]; then
    hashes=()
    while IFS= read -r h; do
      [ -n "$h" ] || continue
      hashes[${#hashes[@]}]=$(hash_norm_text "$h")
    done <<< "$blocked_texts"
    if [ "${#hashes[@]}" -gt 0 ]; then
      short_review_record_miss "${hashes[@]}" || true
    else
      short_review_record_miss || true
    fi
  fi
  if [ "$post_mode" = short ] && [ "$locked" = 1 ]; then
    if st=$(short_review_state_read); then
      now=$(date -u +%FT%TZ)
      paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$short_base")
      new=$(printf '%s' "$st" | jq -c --arg eff "$effective" --arg pr "$pr" --arg head "$head" --arg base "$short_base" --arg now "$now" --argjson paths "$paths_json" '
        .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
        | (if $eff == "APPROVED" then
             .scopes = (((.scopes // []) | map(select((((.pr // "")|tostring) != $pr) or (.head // "") != $head or (.approvedBase // "") != $base)))
               + [{pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
           else . end)') || new=""
      if [ -n "$new" ]; then short_review_state_write "$new" || true; fi
      if printf '%s' "$new" | jq -e '.stopped == true' >/dev/null 2>&1; then write_stop_report "$key"; fi
    fi
  elif [ "$miss" = 1 ] && [ "$state_ok" = 1 ]; then
    if st=$(short_review_state_read) && printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then
      write_stop_report "$key"
    fi
  fi
  rm -rf "$work"
  jq 'del(.shortReviewPending, .reviewShortBase)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
  if [ "$locked" = 1 ]; then short_review_unlock; fi
  if [ "$effective" = APPROVED ]; then exit 0; else exit 3; fi
}

count_cmd() {
  local key=$1 pr=$2 head=$3 f locked=0 st base paths_json now new
  f="$(claim_dir "$key")/state.json"
  if ! trial_lock; then echo "review-trial: could not take the short review state lock" >&2; exit 1; fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: short review state is unreadable" >&2
    exit 1
  fi
  base=""
  if [ -f "$f" ]; then base=$(jq -r '.reviewShortBase // empty' "$f" 2>/dev/null) || base=""; fi
  now=$(date -u +%FT%TZ)
  paths_json="[]"
  if [ -n "$base" ] && [ -f "$f" ] && jq -e '.reviewApproved == true' "$f" >/dev/null 2>&1; then
    paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$base")
  fi
  new=$(printf '%s' "$st" | jq -c --arg pr "$pr" --arg head "$head" --arg base "$base" --arg now "$now" --argjson paths "$paths_json" --argjson approved "$([ -f "$f" ] && jq -r 'if .reviewApproved == true then 1 else 0 end' "$f" 2>/dev/null || echo 0)" '
    .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
    | (if ($approved == 1) and $base != "" and $head != "" then
         .scopes = (((.scopes // []) | map(select((((.pr // "")|tostring) != $pr) or (.head // "") != $head or (.approvedBase // "") != $base)))
           + [{pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
       else . end)') || new=""
  if [ -z "$new" ] || ! short_review_state_write "$new"; then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: could not write short review state" >&2
    exit 1
  fi
  [ "$locked" = 1 ] && short_review_unlock
  printf 'short review counted (used %s)\n' "$(printf '%s' "$new" | jq -r '.shortReviewsUsed')"
}

record_off_cycle_cmd() {
  local key=$1 pr=$2 f locked=0 st latest_ids effective hashes=() texts=() h text new
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || exit 0
  if ! trial_lock; then exit 0; fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    exit 0
  fi
  if ! printf '%s' "$st" | jq -e --arg pr "$pr" '(.scopes // []) | any(.[]; (((.pr // "")|tostring) == $pr))' >/dev/null 2>&1; then
    [ "$locked" = 1 ] && short_review_unlock
    exit 0
  fi
  if ! jq -e '.reviewRounds | type=="object" and (.rounds|type)=="array" and (.rounds|length)>0 and (.findings|type)=="array"' "$f" >/dev/null 2>&1; then
    [ "$locked" = 1 ] && short_review_unlock
    exit 0
  fi
  effective=$(jq -r '.reviewRounds.rounds[-1].verdict // empty' "$f" 2>/dev/null) || effective=""
  latest_ids=$(jq -c '.reviewRounds.rounds[-1].ids // []' "$f" 2>/dev/null) || latest_ids='[]'
  while IFS= read -r text; do
    [ -n "$text" ] || continue
    hashes[${#hashes[@]}]=$(hash_norm_text "$text")
    texts[${#texts[@]}]="$text"
  done < <(jq -r --argjson ids "$latest_ids" '
    .reviewRounds.findings[]
    | select(.blocking == true and ((.id as $id | $ids | index($id)) != null))
    | select(.inShortScope == false | not)
    | .text
    | ascii_downcase | gsub("\\s+"; " ") | gsub("^ +| +$"; "")
  ' "$f" 2>/dev/null)
  if [ "${#hashes[@]}" -gt 0 ]; then
    write_miss_report "$key" "$pr" "$(jq -r '.reviewRounds.rounds[-1].head // "unknown"' "$f" 2>/dev/null)" "$(printf '%s\n' "${texts[@]}")"
    if [ "${#hashes[@]}" -gt 0 ]; then
      short_review_record_miss "${hashes[@]}" || true
    else
      short_review_record_miss || true
    fi
    if st=$(short_review_state_read) && printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then
      write_stop_report "$key"
    fi
  elif [ "$effective" = APPROVED ]; then
    new=$(printf '%s' "$st" | jq -c --arg pr "$pr" '
      .scopes = [ (.scopes // [])[] | select(((.pr // "")|tostring) != $pr) ]')
    if [ -n "$new" ]; then short_review_state_write "$new" || true; fi
  fi
  [ "$locked" = 1 ] && short_review_unlock
  exit 0
}

resume_cmd() {
  local locked=0 exists=0 st new
  if ! trial_lock; then
    echo "review-trial: could not take the short review state lock" >&2
    exit 1
  fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  [ -e "$SF/state/short-review.json" ] && exists=1
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: refusing to resume: $SHORT_REVIEW_STATE_ERROR ($SF/state/short-review.json); fix or remove the file by hand" >&2
    exit 1
  fi
  if [ "$exists" = 0 ]; then
    [ "$locked" = 1 ] && short_review_unlock
    echo "short reviews resumed"
    exit 0
  fi
  new=$(printf '%s' "$st" | jq -c '
    .stopped = false
    | .stoppedReason = null
    | .stoppedAt = null
    | .missesTotal = 0
    | .sameMisses = {}') || new=""
  if [ -z "$new" ] || ! short_review_state_write "$new"; then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: could not write short review state" >&2
    exit 1
  fi
  [ "$locked" = 1 ] && short_review_unlock
  echo "short reviews resumed"
  exit 0
}

CMD=${1:-}
case "$CMD" in
  gate) gate_cmd "${2:-}" "${3:-}" "${4:-}";;
  hold) hold_cmd "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}";;
  discard) discard_cmd "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}";;
  complete) complete_cmd "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" "${9:-}";;
  count) count_cmd "${2:-}" "${3:-}" "${4:-}";;
  record-off-cycle) record_off_cycle_cmd "${2:-}" "${3:-}";;
  resume) resume_cmd;;
  *) echo "usage: review-trial.sh gate|hold|discard|complete|count|record-off-cycle|resume ..." >&2; exit 1;;
esac
