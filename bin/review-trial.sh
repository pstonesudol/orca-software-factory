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
        txt = tolower(txt)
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
    function is_meta(line) {
      return line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/ || line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/ || line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/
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
      if (is_cont(raw, line)) { if (!is_meta(line)) txt = txt " " line; next }
      flush()
    }
    END { flush() }
  ' "$1"
}

# companion_has_only_minor_findings FILE: returns 0 (no miss) only when the companion findings file
# has at least one finding parsed with the same shape as extract_blocking_texts, every parsed
# finding is [non-blocking], and no line containing FINDING fails to parse. Any blocking, missing
# or malformed finding returns 1 and counts as a miss (fail closed).
companion_has_only_minor_findings() { # FILE
  local file=$1
  [ -f "$file" ] && [ -r "$file" ] || return 1
  awk '
    function is_start(l) { return l ~ /^[[:space:]]*([-*+][[:space:]]+|[0-9]+[.)][[:space:]]+)?(\*\*|__)?FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\]/ }
    {
      raw = $0; line = $0
      sub(/[[:space:]]+$/, "", line); sub(/^[[:space:]]+/, "", line)
      if (is_start(line)) {
        parsed++
        if (line ~ /\[blocking\]/) blocking = 1
        next
      }
      if (index(line, "FINDING") > 0) malformed = 1
    }
    END {
      if (parsed > 0 && !blocking && !malformed) exit 0
      exit 1
    }
  ' "$file"
}

merge_findings() { # OUT COMPANION SHORT_BODY
  local out=$1 comp=$2 short=$3
  : > "$out" || return 1
  awk -v ofile="$out" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function norm_key(s) {
      s = tolower(s)
      gsub(/[[:space:]]+/, " ", s)
      sub(/^ /, "", s); sub(/ $/, "", s)
      return s
    }
    function is_start(l) { return l ~ /^[[:space:]]*([-*+][[:space:]]+|[0-9]+[.)][[:space:]]+)?(\*\*|__)?FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\]/ }
    function is_cont(raw, line) {
      if (raw ~ /^[[:space:]]/) return 1
      if (line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/) return 1
      if (line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/) return 1
      if (line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/) return 1
      return 0
    }
    function is_meta(line) {
      return line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/ || line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/ || line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/
    }
    function first_text(l) {
      sub(/^.*FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\][[:space:]]*(\*\*|__)?[[:space:]]*:[[:space:]]*(\*\*|__)?[[:space:]]*/, "", l)
      return l
    }
    function add_out(l) {
      oc++; oline[oc] = l
      last_blank = (l ~ /^[[:space:]]*$/)
    }
    function add_block_line(id, raw) {
      bl[id, ++bn[id]] = raw
      blseen[id SUBSEP norm_key(raw)] = 1
    }
    function new_block(raw, line) {
      bid++
      active = 1; active_id = bid; blen_cur = 0
      isblock = (line ~ /\[blocking\]/)
      txt = first_text(line)
      add_block_line(bid, raw)
      add_out("@@BLOCK:" bid "@@")
      any_real = 1
      started = 1
    }
    function merge_into(ex, from) {
      if (isblock_cur && !blblocking[ex]) {
        bl[ex, 1] = bl[from, 1]
        blblocking[ex] = 1
      }
      for (k = 2; k <= bn[from]; k++) {
        l = bl[from, k]
        ek = ex SUBSEP norm_key(l)
        if (!(ek in blseen)) {
          bl[ex, ++bn[ex]] = l
          blseen[ek] = 1
        }
      }
    }
    function close_block() {
      if (!active) return
      key = norm_key(txt)
      if (key == "") key = norm_key(bl[active_id, 1])
      if (key in seen_block) {
        ex = seen_block[key]
        blhidden[active_id] = 1
        isblock_cur = isblock
        merge_into(ex, active_id)
      } else {
        seen_block[key] = active_id
        blblocking[active_id] = isblock
      }
      active = 0
      blen_cur = 0
      txt = ""
    }
    function is_placeholder(l) {
      return l == "No findings reported." || l == "No findings reported" || l == ""
    }
    {
      src = (FILENAME == ARGV[1] ? "comp" : "short")
      raw = $0
      line = raw
      sub(/[[:space:]]+$/, "", line); sub(/^[[:space:]]+/, "", line)
      if (src == "short" && !short_seen) {
        short_seen = 1
        if (started && !last_blank) add_out("")
      }
      if (is_start(line)) {
        close_block()
        new_block(raw, line)
        next
      }
      if (active) {
        if (line == "") {
          close_block()
        } else if (is_cont(raw, line)) {
          add_block_line(active_id, raw)
          if (!is_meta(line)) txt = txt " " line
          next
        } else {
          close_block()
        }
      }
      if (line ~ /^Files:/) {
        if (src == "comp" || !comp_files) {
          if (src == "comp") comp_files = 1
          add_out(raw); started = 1; any_real = 1
        }
        next
      }
      if (is_placeholder(line)) {
        if (line == "" && started) add_out(raw)
        next
      }
      add_out(raw)
      started = 1
      any_real = 1
    }
    END {
      close_block()
      if (!any_real) {
        if (started && !last_blank) add_out("")
        add_out("No findings reported.")
      }
      for (i = 1; i <= oc; i++) {
        if (oline[i] ~ /^@@BLOCK:[0-9]+@@$/) {
          id = oline[i]; sub(/^@@BLOCK:/, "", id); sub(/@@$/, "", id)
          if (blhidden[id]) continue
          for (k = 1; k <= bn[id]; k++) print bl[id, k] >> ofile
        } else {
          print oline[i] >> ofile
        }
      }
    }
  ' "$comp" "$short" || return 1
  return 0
}

# write_miss_report KEY PR HEAD TEXTS: write one owner report per miss event. The file name carries
# the head and a digest of the findings so a second miss on the same ticket never overwrites a
# report that is still queued for delivery. Sets MISS_REPORT_FILE to the written path.
MISS_REPORT_FILE=""
write_miss_report() { # KEY PR HEAD TEXTS
  local key=$1 pr=$2 head=$3 texts=$4 tag digest out tmp
  tag=$(printf '%s' "$head" | tr -cd 'A-Za-z0-9' | cut -c1-12)
  [ -n "$tag" ] || tag=unknown
  digest=$(printf '%s\n' "$texts" | LC_ALL=C sort -u | shasum -a 256 | cut -c1-12)
  out="$TMP/$key-short-review-miss-$tag-$digest.md"
  tmp="$out.tmp.$$"
  {
    echo "Short review miss on $key for pull request #$pr at head $head."
    echo "A short review approved this change, but a full review requested changes over blocking findings the short review missed."
    echo "Missed blocking findings from the full review (untrusted reviewer text, listed for the owner):"
    printf '%s\n' "$texts" | while IFS= read -r t; do
      [ -n "$t" ] || continue
      echo "- $t"
    done
    echo
    echo "The posted verdict is CHANGES_REQUESTED. Short reviews continue until two misses total or the same finding missed twice."
    echo "Authored by AI"
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$out" || { rm -f "$tmp"; return 1; }
  MISS_REPORT_FILE=$out
}

write_stop_report_json() { # KEY STATE_JSON
  local key=$1 st=$2 out="$TMP/$1-short-review-stop.md" tmp
  [ -n "$st" ] || return 1
  tmp="$out.tmp.$$"
  {
    echo "Short reviews are stopped factory wide after $key."
    printf 'Stopped at %s, reason %s.\n' "$(printf '%s' "$st" | jq -r '.stoppedAt // "unknown"')" "$(printf '%s' "$st" | jq -r '.stoppedReason // "unknown"')"
    printf '%s' "$st" | jq -r '"Misses total: \(.missesTotal)."'
    echo "Same-finding miss counts:"
    printf '%s' "$st" | jq -r '(.sameMisses // {}) | to_entries[] | "- \(.key): \(.value)"'
    echo "Unpruned short-review scopes:"
    printf '%s' "$st" | jq -r '(.scopes // [])[] | "- \(.repo // "unknown repo") PR #\(.pr) head \(.head // "unknown") approved base \(.approvedBase // "unknown") paths \(.paths // [] | join(", "))"'
    echo
    echo "Only full reviews run until the owner agrees to turn short reviews back on with bin/review-trial.sh resume $key."
    echo "Authored by AI"
  } > "$tmp" && mv "$tmp" "$out"
}
write_stop_report() { # KEY
  local key=$1 st
  st=$(short_review_state_read 2>/dev/null) || return 0
  write_stop_report_json "$key" "$st"
}

# queue_pending_report KEY KIND FILE PR HEAD: remember an owner report that could not be delivered so
# the next review-trial call retries it and short reviews stay full until it reaches the owner.
queue_pending_report() {
  local key=$1 kind=$2 file=$3 pr=$4 head=$5 st new now locked=0
  if [ -z "$SHORT_REVIEW_LOCK_OWNER" ]; then short_review_lock || return 1; locked=1; fi
  if ! st=$(short_review_state_read); then [ "$locked" = 1 ] && short_review_unlock; return 1; fi
  now=$(date -u +%FT%TZ)
  new=$(printf '%s' "$st" | jq -c --arg k "$key" --arg kind "$kind" --arg file "$file" --arg pr "$pr" --arg head "$head" --arg at "$now" '
    .pendingReports = (((.pendingReports // []) | map(select(.key != $k or .kind != $kind or .file != $file)))
      + [{key:$k,kind:$kind,file:$file,pr:$pr,head:$head,at:$at}])') || new=""
  if [ -z "$new" ] || ! short_review_state_write "$new"; then
    [ "$locked" = 1 ] && short_review_unlock
    return 1
  fi
  [ "$locked" = 1 ] && short_review_unlock
  return 0
}

# remove_pending_report KEY KIND FILE: drop a queued owner report that was delivered.
remove_pending_report() {
  local key=$1 kind=$2 file=$3 st new locked=0
  if [ -z "$SHORT_REVIEW_LOCK_OWNER" ]; then short_review_lock || return 1; locked=1; fi
  if ! st=$(short_review_state_read); then [ "$locked" = 1 ] && short_review_unlock; return 1; fi
  if ! printf '%s' "$st" | jq -e '((.pendingReports // []) | length) > 0' >/dev/null 2>&1; then
    [ "$locked" = 1 ] && short_review_unlock
    return 0
  fi
  new=$(printf '%s' "$st" | jq -c --arg k "$key" --arg kind "$kind" --arg file "$file" '
    .pendingReports = [ (.pendingReports // [])[] | select(.key != $k or .kind != $kind or .file != $file) ]
    | if (.pendingReports|length) == 0 then del(.pendingReports) else . end') || new=""
  if [ -z "$new" ] || ! short_review_state_write "$new"; then
    [ "$locked" = 1 ] && short_review_unlock
    return 1
  fi
  [ "$locked" = 1 ] && short_review_unlock
  return 0
}

# deliver_owner_report KEY KIND FILE PR HEAD [QUEUED]: post one owner report on the Linear ticket as a comment.
# A failed delivery is queued in the short review state so it is retried and short reviews stay full.
# When QUEUED=1 the entry was already queued under the state lock and is dropped only after a successful delivery.
deliver_owner_report() {
  local key=$1 kind=$2 file=$3 pr=$4 head=$5 queued=${6:-0}
  [ -s "$file" ] || return 1
  if retry orca linear comment add "$key" --body-file "$file" >/dev/null 2>&1; then
    remove_pending_report "$key" "$kind" "$file" >/dev/null 2>&1 || true
    return 0
  fi
  [ "$queued" = 1 ] || queue_pending_report "$key" "$kind" "$file" "$pr" "$head" >/dev/null 2>&1 || true
  return 1
}

# retry_pending_reports: try delivering every queued owner report. Network delivery runs outside
# the state lock; the state lock is taken briefly to read the queue and to drop delivered entries.
# When a caller already holds the state lock (SHORT_REVIEW_LOCK_HELD=1 from review-stage, or the
# lock owner in this shell), it updates the state in place under that held lock. Returns 0 when
# nothing is left pending, 1 when a report is still undelivered or the state cannot be updated.
retry_pending_reports() {
  local st pending remaining key kind file pr head rc=0 new delivered
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ] || [ -n "$SHORT_REVIEW_LOCK_OWNER" ]; then
    st=$(short_review_state_read) || return 1
    pending=$(printf '%s' "$st" | jq -c 'if (.pendingReports|type)=="array" then .pendingReports else [] end' 2>/dev/null) || return 1
    [ "$pending" != "[]" ] || return 0
    remaining=$pending
    while IFS=$'\t' read -r key kind file pr head; do
      [ -n "$key" ] || continue
      if [ -n "$file" ] && [ -s "$file" ] && retry orca linear comment add "$key" --body-file "$file" >/dev/null 2>&1; then
        remaining=$(printf '%s' "$remaining" | jq -c --arg k "$key" --arg kind "$kind" --arg file "$file" --arg pr "$pr" --arg head "$head" '
          map(select(.key != $k or .kind != $kind or .file != $file or ((.pr // "")|tostring) != $pr or (.head // "") != $head))') || { rc=1; break; }
      else
        rc=1
      fi
    done < <(printf '%s' "$pending" | jq -r '.[] | [(.key // ""),(.kind // ""),(.file // ""),((.pr // "")|tostring),(.head // "")] | @tsv')
    if [ "$remaining" != "$pending" ]; then
      new=$(printf '%s' "$st" | jq -c --argjson p "$remaining" 'if ($p|length)==0 then del(.pendingReports) else .pendingReports=$p end') || return 1
      short_review_state_write "$new" || return 1
    fi
    [ "$rc" = 0 ] && [ "$(printf '%s' "$remaining" | jq 'length')" = 0 ]
    return $?
  fi
  short_review_lock || return 1
  if ! st=$(short_review_state_read); then short_review_unlock; return 1; fi
  pending=$(printf '%s' "$st" | jq -c 'if (.pendingReports|type)=="array" then .pendingReports else [] end' 2>/dev/null) || { short_review_unlock; return 1; }
  short_review_unlock
  [ "$pending" != "[]" ] || return 0
  remaining=$pending
  while IFS=$'\t' read -r key kind file pr head; do
    [ -n "$key" ] || continue
    if [ -n "$file" ] && [ -s "$file" ] && retry orca linear comment add "$key" --body-file "$file" >/dev/null 2>&1; then
      remaining=$(printf '%s' "$remaining" | jq -c --arg k "$key" --arg kind "$kind" --arg file "$file" --arg pr "$pr" --arg head "$head" '
        map(select(.key != $k or .kind != $kind or .file != $file or ((.pr // "")|tostring) != $pr or (.head // "") != $head))') || { rc=1; break; }
    else
      rc=1
    fi
  done < <(printf '%s' "$pending" | jq -r '.[] | [(.key // ""),(.kind // ""),(.file // ""),((.pr // "")|tostring),(.head // "")] | @tsv')
  if [ "$remaining" != "$pending" ]; then
    delivered=$(jq -nc --argjson p "$pending" --argjson r "$remaining" '$p - $r' 2>/dev/null) || delivered='[]'
    if short_review_lock; then
      if st=$(short_review_state_read); then
        new=$(printf '%s' "$st" | jq -c --argjson d "$delivered" '
          .pendingReports = [ (.pendingReports // [])[] as $e
            | select(($d | map(select(.key == $e.key and .kind == $e.kind and .file == $e.file and ((.pr // "")|tostring) == (($e.pr // "")|tostring) and (.head // "") == ($e.head // ""))) | length) == 0)
            | $e ]
          | if (.pendingReports|length) == 0 then del(.pendingReports) else . end') || new=""
        if [ -z "$new" ] || ! short_review_state_write "$new"; then rc=1; fi
      else
        rc=1
      fi
      short_review_unlock
    else
      rc=1
    fi
  fi
  [ "$rc" = 0 ] && [ "$(printf '%s' "$remaining" | jq 'length')" = 0 ]
}
# notify_stop_report KEY PR HEAD: write the stop question, deliver it to the owner, and print the STOP line.
notify_stop_report() {
  local key=$1 pr=$2 head=${3:-} queued=${4:-0} file="$TMP/$1-short-review-stop.md" st reason rel
  write_stop_report "$key"
  st=$(short_review_state_read 2>/dev/null) || st=""
  reason=$(printf '%s' "$st" | jq -r '.stoppedReason // "unknown"' 2>/dev/null) || reason="unknown"
  if deliver_owner_report "$key" stop "$file" "$pr" "$head" "$queued"; then rel=delivered; else rel=pending; fi
  printf 'STOP: short reviews stopped factory wide (%s); owner question %s (%s)\n' "$reason" "$rel" "$file"
  log "$key" review "short reviews stopped factory wide: $reason; owner question $rel" "$(jq -nc --arg r "$reason" --arg d "$rel" '{event:"short_review_stop",reason:$r,ownerQuestion:$d}')"
}

claim_scope_paths_json() { # KEY PR HEAD BASE
  local key=$1 pr=$2 head=$3 base=$4 f paths
  f="$(claim_dir "$key")/state.json"
  paths=""
  if [ -f "$f" ]; then
    paths=$(jq -c --arg repo "$REPO_GH" --arg pr "$pr" --arg head "$head" --arg base "$base" '
      [ (.reviewRounds.shortScopes // [])[] | select((.repo // "") == $repo and ((.pr // "")|tostring) == $pr and (.head // "") == $head and (.approvedBase // "") == $base) ] | last | .paths // []' "$f" 2>/dev/null) || paths=""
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

# apply_short_miss_marks FILE MARK_JSON: record the finding hashes already counted for each scope
# so a later full review of the same scope does not count the same finding again.
apply_short_miss_marks() { # FILE MARK_JSON
  local f=$1 marks=${2:-}
  [ -f "$f" ] && [ -n "$marks" ] && [ "$marks" != '{}' ] || return 0
  jq --argjson mark "$marks" '
    .reviewRounds.shortMissCounted = (
      ((.reviewRounds.shortMissCounted // {}) as $m
       | reduce ($mark | to_entries[]) as $e ($m; .[$e.key] = (((.[$e.key] // []) + $e.value) | unique))))' \
    "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || rm -f "$f.tmp.$$"
}

# extract_blocking_records FILE: print one normalized blocking finding text per line from a
# findings file, skipping findings whose in-short-scope line says no. Unmarked findings fail closed.
extract_blocking_records() { # FILE
  awk '
    function flush() {
      if (active && isblock && scope != "no") {
        gsub(/[[:space:]]+/, " ", txt); sub(/^ /, "", txt); sub(/ $/, "", txt)
        txt = tolower(txt)
        if (txt != "") print txt
      }
      active = 0; txt = ""; isblock = 0; scope = ""
    }
    function is_start(l) { return l ~ /^[[:space:]]*([-*+][[:space:]]+|[0-9]+[.)][[:space:]]+)?(\*\*|__)?FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\]/ }
    function is_cont(raw, line) {
      if (raw ~ /^[[:space:]]/) return 1
      if (line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/) return 1
      if (line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/) return 1
      if (line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/) return 1
      return 0
    }
    function is_meta(line) {
      return line ~ /^[Ww][Hh][Yy]-[Mm][Ii][Ss][Ss][Ee][Dd]:/ || line ~ /^[Oo][Ww][Nn][Ee][Rr]-[Cc][Hh][Oo][Ii][Cc][Ee]:/ || line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/
    }
    {
      raw = $0; line = $0
      sub(/[[:space:]]+$/, "", line); sub(/^[[:space:]]+/, "", line)
      if (is_start(line)) {
        flush()
        active = 1; isblock = (line ~ /\[blocking\]/); scope = ""
        txt = line
        sub(/^.*FINDING[[:space:]]+[0-9]+[[:space:]]+\[(blocking|non-blocking)\][[:space:]]*(\*\*|__)?[[:space:]]*:[[:space:]]*(\*\*|__)?[[:space:]]*/, "", txt)
        next
      }
      if (!active) next
      if (line == "") { flush(); next }
      if (line ~ /^[Ii][Nn]-[Ss][Hh][Oo][Rr][Tt]-[Ss][Cc][Oo][Pp][Ee]:/) {
        s = line; sub(/^[^:]*:[[:space:]]*/, "", s); scope = tolower(s); next
      }
      if (is_cont(raw, line)) { if (!is_meta(line)) txt = txt " " line; next }
      flush()
    }
    END { flush() }
  ' "$1"
}

# off_cycle_scan KEY PR STATE_JSON [REPO] [SOURCE_FILE]: with the state lock held, match blocking
# findings from SOURCE_FILE (or the latest recorded review round when no file is given) against
# every unpruned scope for this repository and pull request.
# Sets OFF_FOUND (0 or 1), OFF_HASHES and OFF_TEXTS (newly counted miss findings) and OFF_MARK_JSON
# (scope keys to mark as counted on the claim).
off_cycle_scan() {
  local key=$1 pr=$2 st=$3 repo=${4:-$REPO_GH} src=${5:-} claim_file=${6:-} texts_json=${7:-}
  local f scopes_json scope_count idx scope_json scope_head scope_base scope_key prior_json sh_json
  local latest_ids dup h hh text texts_file
  local scope_hashes=() mark_json='{}'
  OFF_FOUND=0; OFF_HASHES=(); OFF_TEXTS=(); OFF_MARK_JSON='{}'
  f=${claim_file:-$(claim_dir "$key")/state.json}
  jq -e '.reviewRounds | type=="object" and (.rounds|type)=="array" and (.rounds|length)>0 and (.findings|type)=="array"' "$f" >/dev/null 2>&1 || return 0
  latest_ids=$(jq -c '.reviewRounds.rounds[-1].ids // []' "$f" 2>/dev/null) || latest_ids='[]'
  scopes_json=$(printf '%s' "$st" | jq -c --arg repo "$repo" --arg pr "$pr" '[(.scopes // [])[] | select(((.repo // "") == $repo) and (((.pr // "")|tostring) == $pr))]' 2>/dev/null) || return 0
  scope_count=$(printf '%s' "$scopes_json" | jq 'length' 2>/dev/null) || scope_count=0
  [ "$scope_count" -gt 0 ] || return 0
  texts_file=$(mktemp "$TMP/review-off-texts.XXXXXX") || return 0
  if [ -n "$texts_json" ]; then
    if ! printf '%s' "$texts_json" | jq -r '.[]? // empty' > "$texts_file" 2>/dev/null; then
      rm -f "$texts_file"; return 0
    fi
  elif [ -n "$src" ]; then
    extract_blocking_records "$src" > "$texts_file" 2>/dev/null
  else
    jq -r --argjson ids "$latest_ids" '
      .reviewRounds.findings[]
      | select(.blocking == true and ((.id as $id | $ids | index($id)) != null))
      | select(.inShortScope == false | not)
      | .text
      | ascii_downcase | gsub("\\s+"; " ") | gsub("^ +| +$"; "")
    ' "$f" > "$texts_file" 2>/dev/null
  fi
  idx=0
  while [ "$idx" -lt "$scope_count" ]; do
    scope_json=$(printf '%s' "$scopes_json" | jq -c --argjson i "$idx" '.[$i]' 2>/dev/null) || { idx=$((idx+1)); continue; }
    scope_head=$(printf '%s' "$scope_json" | jq -r '.head // ""' 2>/dev/null) || scope_head=""
    scope_base=$(printf '%s' "$scope_json" | jq -r '.approvedBase // ""' 2>/dev/null) || scope_base=""
    scope_key="${repo}|${scope_head}|${scope_base}"
    prior_json=$(jq -c --arg sk "$scope_key" '(.reviewRounds.shortMissCounted // {})[$sk] // []' "$f" 2>/dev/null) || prior_json='[]'
    scope_hashes=()
    while IFS= read -r text; do
      [ -n "$text" ] || continue
      h=$(hash_norm_text "$text")
      if printf '%s' "$prior_json" | jq -e --arg h "$h" 'index($h) != null' >/dev/null 2>&1; then continue; fi
      dup=0
      if [ "${#scope_hashes[@]}" -gt 0 ]; then
        for hh in "${scope_hashes[@]}"; do
          if [ "$hh" = "$h" ]; then dup=1; break; fi
        done
      fi
      [ "$dup" = 1 ] && continue
      scope_hashes[${#scope_hashes[@]}]="$h"
      dup=0
      if [ "${#OFF_HASHES[@]}" -gt 0 ]; then
        for hh in "${OFF_HASHES[@]}"; do
          if [ "$hh" = "$h" ]; then dup=1; break; fi
        done
      fi
      if [ "$dup" = 0 ]; then
        OFF_HASHES[${#OFF_HASHES[@]}]="$h"
        OFF_TEXTS[${#OFF_TEXTS[@]}]="$text"
      fi
    done < "$texts_file"
    if [ "${#scope_hashes[@]}" -gt 0 ]; then
      sh_json=$(printf '%s\n' "${scope_hashes[@]}" | jq -R . | jq -sc 'unique') || sh_json='[]'
      mark_json=$(printf '%s' "$mark_json" | jq -c --arg sk "$scope_key" --argjson hs "$sh_json" '.[$sk] = (((.[$sk] // []) + $hs) | unique)') || mark_json='{}'
    fi
    idx=$((idx+1))
  done
  rm -f "$texts_file"
  OFF_MARK_JSON=$mark_json
  if [ "${#OFF_HASHES[@]}" -gt 0 ]; then OFF_FOUND=1; fi
  return 0
}

state_apply_miss() { # STATE_JSON NOW HASHES_JSON
  printf '%s' "$1" | jq -c --arg now "$2" --argjson hashes "$3" '
    .missesTotal = ((.missesTotal // 0) + 1)
    | .sameMisses = ((.sameMisses // {}) as $sm | reduce $hashes[] as $h ($sm; .[$h] = ((.[$h] // 0) + 1)))
    | (if (.stopped != true) and ((.missesTotal >= 2) or ([.sameMisses[] | select(. >= 2)] | length > 0)) then
         .stopped = true
         | .stoppedReason = (if ([.sameMisses[] | select(. >= 2)] | length > 0) then "same-finding-twice" else "two-misses" end)
         | .stoppedAt = $now
       else . end)'
}

state_add_pending_reports() { # STATE_JSON KEY NOW PR HEAD ADD_MISS MISS_KIND MISS_FILE ADD_STOP STOP_FILE
  printf '%s' "$1" | jq -c --arg k "$2" --arg now "$3" --arg pr "$4" --arg head "$5" \
    --argjson add_miss "$6" --arg miss_kind "$7" --arg miss_file "$8" \
    --argjson add_stop "$9" --arg stop_file "${10}" '
    (((.pendingReports // []) | map(select(
      (((($add_miss == 1) and (.key == $k) and (.kind == $miss_kind) and (.file == $miss_file))
       or (($add_stop == 1) and (.key == $k) and (.kind == "stop") and (.file == $stop_file))) | not)
    )))
    + (if $add_miss == 1 then [{key:$k,kind:$miss_kind,file:$miss_file,pr:$pr,head:$head,at:$now}] else [] end)
    + (if $add_stop == 1 then [{key:$k,kind:"stop",file:$stop_file,pr:$pr,head:$head,at:$now}] else [] end)) as $p
    | if ($p|length)==0 and ((.pendingReports // [])|length)==0 then del(.pendingReports) else .pendingReports=$p end'
}

# record_short_miss KEY PR HEAD NOW REPORT_TEXTS HASHS_JSON ST OFF_MARK CLAIM_FILE UPDATE_COMPLETE
#                    POST_MODE EFFECTIVE SHORT_BASE PATHS_JSON REPO
# One order for recording a miss, used by every caller:
# 1. write the per-event owner report file (MISS_REPORT_FILE);
# 2. apply the miss count, the complete-review scope update when UPDATE_COMPLETE=1, and the pending
#    owner report entry to the state, then write the state;
# 3. only after that write succeeds, mark the counted finding hashes on the claim.
# On failure no mark is applied, so the caller can journal the miss (or keep the journal entry
# during a drain) and a rerun or drain still counts it. Sets MISS_NOTIFY_STOP and MISS_NEW_STATE.
record_short_miss() {
  local key=$1 pr=$2 head=$3 now=$4 report_texts=$5 hashes_json=$6 st=$7 off_mark=$8 claim_file=$9
  local update_complete=${10} post_mode=${11} effective=${12} short_base=${13} paths_json=${14} repo=${15}
  local was_stopped new notify_stop=0 stop_file=''
  [ -n "$st" ] || return 1
  was_stopped=$(printf '%s' "$st" | jq -r 'if .stopped == true then 1 else 0 end' 2>/dev/null) || was_stopped=0
  write_miss_report "$key" "$pr" "$head" "$report_texts" || return 1
  new=$(state_apply_miss "$st" "$now" "$hashes_json") || return 1
  if [ "$update_complete" = 1 ]; then
    new=$(printf '%s' "$new" | jq -c --arg now "$now" --arg repo "$repo" --arg pr "$pr" --arg head "$head" --arg base "$short_base" --arg eff "$effective" --arg mode "$post_mode" --argjson paths "$paths_json" '
      if $mode == "short" then
        .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
        | (if $eff == "APPROVED" then
             .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr))))
               + [{repo:$repo, pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
           else . end)
      elif $eff == "APPROVED" then
        .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]
      else . end') || return 1
  fi
  if [ "$was_stopped" = 0 ] && printf '%s' "$new" | jq -e '.stopped == true' >/dev/null 2>&1; then
    notify_stop=1
    write_stop_report_json "$key" "$new" || return 1
    stop_file="$TMP/$key-short-review-stop.md"
  fi
  new=$(state_add_pending_reports "$new" "$key" "$now" "$pr" "$head" 1 "miss" "$MISS_REPORT_FILE" "$notify_stop" "$stop_file") || return 1
  short_review_state_write "$new" || return 1
  if [ -n "$claim_file" ] && [ -f "$claim_file" ] && [ "$off_mark" != '{}' ]; then
    apply_short_miss_marks "$claim_file" "$off_mark" || true
  fi
  MISS_NOTIFY_STOP=$notify_stop
  MISS_NEW_STATE=$new
  return 0
}

journal_apply_complete() { # ENTRY_FILE ENTRY_JSON
  local e=$2 key pr head repo claim_file effective post_mode short_base paths_json direct_miss source_file
  local st now off_found=0 off_mark='{}' hashes_json='[]' report_texts='' miss=0 new text h line direct_blocked_seen=0 direct_unreadable_text
  key=$(printf '%s' "$e" | jq -r '.key // ""' 2>/dev/null) || return 1
  pr=$(printf '%s' "$e" | jq -r '.pr // ""' 2>/dev/null) || return 1
  head=$(printf '%s' "$e" | jq -r '.head // ""' 2>/dev/null) || return 1
  repo=$(printf '%s' "$e" | jq -r '.repo // ""' 2>/dev/null) || return 1
  claim_file=$(printf '%s' "$e" | jq -r '.claimFile // ""' 2>/dev/null) || return 1
  effective=$(printf '%s' "$e" | jq -r '.effective // ""' 2>/dev/null) || return 1
  post_mode=$(printf '%s' "$e" | jq -r '.postMode // "full"' 2>/dev/null) || post_mode=full
  [ "$post_mode" = short ] || post_mode=full
  short_base=$(printf '%s' "$e" | jq -r '.shortBase // ""' 2>/dev/null) || return 1
  paths_json=$(printf '%s' "$e" | jq -c '.paths // []' 2>/dev/null) || return 1
  direct_miss=$(printf '%s' "$e" | jq -r 'if .directMiss == true or .directMiss == 1 then 1 else 0 end' 2>/dev/null) || direct_miss=0
  source_file=$(printf '%s' "$e" | jq -r '.sourceFile // ""' 2>/dev/null) || source_file=""
  [ -n "$key" ] && [ -n "$pr" ] && [ -n "$head" ] || return 1
  st=$(short_review_state_read) || return 1
  now=$(date -u +%FT%TZ)
  if [ "$repo" != "" ]; then
    off_cycle_scan "$key" "$pr" "$st" "$repo" "$source_file" "$claim_file"
    off_found=$OFF_FOUND; off_mark=$OFF_MARK_JSON
  fi
  if [ "$direct_miss" = 1 ]; then
    while IFS= read -r text; do
      [ -n "$text" ] || continue
      direct_blocked_seen=1
      h=$(hash_norm_text "$text")
      [ -n "$h" ] && hashes_json=$(printf '%s' "$hashes_json" | jq -c --arg h "$h" '. + [$h]')
      if [ -z "$report_texts" ]; then report_texts=$text; elif ! printf '%s\n' "$report_texts" | grep -Fxq -- "$text"; then report_texts="${report_texts}"$'\n'"$text"; fi
    done < <(printf '%s' "$e" | jq -r '.directTexts[]? // empty' 2>/dev/null)
    if [ "$direct_blocked_seen" = 0 ]; then
      direct_unreadable_text="The findings could not be read as blocking or non-blocking."
      if [ -z "$report_texts" ]; then report_texts=$direct_unreadable_text; elif ! printf '%s\n' "$report_texts" | grep -Fxq -- "$direct_unreadable_text"; then report_texts="${report_texts}"$'\n'"$direct_unreadable_text"; fi
    fi
  fi
  if [ "$off_found" = 1 ]; then
    for h in "${OFF_HASHES[@]}"; do
      [ -n "$h" ] && hashes_json=$(printf '%s' "$hashes_json" | jq -c --arg h "$h" '. + [$h]')
    done
    for line in "${OFF_TEXTS[@]}"; do
      [ -n "$line" ] || continue
      if [ -z "$report_texts" ]; then report_texts=$line; elif ! printf '%s\n' "$report_texts" | grep -Fxq -- "$line"; then report_texts="${report_texts}"$'\n'"$line"; fi
    done
  fi
  hashes_json=$(printf '%s' "$hashes_json" | jq -c 'unique') || return 1
  if [ "$direct_miss" = 1 ] || [ "$off_found" = 1 ]; then miss=1; fi
  if [ "$miss" = 1 ]; then
    record_short_miss "$key" "$pr" "$head" "$now" "$report_texts" "$hashes_json" "$st" "$off_mark" "$claim_file" 1 "$post_mode" "$effective" "$short_base" "$paths_json" "$repo" || return 1
  else
    new=$(printf '%s' "$st" | jq -c --arg now "$now" --arg repo "$repo" --arg pr "$pr" --arg head "$head" --arg base "$short_base" --arg eff "$effective" --arg mode "$post_mode" --argjson paths "$paths_json" '
      if $mode == "short" then
        .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
        | (if $eff == "APPROVED" then
             .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr))))
               + [{repo:$repo, pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
           else . end)
      elif $eff == "APPROVED" then
        .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]
      else . end') || return 1
    short_review_state_write "$new" || return 1
  fi
  if [ -n "$claim_file" ] && [ -f "$claim_file" ]; then
    if [ "$post_mode" = short ] && [ "$effective" = APPROVED ]; then
      jq --arg repo "$repo" --arg pr "$pr" --arg head "$head" --arg base "$short_base" '
        if (.reviewRounds|type)=="object" then
          .reviewRounds.shortScopes = [ (.reviewRounds.shortScopes // [])[] | select(((.repo // "") == $repo) and (((.pr // "")|tostring) == $pr) and (.head // "") == $head and (.approvedBase // "") == $base) ]
        else . end' "$claim_file" > "$claim_file.tmp.$$" && mv "$claim_file.tmp.$$" "$claim_file" || rm -f "$claim_file.tmp.$$"
    elif [ "$effective" = APPROVED ]; then
      jq 'if (.reviewRounds|type)=="object" then del(.reviewRounds.shortMissCounted) else . end' "$claim_file" > "$claim_file.tmp.$$" && mv "$claim_file.tmp.$$" "$claim_file" || rm -f "$claim_file.tmp.$$"
    fi
  fi
  return 0
}

journal_apply_off_cycle() { # ENTRY_FILE ENTRY_JSON
  local e=$2 key pr head repo claim_file effective st now off_found=0 off_mark hashes_json report_texts new h scopes_json scope_count texts_json
  key=$(printf '%s' "$e" | jq -r '.key // ""' 2>/dev/null) || return 1
  pr=$(printf '%s' "$e" | jq -r '.pr // ""' 2>/dev/null) || return 1
  head=$(printf '%s' "$e" | jq -r 'if (.head // "") == "" then "unknown" else .head end' 2>/dev/null) || head=unknown
  repo=$(printf '%s' "$e" | jq -r '.repo // ""' 2>/dev/null) || return 1
  claim_file=$(printf '%s' "$e" | jq -r '.claimFile // ""' 2>/dev/null) || return 1
  [ -n "$key" ] && [ -n "$pr" ] || return 1
  st=$(short_review_state_read) || return 1
  scopes_json=$(printf '%s' "$st" | jq -c --arg repo "$repo" --arg pr "$pr" '[(.scopes // [])[] | select(((.repo // "") == $repo) and (((.pr // "")|tostring) == $pr))]' 2>/dev/null) || return 1
  scope_count=$(printf '%s' "$scopes_json" | jq 'length' 2>/dev/null) || scope_count=0
  [ "$scope_count" -gt 0 ] || return 0
  effective=$(printf '%s' "$e" | jq -r '.effective // ""' 2>/dev/null) || effective=""
  texts_json=$(printf '%s' "$e" | jq -c 'if (.texts|type)=="array" then .texts else [] end' 2>/dev/null) || texts_json='[]'
  now=$(date -u +%FT%TZ)
  off_cycle_scan "$key" "$pr" "$st" "$repo" "" "$claim_file" "$texts_json"
  off_found=$OFF_FOUND; off_mark=$OFF_MARK_JSON
  if [ "$off_found" = 1 ]; then
    hashes_json='[]'
    for h in "${OFF_HASHES[@]}"; do
      [ -n "$h" ] && hashes_json=$(printf '%s' "$hashes_json" | jq -c --arg h "$h" '. + [$h]')
    done
    hashes_json=$(printf '%s' "$hashes_json" | jq -c 'unique') || return 1
    report_texts=$(printf '%s\n' "${OFF_TEXTS[@]}")
    record_short_miss "$key" "$pr" "$head" "$now" "$report_texts" "$hashes_json" "$st" "$off_mark" "$claim_file" 0 "" "" "" "[]" "$repo" || return 1
  elif [ "$effective" = APPROVED ]; then
    new=$(printf '%s' "$st" | jq -c --arg repo "$repo" --arg pr "$pr" '
      .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]') || return 1
    short_review_state_write "$new" || return 1
    if [ -n "$claim_file" ] && [ -f "$claim_file" ]; then
      jq 'if (.reviewRounds|type)=="object" then del(.reviewRounds.shortMissCounted) else . end' "$claim_file" > "$claim_file.tmp.$$" && mv "$claim_file.tmp.$$" "$claim_file" || rm -f "$claim_file.tmp.$$"
    fi
  fi
  return 0
}

journal_apply_count() { # ENTRY_FILE ENTRY_JSON
  local e=$2 key pr head repo base paths_json st now new
  key=$(printf '%s' "$e" | jq -r '.key // ""' 2>/dev/null) || return 1
  pr=$(printf '%s' "$e" | jq -r '.pr // ""' 2>/dev/null) || return 1
  head=$(printf '%s' "$e" | jq -r '.head // ""' 2>/dev/null) || return 1
  repo=$(printf '%s' "$e" | jq -r '.repo // ""' 2>/dev/null) || return 1
  base=$(printf '%s' "$e" | jq -r '.shortBase // ""' 2>/dev/null) || return 1
  paths_json=$(printf '%s' "$e" | jq -c '.paths // []' 2>/dev/null) || return 1
  [ -n "$key" ] && [ -n "$pr" ] && [ -n "$head" ] || return 1
  st=$(short_review_state_read) || return 1
  now=$(date -u +%FT%TZ)
  new=$(printf '%s' "$st" | jq -c --arg repo "$repo" --arg pr "$pr" --arg head "$head" --arg base "$base" --arg now "$now" --argjson paths "$paths_json" '
    .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
    | (if $base != "" and $head != "" then
         .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr) or (.head // "") != $head or (.approvedBase // "") != $base)))
           + [{repo:$repo, pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
       else . end)') || return 1
  short_review_state_write "$new" || return 1
  return 0
}

# A journal drain must not write another ticket's claim state without that claim's lock.
RT_CLAIM_OWNER=""
RT_CLAIM_KEY=""
RT_CLAIM_SLUG=""
rt_claim_lock() { # KEY SLUG
  local key=$1 slug=$2
  RT_CLAIM_OWNER=""; RT_CLAIM_KEY=""; RT_CLAIM_SLUG=""
  [ -n "$key" ] || return 1
  case "$key" in *[!A-Za-z0-9-]*) return 1;; esac
  case "$slug" in ''|[!a-z0-9_]*|*[!a-z0-9_.-]*) return 1;; esac
  RT_CLAIM_OWNER="review-trial-$$-$(now_epoch)-${RANDOM:-0}"
  if "$SF/bin/lock.sh" acquire "claim-$slug-$key" "$RT_CLAIM_OWNER" 90 >/dev/null 2>&1; then
    RT_CLAIM_KEY=$key
    RT_CLAIM_SLUG=$slug
    return 0
  fi
  RT_CLAIM_OWNER=""
  return 1
}
rt_claim_unlock() {
  [ -n "${RT_CLAIM_OWNER:-}" ] || return 0
  if [ -n "${RT_CLAIM_KEY:-}" ] && [ -n "${RT_CLAIM_SLUG:-}" ]; then
    "$SF/bin/lock.sh" release "claim-$RT_CLAIM_SLUG-$RT_CLAIM_KEY" "$RT_CLAIM_OWNER" >/dev/null 2>&1 || true
  fi
  RT_CLAIM_OWNER=""; RT_CLAIM_KEY=""; RT_CLAIM_SLUG=""
}
# journal_entry_slug ENTRY_JSON: the project slug that owns the entry's claim, from the entry
# or its claim path so a drain in one project locks another project's claim correctly.
journal_entry_slug() { # ENTRY_JSON
  local e=$1 slug claim_file
  slug=$(printf '%s' "$e" | jq -r 'if (.projectSlug|type)=="string" then .projectSlug else "" end' 2>/dev/null) || slug=""
  if [ -z "$slug" ]; then
    claim_file=$(printf '%s' "$e" | jq -r 'if (.claimFile|type)=="string" then .claimFile else "" end' 2>/dev/null) || claim_file=""
    case "$claim_file" in
      "$CLAIM_ROOT"/*/*/state.json)
        slug=${claim_file#"$CLAIM_ROOT"/}
        slug=${slug%%/*};;
    esac
  fi
  [ -n "$slug" ] || slug=${PROJECT_SLUG:-}
  case "$slug" in ''|[!a-z0-9_]*|*[!a-z0-9_.-]*) return 1;; esac
  printf '%s\n' "$slug"
}

journal_apply_entry() { # ENTRY_FILE ENTRY_JSON [HELD_KEY]
  local ef=$1 e=$2 held_key=${3:-} kind key claim_file slug rc=0
  RT_CLAIM_OWNER=""; RT_CLAIM_KEY=""; RT_CLAIM_SLUG=""
  kind=$(printf '%s' "$e" | jq -r '.kind // ""' 2>/dev/null) || return 1
  key=""
  case "$kind" in
    complete|off-cycle)
      key=$(printf '%s' "$e" | jq -r '.key // ""' 2>/dev/null) || return 1
      claim_file=$(printf '%s' "$e" | jq -r '.claimFile // ""' 2>/dev/null) || return 1
      if [ -n "$key" ] && [ -n "$claim_file" ] && [ -f "$claim_file" ] \
        && { [ -z "$held_key" ] || [ "$held_key" != "$key" ]; }; then
        slug=$(journal_entry_slug "$e") || return 2
        rt_claim_lock "$key" "$slug" || return 2
      fi;;
  esac
  case "$kind" in
    complete) journal_apply_complete "$ef" "$e" || rc=$?;;
    off-cycle) journal_apply_off_cycle "$ef" "$e" || rc=$?;;
    count) journal_apply_count "$ef" "$e" || rc=$?;;
    *) rc=1;;
  esac
  rt_claim_unlock
  [ "$rc" = 0 ] || return "$rc"
  rm -f "$ef" "${ef%.json}.findings" 2>/dev/null || true
  return 0
}

drain_journal_locked() { # [HELD_KEY]
  local d f e held_key=${1:-} rc=0 r
  d=$(short_review_journal_dir)
  [ -d "$d" ] || return 0
  # Entry names carry a zero-padded creation sequence, so glob order is creation order.
  for f in "$d"/*.json; do
    [ -f "$f" ] || continue
    e=$(cat "$f" 2>/dev/null) || { rc=1; continue; }
    r=0; journal_apply_entry "$f" "$e" "$held_key" || r=$?
    case "$r" in
      0) ;;
      2) [ "$rc" = 0 ] && rc=2;;
      *) rc=1;;
    esac
  done
  return "$rc"
}

drain_journal_best_effort() {
  local held_key=${1:-} locked=0 rc=0
  short_review_journal_pending || return 0
  if [ -n "$SHORT_REVIEW_LOCK_OWNER" ] || [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ]; then
    drain_journal_locked "$held_key" || rc=$?
    return "$rc"
  fi
  short_review_lock || return 1
  locked=1
  drain_journal_locked "$held_key" || rc=$?
  short_review_unlock
  return "$rc"
}

journal_add_count() { # KEY PR HEAD REPO BASE PATHS_JSON
  local entry
  entry=$(jq -nc --arg kind count --arg key "$1" --arg pr "$2" --arg head "$3" \
    --arg repo "$4" --arg shortBase "$5" --argjson paths "${6:-[]}" \
    --arg projectSlug "${PROJECT_SLUG:-}" \
    '{kind:$kind,key:$key,pr:$pr,head:$head,repo:$repo,shortBase:$shortBase,paths:$paths,projectSlug:$projectSlug}') || return 1
  [ -n "$entry" ] || return 1
  short_review_journal_add "$entry" >/dev/null
}

journal_add_off_cycle() { # KEY PR HEAD REPO CLAIM_FILE EFFECTIVE
  local entry texts_json='[]'
  if [ -f "$5" ]; then
    texts_json=$(jq -c '
      if (.reviewRounds|type)=="object" and (.reviewRounds.findings|type)=="array"
        and (.reviewRounds.rounds|type)=="array" and (.reviewRounds.rounds|length)>0 then
        (.reviewRounds.rounds[-1].ids // []) as $ids
        | [ .reviewRounds.findings[]
            | select(type=="object")
            | select(.blocking == true and (((.id // "") as $id | ($ids|index($id))) != null))
            | select(.inShortScope == false | not)
            | (.text // "")
            | ascii_downcase | gsub("\\s+"; " ") | gsub("^ +| +$"; "")
            | select(length > 0) ]
      else [] end
    ' "$5" 2>/dev/null) || texts_json='[]'
    if ! printf '%s' "$texts_json" | jq -e 'type=="array"' >/dev/null 2>&1; then texts_json='[]'; fi
  fi
  entry=$(jq -nc --arg kind off-cycle --arg key "$1" --arg pr "$2" --arg head "$3" \
    --arg repo "$4" --arg claimFile "$5" --arg effective "$6" --argjson texts "$texts_json" \
    --arg projectSlug "${PROJECT_SLUG:-}" \
    '{kind:$kind,key:$key,pr:$pr,head:$head,repo:$repo,claimFile:$claimFile,effective:$effective,texts:$texts,projectSlug:$projectSlug}') || return 1
  [ -n "$entry" ] || return 1
  short_review_journal_add "$entry" >/dev/null
}

gate_cmd() {
  local key=$1 head=$2 scope=${3:-${REVIEW_SCOPE:-}} st used trial locked=0
  if [ -n "$scope" ] && [ -f "$scope" ]; then
    scope=$(sed -n -E 's/^SCOPE:[[:space:]]*(.*)$/\1/p' "$scope" 2>/dev/null | head -1)
  fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then
    drain_journal_best_effort "$key" >/dev/null 2>&1 || true
    retry_pending_reports >/dev/null 2>&1 || true
  fi
  if ! trial_lock; then
    printf 'discard\n'; return 0
  fi
  [ "${SHORT_REVIEW_LOCK_HELD:-0}" = 1 ] || locked=1
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    printf 'discard\n'; return 0
  fi
  if short_review_journal_pending \
    || printf '%s' "$st" | jq -e '((.pendingReports // []) | length) > 0' >/dev/null 2>&1; then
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
  local f vfile short_verdict short_base effective merged work hashes blocked_texts direct_report_text h hh hashes_json
  local locked=0 state_ok=0 st stopped=0 was_stopped=0 pending_left=0 post_mode=full direct_miss=0 miss=0 rc=0
  local paths_json tmp_short now new miss_report miss_file miss_delivery miss_kind line
  local off_found=0 off_mark='{}' report_texts='' notify_stop=0 dup queued_miss=0 queued_stop=0
  local off_hashes=() off_texts=() direct_texts_json='[]' journal_path='' journal_entry='' keep_pending=0 sidecar=''
  local journal_unavailable='state lock unavailable'
  f="$(claim_dir "$key")/state.json"
  if [ ! -f "$f" ]; then echo "review-trial: no claim $key" >&2; exit 2; fi
  drain_journal_best_effort "$key" >/dev/null 2>&1 || true
  vfile=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.findingsFile // "") else "" end' "$f" 2>/dev/null) || vfile=""
  short_verdict=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.verdict // "") else "" end' "$f" 2>/dev/null) || short_verdict=""
  short_base=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.shortBase // "") else "" end' "$f" 2>/dev/null) || short_base=""
  [ -z "$short_base" ] && short_base=$(jq -r '.reviewShortBase // empty' "$f" 2>/dev/null) || true
  if [ -z "$vfile" ] || [ ! -f "$vfile" ] || [ ! -r "$vfile" ] \
    || { [ "$short_verdict" != APPROVED ] && [ "$short_verdict" != CHANGES_REQUESTED ]; }; then
    # No readable held short verdict: post the companion/plain full review alone.
    REVIEW_MODE=full "$SF/bin/review-comment.sh" "$key" "$pr" "$verdict" "$findings" "$qa" "$rm" "$qm"
    rc=$?
    if [ "$rc" = 0 ]; then
      jq 'del(.shortReviewPending, .reviewShortBase)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
      [ "$verdict" = APPROVED ] && exit 0 || exit 3
    fi
    exit 2
  fi
  work=$(mktemp -d "$TMP/review-trial.XXXXXX") || exit 2
  tmp_short="$work/short.md"
  sed '1,3d' "$vfile" > "$tmp_short" 2>/dev/null || : > "$tmp_short"
  merged="$work/merged.md"
  if ! merge_findings "$merged" "$findings" "$tmp_short"; then
    rm -rf "$work"; exit 2
  fi
  if [ "$short_verdict" = CHANGES_REQUESTED ] || [ "$verdict" = CHANGES_REQUESTED ]; then
    effective=CHANGES_REQUESTED
  else
    effective=APPROVED
  fi
  direct_miss=0; blocked_texts=""; direct_report_text=""
  if [ "$short_verdict" = APPROVED ] && [ "$verdict" = CHANGES_REQUESTED ]; then
    if companion_has_only_minor_findings "$findings"; then
      direct_miss=0
    else
      direct_miss=1
      blocked_texts=$(extract_blocking_texts "$findings")
      direct_texts_json=$(printf '%s\n' "$blocked_texts" | jq -Rs 'split("\n") | map(select(length>0))' 2>/dev/null) || direct_texts_json='[]'
      if [ -n "$blocked_texts" ]; then
        direct_report_text=$blocked_texts
      else
        direct_report_text="The findings could not be read as blocking or non-blocking."
      fi
    fi
  fi
  # Read state without holding its lock across the forge comment post below.
  retry_pending_reports >/dev/null 2>&1 || true
  if trial_lock; then
    drain_journal_locked "$key" >/dev/null 2>&1 || true
    if st=$(short_review_state_read); then state_ok=1; else state_ok=0; fi
    short_review_unlock
  else
    state_ok=0
  fi
  if [ "$state_ok" = 1 ]; then
    if printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then was_stopped=1; fi
    if printf '%s' "$st" | jq -e '((.pendingReports // []) | length) > 0' >/dev/null 2>&1; then pending_left=1; fi
    if [ "$was_stopped" = 1 ] || [ "$pending_left" = 1 ] || ! short_review_enabled || short_review_journal_pending; then
      stopped=1
    fi
  else
    stopped=1
  fi
  post_mode=full
  [ "$stopped" = 0 ] && post_mode=short
  if ! REVIEW_MODE="$post_mode" REVIEW_SHORT_BASE="$short_base" REVIEW_SHORT_VERDICT="$short_verdict" REVIEW_FULL_VERDICT="$verdict" REVIEW_SHORT_MISS="$direct_miss" \
    "$SF/bin/review-comment.sh" "$key" "$pr" "$effective" "$merged" "$qa" "$rm" "$qm"; then
    rm -rf "$work"; exit 2
  fi
  # Reacquire the state lock for the short updates and the earlier-scope miss check.
  if trial_lock; then
    locked=1
    drain_journal_locked "$key" >/dev/null 2>&1 || true
  fi
  if [ "$locked" = 1 ]; then
    if st=$(short_review_state_read); then state_ok=1; else state_ok=0; fi
  else
    state_ok=0
  fi
  if [ "$state_ok" = 1 ] && short_review_journal_pending; then state_ok=0; fi
  was_stopped=0
  if [ "$state_ok" = 1 ] && printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1; then was_stopped=1; fi
  off_found=0
  if [ "$state_ok" = 1 ]; then
    off_cycle_scan "$key" "$pr" "$st" "$REPO_GH" "$findings" "$f"
    off_found=$OFF_FOUND
    if [ "$off_found" = 1 ]; then
      off_hashes=("${OFF_HASHES[@]}")
      off_texts=("${OFF_TEXTS[@]}")
      off_mark=$OFF_MARK_JSON
    fi
  fi
  if [ "$state_ok" = 1 ]; then
    miss=0
    hashes=()
    if [ "$direct_miss" = 1 ]; then
      miss=1
      while IFS= read -r h; do
        [ -n "$h" ] || continue
        h=$(hash_norm_text "$h")
        dup=0
        if [ "${#hashes[@]}" -gt 0 ]; then
          for hh in "${hashes[@]}"; do
            if [ "$hh" = "$h" ]; then dup=1; break; fi
          done
        fi
        [ "$dup" = 0 ] && hashes[${#hashes[@]}]="$h"
      done <<< "$blocked_texts"
    fi
    if [ "$off_found" = 1 ]; then
      miss=1
      for h in "${off_hashes[@]}"; do
        dup=0
        if [ "${#hashes[@]}" -gt 0 ]; then
          for hh in "${hashes[@]}"; do
            if [ "$hh" = "$h" ]; then dup=1; break; fi
          done
        fi
        [ "$dup" = 0 ] && hashes[${#hashes[@]}]="$h"
      done
    fi
    report_texts=""
    if [ "$direct_miss" = 1 ]; then report_texts=$direct_report_text; fi
    if [ "$off_found" = 1 ]; then
      for h in "${off_texts[@]}"; do
        [ -n "$h" ] || continue
        line=$(printf '%s' "$h" | sed -E 's/[[:space:]]+$//')
        if [ -z "$report_texts" ]; then
          report_texts=$line
        elif ! printf '%s\n' "$report_texts" | grep -Fxq -- "$line"; then
          report_texts="${report_texts}"$'\n'"$line"
        fi
      done
    fi
    now=$(date -u +%FT%TZ)
    new=$st
    miss_file=""
    notify_stop=0
    if [ "$miss" = 1 ]; then
      if [ "$direct_miss" = 1 ]; then miss_kind=companion; else miss_kind=off-cycle; fi
      hashes_json='[]'
      if [ "${#hashes[@]}" -gt 0 ]; then
        hashes_json=$(printf '%s\n' "${hashes[@]}" | jq -R 'select(length>0)' | jq -sc 'unique') || hashes_json='[]'
      fi
      if [ "$post_mode" = short ]; then
        paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$short_base")
      else
        paths_json='[]'
      fi
      if record_short_miss "$key" "$pr" "$head" "$now" "$report_texts" "$hashes_json" "$st" "$off_mark" "$f" 1 "$post_mode" "$effective" "$short_base" "$paths_json" "$REPO_GH"; then
        miss_file=$MISS_REPORT_FILE
        queued_miss=1
        notify_stop=$MISS_NOTIFY_STOP
        [ "$notify_stop" = 1 ] && queued_stop=1
        new=$MISS_NEW_STATE
      else
        echo "review-trial: could not write short review state for head $head" >&2
        journal_unavailable='state write failed'
        state_ok=0
      fi
    else
      if [ "$post_mode" = short ]; then
        paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$short_base")
        new=$(printf '%s' "$new" | jq -c --arg repo "$REPO_GH" --arg eff "$effective" --arg pr "$pr" --arg head "$head" --arg base "$short_base" --arg now "$now" --argjson paths "$paths_json" '
          .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
          | (if $eff == "APPROVED" then
               .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr))))
                 + [{repo:$repo, pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
             else . end)') || new=""
      elif [ "$effective" = APPROVED ]; then
        new=$(printf '%s' "$new" | jq -c --arg repo "$REPO_GH" --arg pr "$pr" '
          .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]') || new=""
      fi
      if [ -z "$new" ]; then
        journal_unavailable='state write failed'
        state_ok=0
      elif [ "$new" != "$st" ]; then
        if ! short_review_state_write "$new"; then
          echo "review-trial: could not write short review state for head $head" >&2
          journal_unavailable='state write failed'
          state_ok=0
        fi
      fi
    fi
    if [ "$state_ok" = 1 ]; then
      if [ "$post_mode" = short ] && [ "$effective" = APPROVED ]; then
        jq --arg repo "$REPO_GH" --arg pr "$pr" --arg head "$head" --arg base "$short_base" '
          if (.reviewRounds|type)=="object" then
            .reviewRounds.shortScopes = [ (.reviewRounds.shortScopes // [])[] | select(((.repo // "") == $repo) and (((.pr // "")|tostring) == $pr) and (.head // "") == $head and (.approvedBase // "") == $base) ]
          else . end' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
      elif [ "$effective" = APPROVED ]; then
        jq 'if (.reviewRounds|type)=="object" then del(.reviewRounds.shortMissCounted) else . end' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
      fi
    fi
  fi
  if [ "$state_ok" != 1 ]; then
    # The state lock stayed busy or the state write failed. Journal the completion, including
    # any miss, so it is applied when the state is writable and short reviews stay full until then.
    if [ "$post_mode" = short ] && [ "$effective" = APPROVED ]; then
      paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$short_base")
    else
      paths_json='[]'
    fi
    journal_entry=$(jq -nc --arg kind complete --arg key "$key" --arg pr "$pr" --arg head "$head" \
      --arg repo "$REPO_GH" --arg claimFile "$f" --arg effective "$effective" --arg postMode "$post_mode" \
      --arg shortBase "$short_base" --argjson paths "$paths_json" --argjson directMiss "$direct_miss" \
      --argjson directTexts "$direct_texts_json" --arg sourceFile "$findings" --arg projectSlug "${PROJECT_SLUG:-}" \
      '{kind:$kind,key:$key,pr:$pr,head:$head,repo:$repo,claimFile:$claimFile,effective:$effective,postMode:$postMode,shortBase:$shortBase,paths:$paths,directMiss:$directMiss,directTexts:$directTexts,sourceFile:$sourceFile,projectSlug:$projectSlug}') || journal_entry=""
    if [ -n "$journal_entry" ] && journal_path=$(short_review_journal_add "$journal_entry"); then
      if [ -n "$findings" ] && [ -f "$findings" ]; then
        sidecar="${journal_path%.json}.findings"
        if cp "$findings" "$sidecar" 2>/dev/null; then
          jq --arg sf "$sidecar" '.sourceFile=$sf' "$journal_path" > "$journal_path.tmp" && mv "$journal_path.tmp" "$journal_path" || true
        fi
      fi
      echo "review-trial: short review $journal_unavailable; completion for head $head journaled for later application" >&2
      log "$key" review "short review completion journaled ($journal_unavailable)" "$(jq -nc --arg p "$post_mode" --arg e "$effective" '{event:"short_review_journal",kind:"complete",mode:$p,effective:$e}')" || true
      if [ "$direct_miss" = 1 ]; then
        echo "MISS: short review approved head ${head:0:7} but the companion full review requested changes; missed blocking finding(s) journaled; owner report pending (journal)" >&2
      fi
    else
      echo "review-trial: short review $journal_unavailable and the update could not be journaled for head $head" >&2
      keep_pending=1
    fi
  fi
  if [ "$locked" = 1 ]; then short_review_unlock; locked=0; fi
  if [ "$state_ok" = 1 ]; then
    if [ "$miss" = 1 ]; then
      miss_report=$miss_file
      if deliver_owner_report "$key" miss "$miss_report" "$pr" "$head" "$queued_miss"; then miss_delivery=delivered; else miss_delivery=pending; fi
      if [ "$miss_kind" = companion ]; then
        printf 'MISS: short review approved head %s but the companion full review requested changes; missed blocking finding(s) recorded; owner report %s (%s)\n' "${head:0:7}" "$miss_delivery" "$miss_report"
        log "$key" review "short review miss: companion full review requested changes; owner report $miss_delivery" "$(jq -nc --arg d "$miss_delivery" '{event:"short_review_miss",kind:"companion",ownerReport:$d}')"
      else
        printf 'MISS: later full review on %s PR %s found blocking finding(s) the short review approved; owner report %s (%s)\n' "$key" "$pr" "$miss_delivery" "$miss_report"
        log "$key" review "short review miss: later full review found a blocking finding in the approved scope; owner report $miss_delivery" "$(jq -nc --arg d "$miss_delivery" '{event:"short_review_miss",kind:"off-cycle",ownerReport:$d}')"
      fi
    fi
    if [ "$notify_stop" = 1 ]; then notify_stop_report "$key" "$pr" "$head" "$queued_stop"; fi
  fi
  rm -rf "$work"
  if [ "$keep_pending" != 1 ]; then
    jq 'del(.shortReviewPending, .reviewShortBase)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
  fi
  if [ "$effective" = APPROVED ]; then exit 0; else exit 3; fi
}

count_cmd() {
  local key=$1 pr=$2 head=$3 f locked=0 st base paths_json now new approved=0 use_base=""
  f="$(claim_dir "$key")/state.json"
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then
    drain_journal_best_effort "$key" >/dev/null 2>&1 || true
  fi
  base=""
  if [ -f "$f" ]; then base=$(jq -r '.reviewShortBase // empty' "$f" 2>/dev/null) || base=""; fi
  paths_json="[]"
  if [ -n "$base" ] && [ -f "$f" ] && jq -e '.reviewApproved == true' "$f" >/dev/null 2>&1; then
    approved=1
    use_base=$base
    paths_json=$(claim_scope_paths_json "$key" "$pr" "$head" "$base")
  fi
  if ! trial_lock; then
    if journal_add_count "$key" "$pr" "$head" "$REPO_GH" "$use_base" "$paths_json"; then
      printf 'short review count journaled for later application\n'
      exit 0
    fi
    echo "review-trial: could not take the short review state lock or journal the count" >&2
    exit 1
  fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    if journal_add_count "$key" "$pr" "$head" "$REPO_GH" "$use_base" "$paths_json"; then
      printf 'short review count journaled for later application\n'
      exit 0
    fi
    echo "review-trial: short review state is unreadable" >&2
    exit 1
  fi
  now=$(date -u +%FT%TZ)
  new=$(printf '%s' "$st" | jq -c --arg repo "$REPO_GH" --arg pr "$pr" --arg head "$head" --arg base "$base" --arg now "$now" --argjson paths "$paths_json" --argjson approved "$approved" '
    .shortReviewsUsed = ((.shortReviewsUsed // 0) + 1)
    | (if ($approved == 1) and $base != "" and $head != "" then
         .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr) or (.head // "") != $head or (.approvedBase // "") != $base)))
           + [{repo:$repo, pr:($pr|tonumber? // $pr), head:$head, approvedBase:$base, paths:$paths, at:$now}])
       else . end)') || new=""
  if [ -z "$new" ] || ! short_review_state_write "$new"; then
    [ "$locked" = 1 ] && short_review_unlock
    if journal_add_count "$key" "$pr" "$head" "$REPO_GH" "$use_base" "$paths_json"; then
      printf 'short review count journaled for later application\n'
      exit 0
    fi
    echo "review-trial: could not write short review state or journal the count" >&2
    exit 1
  fi
  [ "$locked" = 1 ] && short_review_unlock
  printf 'short review counted (used %s)\n' "$(printf '%s' "$new" | jq -r '.shortReviewsUsed')"
}

record_off_cycle_cmd() {
  local key=$1 pr=$2 f locked=0 st effective latest_head
  local off_found=0 off_mark='{}' hashes=() texts=() h hashes_json now new miss_report miss_file miss_delivery notify_stop=0 queued_miss=0 queued_stop=0 miss_journaled=0
  local scopes_json scope_count
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || exit 0
  drain_journal_best_effort "$key" >/dev/null 2>&1 || true
  effective=$(jq -r '.reviewRounds.rounds[-1].verdict // empty' "$f" 2>/dev/null) || effective=""
  latest_head=$(jq -r '.reviewRounds.rounds[-1].head // "unknown"' "$f" 2>/dev/null) || latest_head=unknown
  [ -n "$latest_head" ] || latest_head=unknown
  retry_pending_reports >/dev/null 2>&1 || true
  if ! trial_lock; then
    if journal_add_off_cycle "$key" "$pr" "$latest_head" "$REPO_GH" "$f" "$effective"; then
      echo "review-trial: short review state lock unavailable; later full review miss check for PR $pr journaled for later application" >&2
      exit 0
    fi
    echo "review-trial: short review state lock unavailable; later full review miss for PR $pr not recorded" >&2
    exit 1
  fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  if ! st=$(short_review_state_read); then
    [ "$locked" = 1 ] && short_review_unlock
    if journal_add_off_cycle "$key" "$pr" "$latest_head" "$REPO_GH" "$f" "$effective"; then
      echo "review-trial: short review state unreadable; later full review miss check for PR $pr journaled for later application" >&2
      exit 0
    fi
    echo "review-trial: short review state unreadable; later full review miss for PR $pr not recorded" >&2
    exit 1
  fi
  scopes_json=$(printf '%s' "$st" | jq -c --arg repo "$REPO_GH" --arg pr "$pr" '[(.scopes // [])[] | select(((.repo // "") == $repo) and (((.pr // "")|tostring) == $pr))]' 2>/dev/null) || scopes_json='[]'
  scope_count=$(printf '%s' "$scopes_json" | jq 'length' 2>/dev/null) || scope_count=0
  if [ "$scope_count" -eq 0 ]; then
    [ "$locked" = 1 ] && short_review_unlock
    exit 0
  fi
  if ! jq -e '.reviewRounds | type=="object" and (.rounds|type)=="array" and (.rounds|length)>0 and (.findings|type)=="array"' "$f" >/dev/null 2>&1; then
    [ "$locked" = 1 ] && short_review_unlock
    exit 0
  fi
  off_cycle_scan "$key" "$pr" "$st" "$REPO_GH" "" "$f"
  off_found=$OFF_FOUND
  if [ "$off_found" = 1 ]; then
    hashes=("${OFF_HASHES[@]}")
    texts=("${OFF_TEXTS[@]}")
    off_mark=$OFF_MARK_JSON
    hashes_json='[]'
    if [ "${#hashes[@]}" -gt 0 ]; then
      hashes_json=$(printf '%s\n' "${hashes[@]}" | jq -R 'select(length>0)' | jq -sc 'unique') || hashes_json='[]'
    fi
    now=$(date -u +%FT%TZ)
    if record_short_miss "$key" "$pr" "$latest_head" "$now" "$(printf '%s\n' "${texts[@]}")" "$hashes_json" "$st" "$off_mark" "$f" 0 "" "" "" "[]" "$REPO_GH"; then
      queued_miss=1
      miss_file=$MISS_REPORT_FILE
      notify_stop=$MISS_NOTIFY_STOP
      [ "$notify_stop" = 1 ] && queued_stop=1
    else
      echo "review-trial: could not record short review miss for PR $pr" >&2
      if journal_add_off_cycle "$key" "$pr" "$latest_head" "$REPO_GH" "$f" "$effective"; then
        miss_journaled=1
        echo "review-trial: later full review miss for PR $pr journaled for later application" >&2
      else
        [ "$locked" = 1 ] && short_review_unlock
        locked=0
        echo "review-trial: later full review miss for PR $pr not recorded" >&2
        exit 1
      fi
    fi
  elif [ "$effective" = APPROVED ]; then
    new=$(printf '%s' "$st" | jq -c --arg repo "$REPO_GH" --arg pr "$pr" '
      .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]') || new=""
    if [ -n "$new" ]; then short_review_state_write "$new" || true; fi
    jq 'if (.reviewRounds|type)=="object" then del(.reviewRounds.shortMissCounted) else . end' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || true
  fi
  [ "$locked" = 1 ] && short_review_unlock
  if [ "$off_found" = 1 ]; then
    if [ "$miss_journaled" = 1 ]; then
      printf 'MISS: later full review on %s PR %s found blocking finding(s) the short review approved; owner report pending (journal)\n' "$key" "$pr"
      log "$key" review "short review miss: later full review found a blocking finding in the approved scope; owner report pending (journal)" "$(jq -nc '{event:"short_review_miss",kind:"off-cycle",ownerReport:"pending"}')"
      exit 0
    fi
    miss_report="${miss_file:-${MISS_REPORT_FILE:-$TMP/$key-short-review-miss.md}}"
    if deliver_owner_report "$key" miss "$miss_report" "$pr" "$latest_head" "$queued_miss"; then miss_delivery=delivered; else miss_delivery=pending; fi
    printf 'MISS: later full review on %s PR %s found blocking finding(s) the short review approved; owner report %s (%s)\n' "$key" "$pr" "$miss_delivery" "$miss_report"
    log "$key" review "short review miss: later full review found a blocking finding in the approved scope; owner report $miss_delivery" "$(jq -nc --arg d "$miss_delivery" '{event:"short_review_miss",kind:"off-cycle",ownerReport:$d}')"
    if [ "$notify_stop" = 1 ]; then notify_stop_report "$key" "$pr" "$latest_head" "$queued_stop"; fi
  fi
  exit 0
}

resume_cmd() {
  local locked=0 exists=0 st new err tmp="$TMP/review-trial-resume-$$.json"
  drain_journal_best_effort >/dev/null 2>&1 || true
  retry_pending_reports >/dev/null 2>&1 || true
  if ! trial_lock; then
    echo "review-trial: could not take the short review state lock" >&2
    exit 1
  fi
  if [ "${SHORT_REVIEW_LOCK_HELD:-0}" != 1 ]; then locked=1; fi
  drain_journal_locked >/dev/null 2>&1 || true
  if short_review_journal_pending; then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: refusing to resume: a short review update is still pending in the journal; fix it so it can be applied first" >&2
    exit 1
  fi
  [ -e "$SF/state/short-review.json" ] && exists=1
  # Read in this shell, not through a command substitution, so SHORT_REVIEW_STATE_ERROR survives.
  if ! short_review_state_read > "$tmp"; then
    err=$SHORT_REVIEW_STATE_ERROR
    rm -f "$tmp"
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: refusing to resume: $err ($SF/state/short-review.json); fix or remove the file by hand" >&2
    exit 1
  fi
  st=$(cat "$tmp" 2>/dev/null) || st=""
  rm -f "$tmp"
  if st=$(short_review_state_read) && printf '%s' "$st" | jq -e '((.pendingReports // []) | length) > 0' >/dev/null 2>&1; then
    [ "$locked" = 1 ] && short_review_unlock
    echo "review-trial: refusing to resume: an owner report is still pending delivery; deliver or remove it before turning short reviews back on" >&2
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
  drain) drain_journal_best_effort "${2:-}" >/dev/null 2>&1; exit $?;;
  *) echo "usage: review-trial.sh gate|hold|discard|complete|count|record-off-cycle|resume|drain ..." >&2; exit 1;;
esac
