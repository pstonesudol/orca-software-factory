#!/bin/bash
# context-size.sh [--days N] [--dispatch ID] [--json]
# Reports the latest step context size of worker runs and Factory Lead chats against limits.maxContextTokens.
# Read only: reads the factory log, the policy, bot.json files, the OpenCode database and Claude Code files.
# It never prints message text, titles or full paths. Nothing is stopped, restarted or compacted.
# Exit 0 for a report; 2 for bad arguments, no jq, a jq failure or a dispatch id not in the log.
set -uo pipefail
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
POLICY="${FACTORY_POLICY:-$SF/intake-policy.json}"
BOTS="${FACTORY_BOTS_DIR:-$HOME/.orca/bots}"
CLAUDE_DIR="${FACTORY_CONTEXT_CLAUDE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
OPENCODE_DB="${FACTORY_CONTEXT_OPENCODE_DB:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db}"
DAYS=1
DISPATCH=""
DISPATCH_SET=0
JSON=0
usage() {
  printf '%s\n' 'Usage: context-size.sh [--days N] [--dispatch ID] [--json]'
  printf '%s\n' 'Reports the latest step context size of worker runs and Factory Lead chats against limits.maxContextTokens.'
  printf '%s\n' 'Read only. Nothing is stopped, restarted or compacted.'
}
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0;;
    --days)
      [ $# -ge 2 ] || { echo "context-size: --days needs a number" >&2; exit 2; }
      DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#--days=}"; shift;;
    --dispatch)
      [ $# -ge 2 ] || { echo "context-size: --dispatch needs an id" >&2; exit 2; }
      DISPATCH="$2"; DISPATCH_SET=1; shift 2;;
    --dispatch=*) DISPATCH="${1#--dispatch=}"; DISPATCH_SET=1; shift;;
    --json) JSON=1; shift;;
    *) echo "context-size: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*) echo "context-size: --days must be a positive integer" >&2; exit 2;;
esac
DAYS=$(printf '%s' "$DAYS" | sed 's/^0*//')
case "$DAYS" in
  '') echo "context-size: --days must be a positive integer" >&2; exit 2;;
esac
if [ "$DISPATCH_SET" = 1 ] && [ -z "$DISPATCH" ]; then
  echo "context-size: --dispatch must not be empty" >&2; exit 2
fi
if [ -n "$DISPATCH" ] && ! printf '%s' "$DISPATCH" | grep -qE '^[A-Za-z0-9_.:-]+$'; then
  echo "context-size: --dispatch must be a dispatch id" >&2; exit 2
fi

command -v jq >/dev/null 2>&1 || { echo "context-size: jq is not installed" >&2; exit 2; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ofs-context-size.XXXXXX") || { echo "context-size: cannot create a temporary folder" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT INT TERM
jq_failed() { echo "context-size: jq failed" >&2; exit 2; }

# Resolve the limit from the policy. A missing policy, key or invalid value gives the default.
LIMIT=200000
LIMIT_SOURCE=default
if [ -r "$POLICY" ] && jq -e . "$POLICY" >/dev/null 2>&1; then
  raw_limit=$(jq -r 'try (.limits.maxContextTokens) catch null | if type == "number" and . >= 1 and . == floor then (floor | tostring) else empty end' "$POLICY" 2>/dev/null)
  case "$raw_limit" in
    ''|*[!0-9]*) ;;
    *) LIMIT="$raw_limit"; LIMIT_SOURCE=policy;;
  esac
fi

if [ -n "$DISPATCH" ]; then
  DAYS_JSON=null
  CUTOFF=0
else
  DAYS_JSON=$DAYS
  NOW=$(date -u +%s)
  CUTOFF=$((NOW - DAYS * 86400))
fi

write_status() { # STATUS MESSAGE FILE
  jq -n --arg s "$1" --arg m "$2" '{status:$s,message:(if $m == "" then null else $m end)}' > "$3" || jq_failed
}

# 1. Worker starts from the factory log.
if [ ! -e "$LOG" ] && [ ! -L "$LOG" ]; then
  echo "context-size: factory log is missing" >&2
  exit 2
fi
if [ ! -f "$LOG" ] || [ ! -r "$LOG" ]; then
  echo "context-size: factory log is not readable" >&2
  exit 2
fi
: > "$WORK/workers_in.jsonl"
jq -R -c --arg dispatch "$DISPATCH" --argjson cutoff "$CUTOFF" '
  (fromjson? // empty) |
  select(type == "object" and .event == "worker_start") |
  select((.dispatch | type) == "string" and (.dispatch | length) > 0) |
  (if (.model | type) == "string" then .model else "" end) as $model |
  (if (.time | type) == "string" then
     (try ((.time | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) catch null)
   else null end) as $epoch |
  select(if $dispatch != "" then .dispatch == $dispatch
   else ($epoch != null and $epoch >= $cutoff) end) |
  {dispatch: .dispatch,
   issue: (if (.issue | type) == "string" then .issue else null end),
   stage: (if (.stage | type) == "string" then .stage else null end),
   model: (if $model == "" then null else $model end),
   source: (if ($model | startswith("claude/")) then "claude" else "opencode" end),
   start: $epoch}
' "$LOG" > "$WORK/workers_in.jsonl" 2>/dev/null || { echo "context-size: cannot read the factory log" >&2; exit 2; }
jq -s 'sort_by((.start // 0), .dispatch) | group_by(.dispatch) | map(max_by(.start // 0))' "$WORK/workers_in.jsonl" > "$WORK/workers_in.json" || jq_failed
WORKER_COUNT=$(jq 'length' "$WORK/workers_in.json") || jq_failed
if [ -n "$DISPATCH" ] && [ "$WORKER_COUNT" -eq 0 ]; then
  echo "context-size: dispatch id not found in the log: $DISPATCH" >&2
  exit 2
fi

# 2. Factory Lead bot folders from bot.json files named Factory Lead.
: > "$WORK/bots.jsonl"
BOTS_ERR=0
if [ -e "$BOTS" ] || [ -L "$BOTS" ]; then
  if [ ! -d "$BOTS" ] || [ ! -r "$BOTS" ] || [ ! -x "$BOTS" ]; then
    BOTS_ERR=1
  else
    for bd in "$BOTS"/*; do
      [ -e "$bd" ] || [ -L "$bd" ] || continue
      [ -d "$bd" ] || continue
      if [ ! -r "$bd" ] || [ ! -x "$bd" ]; then
        BOTS_ERR=1
        continue
      fi
      bf="$bd/bot.json"
      [ -e "$bf" ] || [ -L "$bf" ] || continue
      if [ ! -f "$bf" ] || [ ! -r "$bf" ]; then
        BOTS_ERR=1
        continue
      fi
      if ! name=$(jq -r 'if type == "object" and (.name | type) == "string" then .name else "" end' "$bf" 2>/dev/null); then
        BOTS_ERR=1
        continue
      fi
      [ "$name" = "Factory Lead" ] || continue
      dir="$bd"
      bot=$(basename "$dir")
      resolved=$(cd -P "$dir" 2>/dev/null && pwd -P) || resolved="$dir"
      project=$(printf '%s' "$resolved" | sed 's/[^A-Za-z0-9]/-/g')
      jq -cn --arg bot "$bot" --arg dir "$dir" --arg project "$project" '{bot:$bot,dir:$dir,project:$project}' >> "$WORK/bots.jsonl" || jq_failed
    done
  fi
fi
jq -s 'unique_by(.dir)' "$WORK/bots.jsonl" > "$WORK/bots.json" || jq_failed

# 3. OpenCode database source.
OC_STATUS=ok
OC_MSG=""
: > "$WORK/oc_dispatch_raw.jsonl"
: > "$WORK/oc_steps_raw.jsonl"
: > "$WORK/oc_dispatch.json"
: > "$WORK/oc_steps.json"
if ! command -v sqlite3 >/dev/null 2>&1; then
  OC_STATUS=unreadable; OC_MSG="sqlite3 is not installed"
elif [ ! -e "$OPENCODE_DB" ]; then
  OC_STATUS=missing; OC_MSG="opencode database is missing"
elif [ ! -f "$OPENCODE_DB" ] || [ ! -r "$OPENCODE_DB" ]; then
  OC_STATUS=unreadable; OC_MSG="opencode database is not readable"
fi

sql_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"; }
sql_in_list() { # FILE -> SQL comma list of quoted values, or NULL
  local file="$1" out="" line q
  if [ -f "$file" ]; then
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      q=$(sql_quote "$line")
      if [ -z "$out" ]; then out="$q"; else out="$out,$q"; fi
    done < "$file"
  fi
  if [ -z "$out" ]; then printf 'NULL'; else printf '%s' "$out"; fi
}

if [ "$OC_STATUS" = ok ]; then
  TEXT_EXPR="CASE WHEN json_valid(m.data) AND json_type(m.data) = 'object' AND json_type(m.data, '\$.text') = 'text' THEN json_extract(m.data, '\$.text') ELSE '' END"
  SQL_DISPATCH="SELECT json_object(
      'session', m.session_id,
      'seq', m.seq,
      'time', m.time_created,
      'raw', CASE WHEN instr($TEXT_EXPR, '--dispatch-id ') > 0 THEN
        substr($TEXT_EXPR, instr($TEXT_EXPR, '--dispatch-id ') + 14,
          CASE WHEN instr(substr($TEXT_EXPR, instr($TEXT_EXPR, '--dispatch-id ') + 14), char(10)) > 0
            THEN instr(substr($TEXT_EXPR, instr($TEXT_EXPR, '--dispatch-id ') + 14), char(10)) - 1
            ELSE length($TEXT_EXPR) END)
      ELSE '' END
    )
    FROM session_message m
    JOIN session_v2 s ON s.id = m.session_id
    WHERE m.type = 'user'
      AND (s.parent_id IS NULL OR s.parent_id = '')
      AND instr(substr($TEXT_EXPR, 1, 300), 'You are a dispatched worker') > 0"
  printf '%s\n' "$SQL_DISPATCH" > "$WORK/oc_dispatch.sql" || { echo "context-size: cannot write a temporary file" >&2; exit 2; }
  if ! sqlite3 -readonly -cmd ".timeout 5000" "$OPENCODE_DB" < "$WORK/oc_dispatch.sql" > "$WORK/oc_dispatch_raw.jsonl" 2>"$WORK/oc.err"; then
    OC_STATUS=unreadable; OC_MSG="opencode database is unreadable"; : > "$WORK/oc_dispatch_raw.jsonl"
  else
    jq -c '
      (.raw // "") as $r |
      ([$r | match("ctx_[A-Za-z0-9_]+")] | if length > 0 then .[0].string else null end) as $id |
      {session:.session, seq:.seq, time:.time, dispatch:$id}
    ' "$WORK/oc_dispatch_raw.jsonl" > "$WORK/oc_dispatch.json" 2>/dev/null || jq_failed
  fi
fi

if [ "$OC_STATUS" = ok ]; then
  # Sessions whose dispatch message belongs to a target OpenCode worker.
  jq -r --slurpfile workers "$WORK/workers_in.json" '
    ($workers[0] | map(select(.source == "opencode") | .dispatch)) as $ids |
    select(.dispatch != null) | . as $d |
    select($ids | index($d.dispatch)) | $d.session
  ' "$WORK/oc_dispatch.json" 2>/dev/null | sort -u > "$WORK/oc_target_sessions.txt" || jq_failed
  SESS_SQL=$(sql_in_list "$WORK/oc_target_sessions.txt")
  if [ -z "$DISPATCH" ]; then
    jq -r '.[].dir' "$WORK/bots.json" > "$WORK/lead_dirs.txt" 2>/dev/null || jq_failed
    DIRS_SQL=$(sql_in_list "$WORK/lead_dirs.txt")
    CUTOFF_MS=$((CUTOFF * 1000))
    LEAD_CLAUSE="OR (s.directory IN ($DIRS_SQL) AND m.time_created >= $CUTOFF_MS)"
  else
    LEAD_CLAUSE=""
  fi
  SQL_STEPS="SELECT json_object(
      'session', m.session_id,
      'seq', m.seq,
      'time', m.time_created,
      'dir', s.directory,
      'tokens', COALESCE(CASE WHEN json_valid(m.data) THEN json_extract(m.data, '\$.tokens.input') END, 0)
        + COALESCE(CASE WHEN json_valid(m.data) THEN json_extract(m.data, '\$.tokens.cache.read') END, 0)
        + COALESCE(CASE WHEN json_valid(m.data) THEN json_extract(m.data, '\$.tokens.cache.write') END, 0),
      'provider', CASE WHEN json_valid(m.data) THEN json_extract(m.data, '\$.model.providerID') END,
      'model_id', CASE WHEN json_valid(m.data) THEN json_extract(m.data, '\$.model.id') END,
      'valid', CASE WHEN json_valid(m.data) THEN 1 ELSE 0 END
    )
    FROM session_message m
    JOIN session_v2 s ON s.id = m.session_id
    WHERE m.type = 'assistant'
      AND (s.parent_id IS NULL OR s.parent_id = '')
      AND (m.session_id IN ($SESS_SQL) $LEAD_CLAUSE)"
  printf '%s\n' "$SQL_STEPS" > "$WORK/oc_steps.sql" || { echo "context-size: cannot write a temporary file" >&2; exit 2; }
  if ! sqlite3 -readonly -cmd ".timeout 5000" "$OPENCODE_DB" < "$WORK/oc_steps.sql" > "$WORK/oc_steps_raw.jsonl" 2>"$WORK/oc.err"; then
    OC_STATUS=unreadable; OC_MSG="opencode database is unreadable"; : > "$WORK/oc_steps_raw.jsonl" "$WORK/oc_dispatch.json"
  else
    invalid_rows=$(jq -s 'map(select(.valid != 1)) | length > 0' "$WORK/oc_steps_raw.jsonl") || jq_failed
    if [ "$invalid_rows" = true ]; then
      OC_STATUS=partial; OC_MSG="some opencode rows could not be read"
    fi
    jq -c '
      (.valid == 1) as $ok |
      {session:.session, seq:.seq,
       time: (if (.time | type) == "number" then ((.time / 1000) | floor) else null end),
       dir:.dir,
       valid: $ok,
       tokens: (if $ok then ((.tokens // 0) | if type == "number" then . else 0 end) else null end),
       model: (if $ok and (.provider | type) == "string" and (.provider | length) > 0 and (.model_id | type) == "string" and (.model_id | length) > 0 then "\(.provider)/\(.model_id)"
               elif $ok and (.model_id | type) == "string" then .model_id
               else null end)}
      | select((.valid == true and .tokens > 0) or (.valid == false))
    ' "$WORK/oc_steps_raw.jsonl" > "$WORK/oc_steps.jsonl" 2>/dev/null || jq_failed
    jq -s '.' "$WORK/oc_steps.jsonl" > "$WORK/oc_steps.json" || jq_failed
  fi
fi
jq -s '.' "$WORK/oc_dispatch.json" > "$WORK/oc_dispatch_arr.json" || jq_failed
mv "$WORK/oc_dispatch_arr.json" "$WORK/oc_dispatch.json" || jq_failed
if [ "$OC_STATUS" != ok ] && [ "$OC_STATUS" != partial ]; then
  echo '[]' > "$WORK/oc_dispatch.json"
  echo '[]' > "$WORK/oc_steps.json"
fi
if [ "$BOTS_ERR" = 1 ] && [ "$OC_STATUS" = ok ]; then
  OC_STATUS=partial; OC_MSG="a Factory Lead bot.json could not be read"
fi
write_status "$OC_STATUS" "$OC_MSG" "$WORK/oc_status.json"

# 4. Claude Code files source.
CL_STATUS=ok
CL_MSG=""
: > "$WORK/cl_raw.jsonl"
: > "$WORK/cl_dispatch.jsonl"
: > "$WORK/cl_steps.jsonl"
: > "$WORK/cl_leads_raw.jsonl"
if [ ! -e "$CLAUDE_DIR" ] && [ ! -L "$CLAUDE_DIR" ]; then
  CL_STATUS=missing; CL_MSG="claude projects folder is missing"
elif [ ! -d "$CLAUDE_DIR" ] || [ ! -r "$CLAUDE_DIR" ] || [ ! -x "$CLAUDE_DIR" ]; then
  CL_STATUS=unreadable; CL_MSG="claude projects folder is not readable"
fi
if [ "$BOTS_ERR" = 1 ] && [ "$CL_STATUS" = ok ]; then
  CL_STATUS=partial; CL_MSG="a Factory Lead bot.json could not be read"
fi

cat > "$WORK/claude_worker.jq" <<'JQ'
def ts_epoch:
  if type == "string" and length >= 19 then
    try ((.[0:19] + "Z") | fromdateiso8601) catch null
  else null end;
def user_text:
  ((.message // null) | if type == "object" then .content else null end) as $c |
  if ($c | type) == "string" then $c
  elif ($c | type) == "array" then
    ([$c[] | select(type == "object" and .type == "text") | (.text // "") |
      if type == "string" then . else "" end] | join(""))
  else "" end;
def tokens:
  ((.message.usage.input_tokens // 0) | if type == "number" then . else 0 end)
  + ((.message.usage.cache_read_input_tokens // 0) | if type == "number" then . else 0 end)
  + ((.message.usage.cache_creation_input_tokens // 0) | if type == "number" then . else 0 end);
fromjson? // empty |
select(type == "object") |
select((.isSidechain // false) != true and (.entrypoint // "") != "opencode") |
(input_filename | split("/") | last | sub("\\.jsonl$"; "")) as $session |
if .type == "user" then
  (user_text) as $t |
  select(($t[0:300] | contains("You are a dispatched worker"))) |
  {kind:"dispatch", session:$session, seq:input_line_number,
   dispatch: (([$t | match("--dispatch-id (ctx_[A-Za-z0-9_]+)")] | if length > 0 then .[0].captures[0].string else null end))}
elif .type == "assistant" then
  (tokens) as $tok |
  select($tok > 0) |
  {kind:"step", session:$session, seq:input_line_number,
   time: (.timestamp | ts_epoch), tokens:$tok,
   model: (if (.message.model | type) == "string" then .message.model else null end)}
else empty end
JQ

cat > "$WORK/claude_lead.jq" <<'JQ'
def ts_epoch:
  if type == "string" and length >= 19 then
    try ((.[0:19] + "Z") | fromdateiso8601) catch null
  else null end;
def tokens:
  ((.message.usage.input_tokens // 0) | if type == "number" then . else 0 end)
  + ((.message.usage.cache_read_input_tokens // 0) | if type == "number" then . else 0 end)
  + ((.message.usage.cache_creation_input_tokens // 0) | if type == "number" then . else 0 end);
fromjson? // empty |
select(type == "object") |
select((.isSidechain // false) != true and (.entrypoint // "") != "opencode") |
select(.type == "assistant") |
(tokens) as $tok |
select($tok > 0) |
(input_filename | split("/") | last | sub("\\.jsonl$"; "")) as $session |
{bot:$bot, session:$session, seq:input_line_number,
 time: (.timestamp | ts_epoch), tokens:$tok,
 model: (if (.message.model | type) == "string" then .message.model else null end)}
JQ

REF=""
if [ "$CL_STATUS" = ok ] || [ "$CL_STATUS" = partial ]; then
  if [ -z "$DISPATCH" ]; then
    REF="$WORK/cutoff.ref"
    if touch_stamp=$(date -u -r "$((CUTOFF - 1))" +%Y%m%d%H%M.%S 2>/dev/null || date -u -d "@$((CUTOFF - 1))" +%Y%m%d%H%M.%S 2>/dev/null); then
      TZ=UTC0 touch -t "$touch_stamp" "$REF" 2>/dev/null || REF=""
    else
      REF=""
    fi
  fi
fi

if [ "$CL_STATUS" = ok ] || [ "$CL_STATUS" = partial ]; then
  # Worker files that mention one of the target Claude dispatch ids.
  jq -r '.[] | select(.source == "claude") | .dispatch' "$WORK/workers_in.json" > "$WORK/claude_ids.txt" 2>/dev/null || jq_failed
  if [ -s "$WORK/claude_ids.txt" ]; then
    sed 's/^/--dispatch-id /' "$WORK/claude_ids.txt" > "$WORK/claude_pat.txt" || { echo "context-size: cannot write a temporary file" >&2; exit 2; }
    : > "$WORK/cl_candidates.txt"
    : > "$WORK/cl_find.err"
    : > "$WORK/cl_grep.err"
    if [ -n "$REF" ]; then
      find "$CLAUDE_DIR" -maxdepth 2 -type f -name '*.jsonl' -newer "$REF" -print0 2>"$WORK/cl_find.err"
    else
      find "$CLAUDE_DIR" -maxdepth 2 -type f -name '*.jsonl' -print0 2>"$WORK/cl_find.err"
    fi | LC_ALL=C xargs -0 grep -F -l -f "$WORK/claude_pat.txt" -- 2>"$WORK/cl_grep.err" | grep -v '/subagents/' > "$WORK/cl_candidates.txt"
    if [ -s "$WORK/cl_find.err" ] || [ -s "$WORK/cl_grep.err" ]; then
      CL_STATUS=partial; CL_MSG="some claude files could not be read"
    fi
    if [ -s "$WORK/cl_candidates.txt" ]; then
      while IFS= read -r cf; do
        [ -n "$cf" ] || continue
        : > "$WORK/cl_jq.err"
        if ! jq -R -c -f "$WORK/claude_worker.jq" -- "$cf" >> "$WORK/cl_raw.jsonl" 2>"$WORK/cl_jq.err" || [ -s "$WORK/cl_jq.err" ]; then
          if [ ! -f "$cf" ] || [ ! -r "$cf" ]; then
            CL_STATUS=partial; CL_MSG="some claude files could not be read"
          else
            jq_failed
          fi
        fi
      done < "$WORK/cl_candidates.txt"
      jq -c 'select(.kind == "dispatch") | del(.kind)' "$WORK/cl_raw.jsonl" > "$WORK/cl_dispatch.jsonl" 2>/dev/null || jq_failed
      jq -c 'select(.kind == "step") | del(.kind)' "$WORK/cl_raw.jsonl" > "$WORK/cl_steps.jsonl" 2>/dev/null || jq_failed
    fi
  fi
fi

if [ "$CL_STATUS" = ok ] || [ "$CL_STATUS" = partial ]; then
  BOTS_COUNT=$(jq 'length' "$WORK/bots.json") || jq_failed
  if [ -z "$DISPATCH" ] && [ "$BOTS_COUNT" -gt 0 ]; then
    jq -r '.[] | [.bot, .project] | @tsv' "$WORK/bots.json" > "$WORK/bots.tsv" || jq_failed
    while IFS=$'\t' read -r bot project; do
      [ -n "$bot" ] || continue
      projdir="$CLAUDE_DIR/$project"
      if [ ! -e "$projdir" ] && [ ! -L "$projdir" ]; then
        continue
      fi
      if [ ! -d "$projdir" ] || [ ! -r "$projdir" ] || [ ! -x "$projdir" ]; then
        CL_STATUS=partial; CL_MSG="some claude files could not be read"
        continue
      fi
      : > "$WORK/cl_lead_find.err"
      : > "$WORK/cl_lead.err"
      : > "$WORK/cl_lead_files.bin"
      if [ -n "$REF" ]; then
        find "$projdir" -maxdepth 1 -type f -name '*.jsonl' -newer "$REF" -print0 > "$WORK/cl_lead_files.bin" 2>"$WORK/cl_lead_find.err"
      else
        find "$projdir" -maxdepth 1 -type f -name '*.jsonl' -print0 > "$WORK/cl_lead_files.bin" 2>"$WORK/cl_lead_find.err"
      fi
      if [ $? -ne 0 ] || [ -s "$WORK/cl_lead_find.err" ]; then
        CL_STATUS=partial; CL_MSG="some claude files could not be read"
      fi
      if [ -s "$WORK/cl_lead_files.bin" ]; then
        while IFS= read -r -d '' cf; do
          : > "$WORK/cl_lead.err"
          if ! jq -R -c --arg bot "$bot" -f "$WORK/claude_lead.jq" -- "$cf" >> "$WORK/cl_leads_raw.jsonl" 2>"$WORK/cl_lead.err" || [ -s "$WORK/cl_lead.err" ]; then
            if [ ! -f "$cf" ] || [ ! -r "$cf" ]; then
              CL_STATUS=partial; CL_MSG="some claude files could not be read"
            else
              jq_failed
            fi
          fi
        done < "$WORK/cl_lead_files.bin"
      fi
    done < "$WORK/bots.tsv"
  fi
fi
jq -s '.' "$WORK/cl_dispatch.jsonl" > "$WORK/cl_dispatch.json" || jq_failed
jq -s '.' "$WORK/cl_steps.jsonl" > "$WORK/cl_steps.json" || jq_failed
jq -s '.' "$WORK/cl_leads_raw.jsonl" > "$WORK/cl_leads.json" || jq_failed
write_status "$CL_STATUS" "$CL_MSG" "$WORK/cl_status.json"

# 5. Assemble the report in one jq pass.
cat > "$WORK/assemble.jq" <<'JQ'
def iso:
  if type == "number" then (. | floor | todateiso8601) else null end;
def owner_steps($dispatches; $steps):
  ($dispatches | group_by(.session) | map({key: .[0].session, value: .}) | from_entries) as $dmap |
  $steps | map(
    . as $st |
    (($dmap[$st.session] // []) | map(select(.seq < $st.seq)) | max_by(.seq)) as $o |
    $st + {owner: (if $o == null then null else $o.dispatch end)}
  );
def measure_dispatch($id; $owned; $limit):
  ($owned | map(select(.owner == $id))) as $rows |
  if ($rows | map(select(.valid == false)) | length) > 0 then
    {ok: false, reason: "source-unreadable"}
  else
    ($rows | group_by(.session) |
      map(
        sort_by(.seq) as $ss |
        ($ss | last) as $last |
        {session: .[0].session, tokens: $last.tokens,
         peak: ($ss | map(.tokens) | max),
         time: (if ($last.time | type) == "number" then $last.time else -1 end)}
      ) | max_by(.time)
    ) as $best |
    if $best == null then {ok: false, reason: "no-step"}
    else {ok: true, tokens: $best.tokens, peak: $best.peak,
          at: ($best.time | iso), over: ($best.tokens >= $limit)}
    end
  end;
def worker_row($w; $dispatches; $owned; $status; $limit):
  def unmeasured($reason):
    {dispatch: $w.dispatch, issue: $w.issue, stage: $w.stage, model: $w.model, source: $w.source,
     tokens: null, peak: null, at: null, over: null, reason: $reason};
  if ($status.status == "missing" or $status.status == "unreadable") then
    unmeasured("source-unreadable")
  elif ([$dispatches[] | select(.dispatch == $w.dispatch)] | length) == 0 then
    if $status.status == "partial" then unmeasured("source-unreadable") else unmeasured("no-session") end
  else
    measure_dispatch($w.dispatch; $owned; $limit) as $m |
    if $m.ok then
      {dispatch: $w.dispatch, issue: $w.issue, stage: $w.stage, model: $w.model, source: $w.source,
       tokens: $m.tokens, peak: $m.peak, at: $m.at, over: $m.over, reason: null}
    elif $status.status == "partial" then
      unmeasured("source-unreadable")
    else
      unmeasured($m.reason)
    end
  end;
def lead_rows($steps; $source; $limit):
  $steps | group_by([.bot, .session]) |
  map(
    sort_by(.seq) as $ss |
    if ($ss | map(select(.valid == false)) | length) > 0 then
      {bot: .[0].bot, session: .[0].session, model: null, source: $source,
       tokens: null, peak: null, at: null, over: null, reason: "source-unreadable"}
    else
      ($ss | last) as $last |
      {bot: .[0].bot, session: .[0].session, model: $last.model, source: $source,
       tokens: $last.tokens, peak: ($ss | map(.tokens) | max),
       at: ($last.time | iso), over: ($last.tokens >= $limit), reason: null}
    end
  );

($oc[0]) as $oc_state |
($cl[0]) as $cl_state |
($workers[0]) as $win |
($oc_dispatch[0]) as $oc_dispatches |
($oc_steps[0] | map(select(.valid == false or ((.tokens | type) == "number" and .tokens > 0)))) as $oc_steps_norm |
($cl_dispatch[0]) as $cl_dispatches |
($cl_steps[0] | map(select((.tokens | type) == "number" and .tokens > 0))) as $cl_steps_norm |
($cl_leads[0] | map(select((.tokens | type) == "number" and .tokens > 0))) as $cl_lead_steps |
($bots[0] | map({key: .dir, value: .bot}) | from_entries) as $lead_bots |
(owner_steps($oc_dispatches; $oc_steps_norm)) as $oc_owned |
(owner_steps($cl_dispatches; $cl_steps_norm)) as $cl_owned |
($win | map(
  if .source == "opencode" then worker_row(.; $oc_dispatches; $oc_owned; $oc_state; $limit)
  else worker_row(.; $cl_dispatches; $cl_owned; $cl_state; $limit) end
)) as $worker_rows |
($oc_steps_norm |
  map(. as $st | {bot: ($lead_bots[$st.dir] // null)} + $st) |
  map(select(.bot != null and .time != null and .time >= $cutoff))
) as $oc_lead_steps |
($cl_lead_steps | map(select(.time != null and .time >= $cutoff))) as $cl_lead_window |
((lead_rows($oc_lead_steps; "opencode"; $limit)) + (lead_rows($cl_lead_window; "claude"; $limit)) | sort_by(.bot, .session)) as $lead_rows |
{
  limit: $limit,
  limitSource: $limit_source,
  days: $days,
  complete: ($oc_state.status == "ok" and $cl_state.status == "ok"),
  sources: [
    {name: "opencode", status: $oc_state.status, message: $oc_state.message},
    {name: "claude", status: $cl_state.status, message: $cl_state.message}
  ],
  workers: $worker_rows,
  leads: $lead_rows
}
JQ

if ! jq -n \
  --argjson limit "$LIMIT" --arg limit_source "$LIMIT_SOURCE" \
  --argjson days "$DAYS_JSON" --argjson cutoff "$CUTOFF" \
  --slurpfile oc "$WORK/oc_status.json" \
  --slurpfile cl "$WORK/cl_status.json" \
  --slurpfile workers "$WORK/workers_in.json" \
  --slurpfile oc_dispatch "$WORK/oc_dispatch.json" \
  --slurpfile oc_steps "$WORK/oc_steps.json" \
  --slurpfile cl_dispatch "$WORK/cl_dispatch.json" \
  --slurpfile cl_steps "$WORK/cl_steps.json" \
  --slurpfile cl_leads "$WORK/cl_leads.json" \
  --slurpfile bots "$WORK/bots.json" \
  -f "$WORK/assemble.jq" > "$WORK/report.json" 2>"$WORK/assemble.err"; then
  echo "context-size: jq failed" >&2
  exit 2
fi

if [ "$JSON" = 1 ]; then
  jq . "$WORK/report.json" || { echo "context-size: jq failed" >&2; exit 2; }
  exit 0
fi

jq -r '
  "Context size limit: \(.limit) (\(if .limitSource == "policy" then "from policy" else "default" end))",
  ("Workers: " + ((.workers | map(select(.reason == null)) | length) | tostring) + " measured, "
    + ((.workers | map(select(.over == true)) | length) | tostring) + " at or over the limit, "
    + ((.workers | map(select(.reason != null)) | length) | tostring) + " not measured"),
  (.workers | map(select(.over == true)) | sort_by(.tokens) | reverse | .[] |
    "  \(.dispatch) \(.issue // "-") \(.stage // "-") \(.source) latest \(.tokens) peak \(.peak) at \(.at)"),
  ("Lead chats: " + ((.leads | map(select(.tokens != null)) | length) | tostring) + " measured, "
    + ((.leads | map(select(.over == true)) | length) | tostring) + " at or over the limit, "
    + ((.leads | map(select(.tokens == null)) | length) | tostring) + " not measured"),
  (.leads | map(select(.over == true)) | sort_by(.tokens) | reverse | .[] |
    "  \(.bot) \(.session) \(.source) latest \(.tokens) peak \(.peak) at \(.at)"),
  (.sources[] | select(.status != "ok") |
    "Source \(.name): \(.status)\(if .message != null then " (\(.message))" else "" end)")
' "$WORK/report.json" || { echo "context-size: jq failed" >&2; exit 2; }
