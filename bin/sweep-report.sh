#!/bin/bash
# sweep-report.sh [--days N] [--since DATE --until DATE] [--json]
# Read only report of Factory Lead sessions and tokens per day plus sweep_run outcomes:
#   Claude records under ~/.claude/projects/*bots-factory-lead* (one count per message id)
#   OpenCode session_v2 metadata joined to session_message usage records through sqlite3 -readonly
#   (only counters, dates and ids; never message text)
#   logs/factory.jsonl event sweep_run outcomes
# A missing source prints "not reported", never 0. Exit 0, or 2 on bad arguments.
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
DAYS=7; SINCE=""; UNTIL=""; JSON=0
usage() { echo "usage: sweep-report.sh [--days N] [--since DATE --until DATE] [--json]"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --days) [ $# -ge 2 ] || { echo "sweep-report: --days needs a number" >&2; exit 2; }; DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#*=}"; shift;;
    --since) [ $# -ge 2 ] || { echo "sweep-report: --since needs a date" >&2; exit 2; }; SINCE="$2"; shift 2;;
    --since=*) SINCE="${1#*=}"; shift;;
    --until) [ $# -ge 2 ] || { echo "sweep-report: --until needs a date" >&2; exit 2; }; UNTIL="$2"; shift 2;;
    --until=*) UNTIL="${1#*=}"; shift;;
    --json) JSON=1; shift;;
    -h|--help) usage; exit 0;;
    *) echo "sweep-report: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in ''|*[!0-9]*|0) echo "sweep-report: --days must be a positive integer" >&2; exit 2;; esac
for d in "$SINCE" "$UNTIL"; do
  [ -z "$d" ] && continue
  [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "sweep-report: dates must be YYYY-MM-DD: $d" >&2; exit 2; }
done
to_epoch_day() { date -u -j -f "%Y-%m-%d %H:%M:%S" "$1 00:00:00" +%s 2>/dev/null || date -u -d "$1 00:00:00" +%s 2>/dev/null; }
epoch_to_day() { date -u -r "$1" +%F 2>/dev/null || date -u -d "@$1" +%F 2>/dev/null; }
TODAY=$(date -u +%F)
if [ -n "$SINCE" ] && [ -z "$UNTIL" ]; then UNTIL="$TODAY"; fi
if [ -z "$SINCE" ] && [ -z "$UNTIL" ]; then UNTIL="$TODAY"; fi
if [ -n "$UNTIL" ]; then
  UE=$(to_epoch_day "$UNTIL") || { echo "sweep-report: invalid date: $UNTIL" >&2; exit 2; }
else UE=""; fi
if [ -n "$SINCE" ]; then
  SE=$(to_epoch_day "$SINCE") || { echo "sweep-report: invalid date: $SINCE" >&2; exit 2; }
elif [ -n "$UE" ]; then
  SE=$((UE - (DAYS - 1) * 86400))
  SINCE=$(epoch_to_day "$SE") || exit 2
else SE=""; fi
if [ -z "$UNTIL" ] && [ -n "$SE" ]; then UNTIL=$(epoch_to_day "$UE") || exit 2; fi
[ "$SE" -le "$UE" ] || { echo "sweep-report: --since is after --until" >&2; exit 2; }
if [ $(( (UE - SE) / 86400 )) -gt 3660 ]; then echo "sweep-report: date range too large" >&2; exit 2; fi
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-sweep-report.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
DAYSFILE="$T/days"
: > "$DAYSFILE"
e=$SE
while [ "$e" -le "$UE" ]; do
  d=$(date -u -r "$e" +%F 2>/dev/null || date -u -d "@$e" +%F 2>/dev/null) || exit 2
  printf '%s\n' "$d" >> "$DAYSFILE"
  e=$((e + 86400))
done

# ---- Claude records ----
CLAUDE_STATUS="not reported"
CLAUDE_DAILY="$T/claude.tsv"
cp "$DAYSFILE" "$T/claude.raw" 2>/dev/null || true
CDIR="${FACTORY_CLAUDE_PROJECTS_DIR:-${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}}"
FILES=""
if [ -d "$CDIR" ]; then
  shopt -s nullglob
  for d in "$CDIR"/*bots-factory-lead*; do
    [ -d "$d" ] || continue
    while IFS= read -r f; do
      [ -n "$f" ] && [ -r "$f" ] && FILES="${FILES}${FILES:+$'\n'}$f"
    done < <(find "$d" -type f -name '*.jsonl' 2>/dev/null | LC_ALL=C sort)
  done
  shopt -u nullglob
fi
if [ -n "$FILES" ] && command -v jq >/dev/null 2>&1; then
  : > "$T/claude.rows"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    jq -Rr '
      (fromjson? // empty)
      | select(type == "object" and ((.message.usage? // null) | type) == "object" and ((.entrypoint // "") | tostring) != "opencode")
      | [
          ((.timestamp // .message.timestamp // "") | tostring),
          ((.sessionId // "") | tostring),
          ((.message.id // .uuid // "") | tostring),
          ((.message.usage.input_tokens // 0) | if type == "number" then floor else (tonumber? // 0) end),
          ((.message.usage.output_tokens // 0) | if type == "number" then floor else (tonumber? // 0) end),
          ((.message.usage.cache_read_input_tokens // 0) | if type == "number" then floor else (tonumber? // 0) end),
          ((.message.usage.cache_creation_input_tokens // 0) | if type == "number" then floor else (tonumber? // 0) end)
        ] | @tsv
    ' "$f" 2>/dev/null >> "$T/claude.rows" || true
  done <<< "$FILES"
  # One count per message id: keep the copy with the greatest output count for each non-empty id,
  # the same reconciliation as bin/usage.sh, so final token usage is not lost to an earlier partial row.
  awk -F '\t' 'BEGIN{OFS="\t"} {
    if ($3 == "") { print; next }
    key=$3; out=$5+0
    if (!(key in seen) || out >= bestout[key]) {
      if (!(key in seen)) order[++n]=key
      seen[key]=1; best[key]=$0; bestout[key]=out
    }
  }
  END { for (i=1;i<=n;i++) print best[order[i]] }' "$T/claude.rows" > "$T/claude.dedup"
  awk -F '\t' -v daysfile="$DAYSFILE" '
    BEGIN { while ((getline d < daysfile) > 0) { order[++n]=d; sess[d]=0; ti[d]=0; to[d]=0; cr[d]=0; cw[d]=0; active[d]=0 } }
    {
      date=substr($1,1,10)
      if (!(date in active)) next
      key=date SUBSEP $2
      if (!(key in seen)) { seen[key]=1; sess[date]++ }
      ti[date]+=$4; to[date]+=$5; cr[date]+=$6; cw[date]+=$7
    }
    END { for (i=1;i<=n;i++) { d=order[i]; print d "\t" sess[d] "\t" ti[d] "\t" to[d] "\t" cr[d] "\t" cw[d] } }
  ' "$T/claude.dedup" > "$CLAUDE_DAILY"
  CLAUDE_STATUS="reported"
else
  awk '{ print $1 "\t0\t0\t0\t0\t0" }' "$DAYSFILE" > "$CLAUDE_DAILY"
fi

# ---- OpenCode sessions ----
OPEN_STATUS="not reported"
OPEN_DAILY="$T/opencode.tsv"
ODB="${FACTORY_OPENCODE_DB:-${OPENCODE_DB:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db}}"
if [ -r "$ODB" ] && command -v sqlite3 >/dev/null 2>&1; then
  if sqlite3 -readonly -separator $'\t' "$ODB" "SELECT date(CASE WHEN m.time_created < 100000000000 THEN m.time_created ELSE m.time_created/1000 END,'unixepoch'),
       m.session_id,
       SUM(COALESCE(CAST(json_extract(m.data,'\$.tokens.input') AS INTEGER),0)),
       SUM(COALESCE(CAST(json_extract(m.data,'\$.tokens.output') AS INTEGER),0) + COALESCE(CAST(json_extract(m.data,'\$.tokens.reasoning') AS INTEGER),0)),
       SUM(COALESCE(CAST(json_extract(m.data,'\$.tokens.cache.read') AS INTEGER),0)),
       SUM(COALESCE(CAST(json_extract(m.data,'\$.tokens.cache.write') AS INTEGER),0))
     FROM session_message m JOIN session_v2 s ON s.id = m.session_id
     WHERE s.directory LIKE '%factory-lead%'
       AND m.type IN ('assistant','compaction')
       AND json_valid(m.data)
       AND json_type(m.data,'\$.tokens') = 'object'
     GROUP BY 1, m.session_id;" > "$T/opencode.rows" 2>/dev/null; then
    OPEN_STATUS="reported"
    awk -F '\t' -v daysfile="$DAYSFILE" '
      BEGIN { while ((getline d < daysfile) > 0) { order[++n]=d; sess[d]=0; ti[d]=0; to[d]=0; cr[d]=0; cw[d]=0; active[d]=0 } }
      { if (!($1 in active)) next; sess[$1]++; ti[$1]+=$3; to[$1]+=$4; cr[$1]+=$5; cw[$1]+=$6 }
      END { for (i=1;i<=n;i++) { d=order[i]; print d "\t" sess[d] "\t" ti[d] "\t" to[d] "\t" cr[d] "\t" cw[d] } }
    ' "$T/opencode.rows" > "$OPEN_DAILY"
  fi
fi
if [ "$OPEN_STATUS" != reported ]; then
  awk '{ print $1 "\t0\t0\t0\t0\t0" }' "$DAYSFILE" > "$OPEN_DAILY"
fi

# ---- sweep_run outcomes ----
SWEEP_STATUS="not reported"
SWEEP_DAILY="$T/sweeps.tsv"
if [ -r "$LOG" ] && command -v jq >/dev/null 2>&1; then
  SWEEP_STATUS="reported"
  jq -Rr '
    (fromjson? // empty)
    | select(type == "object" and .event == "sweep_run")
    | [((.time // "") | tostring | .[0:10]), ((.outcome // "unknown") | tostring)] | @tsv
  ' "$LOG" 2>/dev/null > "$T/sweeps.rows" || true
  awk -F '\t' -v daysfile="$DAYSFILE" '
    BEGIN { while ((getline d < daysfile) > 0) { order[++n]=d; q[d]=0; de[d]=0; fa[d]=0; active[d]=0 } }
    { if (!($1 in active)) next; if ($2=="quiet") q[$1]++; else if ($2=="decision") de[$1]++; else if ($2=="failure") fa[$1]++; else tot[$1]++ }
    END { for (i=1;i<=n;i++) { d=order[i]; print d "\t" q[d] "\t" de[d] "\t" fa[d] "\t" (q[d]+de[d]+fa[d]+(tot[d]+0)) } }
  ' "$T/sweeps.rows" > "$SWEEP_DAILY"
else
  awk '{ print $1 "\t0\t0\t0\t0" }' "$DAYSFILE" > "$SWEEP_DAILY"
fi

# ---- merge into JSON lines ----
: > "$T/days.ndjson"
while IFS= read -r date; do
  [ -n "$date" ] || continue
  cl=$(awk -F '\t' -v d="$date" '$1==d{print $2"\t"$3"\t"$4"\t"$5"\t"$6; exit}' "$CLAUDE_DAILY")
  op=$(awk -F '\t' -v d="$date" '$1==d{print $2"\t"$3"\t"$4"\t"$5"\t"$6; exit}' "$OPEN_DAILY")
  sw=$(awk -F '\t' -v d="$date" '$1==d{print $2"\t"$3"\t"$4"\t"$5; exit}' "$SWEEP_DAILY")
  cl_s=$(printf '%s' "$cl" | cut -f1); cl_i=$(printf '%s' "$cl" | cut -f2); cl_o=$(printf '%s' "$cl" | cut -f3); cl_r=$(printf '%s' "$cl" | cut -f4); cl_w=$(printf '%s' "$cl" | cut -f5)
  jq -nc --arg date "$date" --arg cst "$CLAUDE_STATUS" --arg ost "$OPEN_STATUS" --arg sst "$SWEEP_STATUS" \
    --argjson cs "${cl_s:-0}" --argjson ci "${cl_i:-0}" --argjson co "${cl_o:-0}" --argjson ccr "${cl_r:-0}" --argjson ccw "${cl_w:-0}" \
    --argjson os "${op%%$'\t'*}" --argjson oi "$(printf '%s' "$op" | cut -f2)" --argjson oo "$(printf '%s' "$op" | cut -f3)" --argjson ocr "$(printf '%s' "$op" | cut -f4)" --argjson ocw "$(printf '%s' "$op" | cut -f5)" \
    --argjson sq "$(printf '%s' "$sw" | cut -f1)" --argjson sd "$(printf '%s' "$sw" | cut -f2)" --argjson sf "$(printf '%s' "$sw" | cut -f3)" --argjson st "$(printf '%s' "$sw" | cut -f4)" '
    {
      date:$date,
      sources:{claude:$cst,opencode:$ost,sweep_runs:$sst},
      claude:(if $cst=="reported" then {reported:true,sessions:$cs,tokens:{input:$ci,output:$co,cacheRead:$ccr,cacheWrite:$ccw,cache_read:$ccr,cache_write:$ccw}} else {reported:false,status:"not reported",sessions:null,tokens:null} end),
      opencode:(if $ost=="reported" then {reported:true,sessions:$os,tokens:{input:$oi,output:$oo,cacheRead:$ocr,cacheWrite:$ocw,cache_read:$ocr,cache_write:$ocw}} else {reported:false,status:"not reported",sessions:null,tokens:null} end),
      sweep_runs:(if $sst=="reported" then {reported:true,quiet:$sq,decision:$sd,failure:$sf,total:$st} else {reported:false,status:"not reported",quiet:null,decision:null,failure:null,total:null} end),
      sweeps:(if $sst=="reported" then {reported:true,quiet:$sq,decision:$sd,failure:$sf,total:$st} else {reported:false,status:"not reported",quiet:null,decision:null,failure:null,total:null} end),
      claude_sessions:(if $cst=="reported" then $cs else null end),
      claude_input_tokens:(if $cst=="reported" then $ci else null end),
      claude_output_tokens:(if $cst=="reported" then $co else null end),
      claude_cache_read_tokens:(if $cst=="reported" then $ccr else null end),
      claude_cache_write_tokens:(if $cst=="reported" then $ccw else null end),
      opencode_sessions:(if $ost=="reported" then $os else null end),
      opencode_input_tokens:(if $ost=="reported" then $oi else null end),
      opencode_output_tokens:(if $ost=="reported" then $oo else null end),
      opencode_cache_read_tokens:(if $ost=="reported" then $ocr else null end),
      opencode_cache_write_tokens:(if $ost=="reported" then $ocw else null end),
      sweep_quiet:(if $sst=="reported" then $sq else null end),
      sweep_decision:(if $sst=="reported" then $sd else null end),
      sweep_failure:(if $sst=="reported" then $sf else null end),
      sessions:(if ($cst=="reported" or $ost=="reported") then ((if $cst=="reported" then $cs else 0 end)+(if $ost=="reported" then $os else 0 end)) else null end),
      tokens:(if ($cst=="reported" or $ost=="reported") then {
        input:((if $cst=="reported" then $ci else 0 end)+(if $ost=="reported" then $oi else 0 end)),
        output:((if $cst=="reported" then $co else 0 end)+(if $ost=="reported" then $oo else 0 end)),
        cacheRead:((if $cst=="reported" then $ccr else 0 end)+(if $ost=="reported" then $ocr else 0 end)),
        cacheWrite:((if $cst=="reported" then $ccw else 0 end)+(if $ost=="reported" then $ocw else 0 end))
      } else null end)
    }
  ' >> "$T/days.ndjson"
done < "$DAYSFILE"

if [ "$JSON" = 1 ]; then
  jq -s --arg since "$SINCE" --arg until "$UNTIL" --arg cs "$CLAUDE_STATUS" --arg os "$OPEN_STATUS" --arg ss "$SWEEP_STATUS" '
    {since:$since,until:$until,
     sources:{claude:$cs,opencode:$os,sweep_runs:$ss},
     days:., total_sessions:([.[] | select(.sessions != null) | .sessions] | if length == 0 then null else add end)}
  ' "$T/days.ndjson"
  exit 0
fi
printf 'Sweep report %s to %s\n' "$SINCE" "$UNTIL"
printf 'date        claude sessions  claude tokens (in/out/cache read/cache write)  opencode sessions  opencode tokens (in/out/cache read/cache write)  sweep runs (quiet/decision/failure)\n'
while IFS= read -r j; do
  printf '%s\n' "$j" | jq -r '
    def tok($x): if $x == null then "not reported" else "in \($x.input) out \($x.output) cache read \($x.cacheRead) cache write \($x.cacheWrite)" end;
    "\(.date)  " +
    (if .claude.reported then "\(.claude.sessions)" else "not reported" end) + "  " +
    (tok(.claude.tokens)) + "  " +
    (if .opencode.reported then "\(.opencode.sessions)" else "not reported" end) + "  " +
    (tok(.opencode.tokens)) + "  " +
    (if .sweep_runs.reported then "\(.sweep_runs.quiet)/\(.sweep_runs.decision)/\(.sweep_runs.failure)" else "not reported" end)
  '
done < "$T/days.ndjson"
exit 0
