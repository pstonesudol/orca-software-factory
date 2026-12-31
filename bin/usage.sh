#!/bin/bash
# usage.sh [--days N] [--json]
# Reads token usage from Claude Code session records and the OpenCode database (both read only)
# and prints one JSON document of tokens and estimated list-price cost per merged pull request,
# by stage and model.
# It matches usage to worker starts by dispatch id, keeps Factory Lead usage as coordination
# and reports usage that cannot be matched to a stage as unmatched.
# Prices come from the dated table below; models without a price stay unpriced and are reported
# separately, never counted as zero. The cost is an estimate at list price that may differ from the
# real bill.
# Overrides: FACTORY_USAGE_CLAUDE_DIR, FACTORY_USAGE_OPENCODE_DB, FACTORY_USAGE_LEAD_RE,
# FACTORY_LOG and FACTORY_SF. Writes only to a temporary directory removed on exit.
# Bash 3.2 safe, uses only jq, sqlite3 and standard tools. No network calls.
set -uo pipefail

# Dated list-price table in USD per million tokens. Update rates, checked date and sources together.
PRICE_TABLE='{"checked":"2026-12-29","currency":"USD","unit":"per million tokens","sources":["https://platform.claude.com/docs/en/about-claude/pricing","https://models.dev"],"models":{"claude-opus-5-6":{"provider":"any","input":4,"cache_write_5m":5,"cache_write_1h":8,"cache_read":0.20,"output":20},"claude-opus-5":{"provider":"any","input":5,"cache_write_5m":6.25,"cache_write_1h":10,"cache_read":0.50,"output":25},"claude-sonnet-5-6":{"provider":"any","input":2,"cache_write_5m":2.50,"cache_write_1h":4,"cache_read":0.10,"output":10},"claude-sonnet-5":{"provider":"any","input":2,"cache_write_5m":2.50,"cache_write_1h":4,"cache_read":0.20,"output":10},"deepseek-v4.1-flash":{"provider":"opencode-go","input":0.15,"cache_write_5m":null,"cache_write_1h":null,"cache_read":0.003,"output":0.60}}}'

SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
CLAUDE_DIR="${FACTORY_USAGE_CLAUDE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
OPENCODE_DB="${FACTORY_USAGE_OPENCODE_DB:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db}"
LEAD_RE="${FACTORY_USAGE_LEAD_RE:-^factory-lead(-[0-9]+)?$}"
DAYS=7

while [ $# -gt 0 ]; do
  case "$1" in
    --days)
      [ $# -ge 2 ] || { echo "usage: --days needs a number" >&2; exit 2; }
      DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#--days=}"; shift;;
    --json) shift;;
    -h|--help) echo "usage: usage.sh [--days N] [--json]"; exit 0;;
    *) echo "usage: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*) echo "usage: --days must be a positive integer" >&2; exit 2;;
esac
DAYS=$((10#$DAYS))
if [ "$DAYS" -le 0 ]; then
  echo "usage: --days must be a positive integer" >&2
  exit 2
fi

command -v jq >/dev/null 2>&1 || { echo "usage: jq not found" >&2; exit 2; }

CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)
NOW_EPOCH=$(date -u +%s) || { echo "usage: date failed" >&2; exit 2; }
CUTOFF_EPOCH=$((NOW_EPOCH - DAYS * 86400))
EXTRA_EPOCH=$((CUTOFF_EPOCH - 86400))
CUTOFF_MS=$((CUTOFF_EPOCH * 1000))
EXTRA_MS=$((EXTRA_EPOCH * 1000))

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ofs-usage.XXXXXX") || { echo "usage: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT

jq_fail() { echo "usage: jq failed" >&2; exit 2; }

# Shared jq definitions for timestamps and model objects.
TS_JQ='
def tsms:
  if type != "string" then null
  else
    (try (capture("^(?<b>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.(?<f>[0-9]+))?Z$")) catch null)
    | if . == null then null
      else (((.b + "Z") | fromdateiso8601) * 1000 + (((.f // "0") + "000")[0:3] | tonumber))
      end
  end;
def model_id_of:
  if type == "object" then (.id // .modelID // null)
  elif type == "string" then
    . as $raw
    | if $raw == "" then null
      else (try ($raw | fromjson | if type == "object" then (.id // .modelID // null) else . end) catch $raw)
      end
  else null end;
def provider_of:
  if type == "object" then (.providerID // .provider // null)
  elif type == "string" then (try (fromjson | if type == "object" then (.providerID // .provider // null) else null end) catch null)
  else null end;
def num:
  if type == "number" then .
  elif type == "string" then (tonumber? // 0)
  else 0 end;
def bot_name:
  ((. // "") | [try (capture("(?:^|/)\\.orca/bots/(?<n>[^/]+)(?:/|$)").n) catch empty] | .[0] // null);
def place_of:
  (bot_name) as $b
  | if $b != null then "bot:" + $b
    elif ((. // "") | test("(^|/)workspaces?/")) then "workspace"
    else "other" end;
'

CLAUDE_STATUS=ok
CLAUDE_MSG=""
: > "$TMP/claude-all.jsonl"
: > "$TMP/claude-dedup.jsonl"

if [ ! -d "$CLAUDE_DIR" ]; then
  CLAUDE_STATUS=missing
  CLAUDE_MSG="Claude folder not found"
elif [ ! -r "$CLAUDE_DIR" ]; then
  CLAUDE_STATUS=unreadable
  CLAUDE_MSG="Claude folder unreadable"
else
  find "$CLAUDE_DIR/" -name '*.jsonl' -mtime -"$((DAYS + 1))" -print0 > "$TMP/claude-files" 2>/dev/null
  find_rc=$?
  if [ "$find_rc" != 0 ]; then
    CLAUDE_STATUS=partial
    CLAUDE_MSG="could not read every Claude file"
  fi
  : > "$TMP/claude-readable"
  unreadable_count=0
  while IFS= read -r -d '' f; do
    if [ -f "$f" ] && [ -r "$f" ]; then
      printf '%s\0' "$f" >> "$TMP/claude-readable"
    else
      unreadable_count=$((unreadable_count + 1))
    fi
  done < "$TMP/claude-files"
  if [ "$unreadable_count" -gt 0 ]; then
    CLAUDE_STATUS=partial
    if [ "$unreadable_count" = 1 ]; then
      CLAUDE_MSG="1 unreadable Claude file"
    else
      CLAUDE_MSG="$unreadable_count unreadable Claude files"
    fi
  fi

  : > "$TMP/claude-cat-failed"
  if [ -s "$TMP/claude-readable" ]; then
    while IFS= read -r -d '' f; do
      if ! cat "$f"; then
        printf 'x' >> "$TMP/claude-cat-failed"
      fi
      printf '\n'
    done < "$TMP/claude-readable" | jq -R -c --argjson extra_ms "$EXTRA_MS" "$TS_JQ"'
      select(type == "string")
      | select(contains("\"type\"") and (contains("\"assistant\"") or contains("\"user\"")))
      | (fromjson? // empty)
      | select(type == "object")
      | if .type == "assistant" and (.message.usage? | type) == "object" then
          {
            kind:"usage",
            session:(.sessionId // ""),
            ts:(if (((.timestamp // "") | type) == "string") then ((.timestamp // "") | tsms) else null end),
            mid:(.message.id // null),
            model:(.message.model // "unknown"),
            cwd:(.cwd // ""),
            input:((.message.usage.input_tokens // 0) | num),
            cache_write:((.message.usage.cache_creation_input_tokens // 0) | num),
            cache_write_5m:(if ((.message.usage.cache_creation? | type) == "object") then ((.message.usage.cache_creation.ephemeral_5m_input_tokens // 0) | num) else 0 end),
            cache_write_1h:(if ((.message.usage.cache_creation? | type) == "object") then ((.message.usage.cache_creation.ephemeral_1h_input_tokens // 0) | num) else 0 end),
            cache_read:((.message.usage.cache_read_input_tokens // 0) | num),
            output:((.message.usage.output_tokens // 0) | num)
          }
          | select(.ts != null and .ts >= $extra_ms)
        elif .type == "user" then
          (if (.message.content | type) == "string" then .message.content
           elif (.message.content | type) == "array" then
             ([.message.content[]? | select(type == "object" and .type == "text") | (.text // "")] | join("\n"))
           else "" end) as $text
          | select(($text[0:300] | contains("You are a dispatched worker")))
          | select($text | test("--dispatch-id ctx_"))
          | {
              kind:"dispatch",
              session:(.sessionId // ""),
              ts:(if (((.timestamp // "") | type) == "string") then ((.timestamp // "") | tsms) else null end),
              dispatch:($text | capture("--dispatch-id (?<d>ctx_[A-Za-z0-9]+)").d)
            }
          | select(.ts != null)
        else empty end
    ' > "$TMP/claude-all.jsonl" || jq_fail
  fi
  if [ -s "$TMP/claude-cat-failed" ]; then
    CLAUDE_STATUS=partial
    CLAUDE_MSG="could not read every Claude file"
  fi

  # A subagent file can be recent while its parent session file is older than the
  # usage window. Load dispatch markers from those parent files for the sessions
  # seen in the window so the recent records keep their dispatch.
  jq -r 'select(.session != null and .session != "") | .session' "$TMP/claude-all.jsonl" \
    | sort -u > "$TMP/claude-window-sessions" || jq_fail
  : > "$TMP/claude-old-parents"
  if [ -s "$TMP/claude-window-sessions" ]; then
    find "$CLAUDE_DIR/" -name '*.jsonl' -mtime +"$DAYS" -print0 > "$TMP/claude-old-files" 2>/dev/null
    old_find_rc=$?
    if [ "$old_find_rc" != 0 ]; then
      CLAUDE_STATUS=partial
      CLAUDE_MSG="could not read every Claude file"
    fi
    while IFS= read -r -d '' f; do
      b="${f##*/}"
      sid="${b%.jsonl}"
      if grep -Fxq -e "$sid" "$TMP/claude-window-sessions"; then
        if [ -f "$f" ] && [ -r "$f" ]; then
          printf '%s\0' "$f" >> "$TMP/claude-old-parents"
        else
          CLAUDE_STATUS=partial
          CLAUDE_MSG="could not read every Claude file"
        fi
      fi
    done < "$TMP/claude-old-files"
  fi
  if [ -s "$TMP/claude-old-parents" ]; then
    while IFS= read -r -d '' f; do
      if ! cat "$f"; then
        printf 'x' >> "$TMP/claude-cat-failed"
      fi
      printf '\n'
    done < "$TMP/claude-old-parents" | jq -R -c "$TS_JQ"'
      select(type == "string")
      | select(contains("\"type\"") and contains("\"user\""))
      | (fromjson? // empty)
      | select(type == "object" and .type == "user")
      | (if (.message.content | type) == "string" then .message.content
         elif (.message.content | type) == "array" then
           ([.message.content[]? | select(type == "object" and .type == "text") | (.text // "")] | join("\n"))
         else "" end) as $text
      | select(($text[0:300] | contains("You are a dispatched worker")))
      | select($text | test("--dispatch-id ctx_"))
      | {
          kind:"dispatch",
          session:(.sessionId // ""),
          ts:(if (((.timestamp // "") | type) == "string") then ((.timestamp // "") | tsms) else null end),
          dispatch:($text | capture("--dispatch-id (?<d>ctx_[A-Za-z0-9]+)").d)
        }
      | select(.ts != null)
    ' >> "$TMP/claude-all.jsonl" || jq_fail
    if [ -s "$TMP/claude-cat-failed" ]; then
      CLAUDE_STATUS=partial
      CLAUDE_MSG="could not read every Claude file"
    fi
  fi

  jq -c -s "$TS_JQ"'
    . as $all
    | ([$all[] | select(.kind == "dispatch")] | group_by(.session)
       | map({key: .[0].session, value: (sort_by(.ts) | map({ts:.ts, id:.dispatch}))})
       | from_entries) as $dmap
    | ([$all[] | select(.kind == "usage")]
       | map(. as $u | . + {
           dispatch: (([ ($dmap[$u.session] // [])[] | select(.ts <= $u.ts) ] | last | .id) // null)
         })) as $mapped
    | ($mapped
       | group_by(.mid // ("row:" + .session + ":" + ((.ts // 0) | tostring)))
       | map(
           . as $copies
           | ([$copies[].dispatch | select(. != null)] | unique) as $ds
           | ($copies | sort_by(.output) | last) as $keep
           | $keep
           | del(.kind, .mid)
           | . + {
               dispatch: (if ($ds | length) == 1 then $ds[0] elif ($ds | length) > 1 then null else null end),
               dispatch_ambiguous: (($ds | length) > 1)
             }
         ))[]' "$TMP/claude-all.jsonl" > "$TMP/claude-dedup.jsonl" || jq_fail
fi

OC_STATUS=ok
OC_MSG=""
: > "$TMP/db-usage.jsonl"
if ! command -v sqlite3 >/dev/null 2>&1; then
  OC_STATUS=unreadable
  OC_MSG="sqlite3 not available"
elif [ ! -f "$OPENCODE_DB" ]; then
  OC_STATUS=missing
  OC_MSG="OpenCode database not found"
elif [ ! -r "$OPENCODE_DB" ]; then
  OC_STATUS=unreadable
  OC_MSG="OpenCode database unreadable"
else
  run_sql() { # SQL OUT
    sqlite3 -readonly -json -cmd '.timeout 5000' "$OPENCODE_DB" "$1" > "$2" 2>"$TMP/oc-err"
  }
  # Older OpenCode schemas have no model column on session_v2, and models live in message data.
  SESSION_SQL="SELECT id, parent_id, directory FROM session_v2;"
  if sqlite3 -readonly -cmd '.timeout 5000' "$OPENCODE_DB" "SELECT model FROM session_v2 LIMIT 0;" >/dev/null 2>&1; then
    SESSION_SQL="SELECT id, parent_id, directory, model FROM session_v2;"
  fi
  : > "$TMP/oc-dispatch.jsonl"
  if ! run_sql "$SESSION_SQL" "$TMP/oc-sessions.raw" \
     || ! run_sql "SELECT session_id, type, time_created, data FROM session_message WHERE type IN ('assistant', 'compaction') AND time_created >= $EXTRA_MS AND json_type(data, '\$.tokens') = 'object';" "$TMP/oc-rows.raw" \
     || ! sqlite3 -readonly -json -cmd '.timeout 5000' "$OPENCODE_DB" "SELECT session_id, time_created, json_extract(data, '\$.text') AS text FROM session_message WHERE type = 'user' AND data LIKE '%You are a dispatched worker%';" 2>"$TMP/oc-err" \
        | jq -c "$TS_JQ"'
            .[]
            | select(((.text // "")[0:300]) | contains("You are a dispatched worker"))
            | select((.text // "") | test("--dispatch-id ctx_"))
            | {session:.session_id, ts:(.time_created | num), dispatch:(.text | capture("--dispatch-id (?<d>ctx_[A-Za-z0-9]+)").d)}
          ' > "$TMP/oc-dispatch.jsonl"; then
    OC_STATUS=unreadable
    OC_MSG="OpenCode database unreadable"
  else
    jq -c -n --slurpfile s "$TMP/oc-sessions.raw" --slurpfile r "$TMP/oc-rows.raw" --slurpfile u "$TMP/oc-dispatch.jsonl" "$TS_JQ"'
      def root_of($id; $smap; $depth):
        if $depth > 20 then $id
        elif ($id // "") == "" then $id
        elif ($smap[$id] // null) == null then $id
        elif (($smap[$id].parent // "") == "") then $id
        elif $smap[$id].parent == $id then $id
        else root_of($smap[$id].parent; $smap; ($depth + 1)) end;
      def dispatch_of($id; $smap; $dmap; $ts; $depth):
        if $depth > 20 or ($id // "") == "" then null
        else
          (([ ($dmap[$id] // [])[] | select(.ts <= $ts) ] | last | .id) // null) as $own
          | if $own != null then $own
            elif ($smap[$id] // null) == null then null
            elif (($smap[$id].parent // "") == "") then null
            elif $smap[$id].parent == $id then null
            else dispatch_of($smap[$id].parent; $smap; $dmap; $ts; ($depth + 1)) end
        end;
      ($s[0] // []) as $sessions
      | ($r[0] // []) as $rows
      | ($u // []) as $dispatches
      | ($sessions | map({key:.id, value:{parent:(.parent_id // null), dir:(.directory // ""), model:(.model // null)}}) | from_entries) as $smap
      | ($dispatches
         | group_by(.session)
         | map({key: .[0].session, value: (sort_by(.ts) | map({ts:.ts, id:.dispatch}))})
         | from_entries) as $dmap
      | $rows[]
      | (.data | fromjson? // null) as $d
      | select($d != null and ($d.tokens | type) == "object")
      | . as $row
      | ($row.session_id // "") as $sid
      | (root_of($sid; $smap; 0)) as $root
      | (($smap[$sid].model // null)) as $smodel
      | ($d.model // $smodel // null) as $model
      | ($d.tokens) as $tok
      | {
          source:"opencode",
          provider: ($model | provider_of),
          session: $sid,
          ts: ($row.time_created | num),
          model: (($model | model_id_of) // "unknown"),
          cwd: ($smap[$sid].dir // $smap[$root].dir // ""),
          input: (($tok.input // 0) | num),
          cache_write: (($tok.cache.write // 0) | num),
          cache_write_5m: 0,
          cache_write_1h: 0,
          cache_read: (($tok.cache.read // 0) | num),
          output: ((($tok.output // 0) | num) + (($tok.reasoning // 0) | num)),
          dispatch: dispatch_of($sid; $smap; $dmap; ($row.time_created | num); 0)
        }
    ' > "$TMP/db-usage.jsonl" || jq_fail
  fi
fi

# Process the factory log: all worker starts for dispatch matching, merged lines in the window.
{ if [ -f "$LOG" ]; then cat "$LOG"; fi; } | jq -R -n -c --arg cutoff "$CUTOFF" '
  [inputs | fromjson? // empty | select(type == "object")] as $all
  | {
      starts: [$all[] | select(.event == "worker_start" and ((.dispatch // "") | type) == "string" and (.dispatch // "") != "")
        | {dispatch:.dispatch, issue:(.issue // null), stage:(.stage // null)}],
      merged: [$all[] | select(.event == "merged" and .issue != null and ((.time // "") | type) == "string" and .time >= $cutoff)
        | {issue:.issue, pr:(.pr // null)}]
    }
' > "$TMP/log.json" || jq_fail

jq -n -c "$TS_JQ"'
  def total_of: (.fresh_input // 0) + (.cache_write // 0) + (.cache_read // 0) + (.output // 0);
  def price_key:
    if . == null then ""
    else (tostring | split("/") | last | sub("-[0-9]{8}$"; "")) end;
  def price_of($model; $provider; $prices):
    ($prices.models[($model | price_key)] // null) as $p
    | if $p == null then null
      elif ($p.provider == "any" or $p.provider == $provider) then $p
      else null end;
  def unpriced_reason($model):
    ($model | price_key) as $k
    | if ($k | test("^claude-haiku-5[-.]5$")) then
        "no rate or source was supplied; prompts over 100,000 tokens cost more, so it must be priced per request"
      elif ($k == "opus" or $k == "sonnet" or $k == "haiku") then "model alias without a version"
      else "not in the price table" end;
  def row_cost($prices):
    . as $r
    | price_of($r.model; $r.provider; $prices) as $p
    | ($r.cache_write_5m // 0) as $w5r
    | ($r.cache_write_1h // 0) as $w1r
    | ($r.cache_write // 0) as $cw
    | (if ($w5r + $w1r) > $cw then {w5:0, w1:0, unknown:$cw}
       else {w5:$w5r, w1:$w1r, unknown:($cw - $w5r - $w1r)} end) as $split
    | if $p == null then
        {usd:null,
         unpriced_tokens:(($r.input // 0) + $cw + ($r.cache_read // 0) + ($r.output // 0)),
         assumed_cache_write_tokens:0}
      else
        ($p.cache_write_5m // $p.input) as $r5
        | ($p.cache_write_1h // $p.input) as $r1
        | (((($r.input // 0) * $p.input)
            + ($split.w5 * $r5)
            + ($split.w1 * $r1)
            + ($split.unknown * $p.input)
            + (($r.cache_read // 0) * $p.cache_read)
            + (($r.output // 0) * $p.output)) / 1000000) as $usd
        | {usd:$usd,
           unpriced_tokens:0,
           assumed_cache_write_tokens:($split.unknown
             + (if $p.cache_write_5m == null then $split.w5 else 0 end)
             + (if $p.cache_write_1h == null then $split.w1 else 0 end))}
      end;
  def cost_sum($arr):
    if ($arr | length) == 0 then {usd:0, unpriced_tokens:0, assumed_cache_write_tokens:0}
    else
      ($arr | map(select(.usd != null))) as $priced
      | {usd:(if ($priced | length) == 0 then null else ($priced | map(.usd) | add) end),
         unpriced_tokens:($arr | map(.unpriced_tokens) | add // 0),
         assumed_cache_write_tokens:($arr | map(.assumed_cache_write_tokens) | add // 0)}
    end;
  def r6: if . == null then null else ((. * 1000000 | round) / 1000000) end;
  def round_cost: {usd:(.usd | r6), unpriced_tokens:.unpriced_tokens, assumed_cache_write_tokens:.assumed_cache_write_tokens};
  def per_cost($c; $n):
    {usd:(if $c.usd == null then null else (($c.usd / $n) | r6) end),
     unpriced_tokens:(($c.unpriced_tokens / $n) | r6),
     assumed_cache_write_tokens:(($c.assumed_cache_write_tokens / $n) | r6)};
  def tok_sum($arr):
    {
      fresh_input: ($arr | map(.fresh_input) | add // 0),
      cache_write: ($arr | map(.cache_write) | add // 0),
      cache_read: ($arr | map(.cache_read) | add // 0),
      output: ($arr | map(.output) | add // 0),
      total: ($arr | map(.total) | add // 0)
    };
  def avg($obj; $n):
    {
      fresh_input: ((($obj.fresh_input / $n) * 100 | round) / 100),
      cache_write: ((($obj.cache_write / $n) * 100 | round) / 100),
      cache_read: ((($obj.cache_read / $n) * 100 | round) / 100),
      output: ((($obj.output / $n) * 100 | round) / 100),
      total: ((($obj.total / $n) * 100 | round) / 100)
    };
  def nonzero: ((.input + .cache_write + .cache_read + .output) > 0);
  def merge_pair($c; $r):
    if $c.dispatch_ambiguous then {dispatch:null, dispatch_ambiguous:true}
    elif $c.dispatch == null and $r.dispatch == null then {dispatch:null, dispatch_ambiguous:false}
    elif $c.dispatch == null then {dispatch:$r.dispatch, dispatch_ambiguous:false}
    elif $r.dispatch == null then {dispatch:$c.dispatch, dispatch_ambiguous:false}
    elif $c.dispatch == $r.dispatch then {dispatch:$c.dispatch, dispatch_ambiguous:false}
    else {dispatch:null, dispatch_ambiguous:true} end;
  def model_leaf: if . == null then "" else (tostring | split("/") | last) end;
  def model_compatible($a; $b):
    ($a | model_leaf) as $x
    | ($b | model_leaf) as $y
    | ($x == "" or $y == "" or $x == "unknown" or $y == "unknown"
       or $x == $y or ($x | contains($y)) or ($y | contains($x)));
  def ts_gap($a; $b):
    (($a // 0) - ($b // 0)) | if . < 0 then -. else . end;
  ($claude // []) as $claude_in
  | ($DB // []) as $db_in
  | ($log[0] // {starts:[], merged:[]}) as $logdoc
  | (reduce $logdoc.starts[] as $s ({};
      if .[$s.dispatch] == null then .[$s.dispatch] = {stage:$s.stage, issue:$s.issue, ambiguous:false}
      elif .[$s.dispatch].stage != $s.stage then .[$s.dispatch].ambiguous = true
      elif (.[$s.dispatch].issue == null and $s.issue != null) then .[$s.dispatch].issue = $s.issue
      else . end)) as $dmap
  | ($logdoc.merged | group_by(.issue)
     | map({key: .[0].issue, value: (map(.pr) | map(select(. != null)) | unique)})
     | from_entries) as $merged_map
  | ($merged_map | map(length) | add // 0) as $merged_prs
  | ([$claude_in[] | select(nonzero) | . + {used:false}]) as $claude0
  | ([$db_in[] | select(nonzero)]) as $dbnz
  | ([$dbnz[] | select(.provider == "claude-agent")] | sort_by(.ts)) as $db_claude
  | ([$dbnz[] | select(.provider != "claude-agent")]) as $db_other
  | ([$claude0 | to_entries[]
      | {key: ((.value.input | tostring) + ":" + (.value.cache_write | tostring) + ":" + (.value.cache_read | tostring)), value: .key}]
     | group_by(.key)
     | map({key: .[0].key, value: (map(.value) | sort)})
     | from_entries) as $index0
  | ([ $db_claude
       | group_by(((.input | tostring) + ":" + (.cache_write | tostring) + ":" + (.cache_read | tostring)))
       | .[]
       | . as $rows
       | ((($rows[0].input | tostring) + ":" + ($rows[0].cache_write | tostring) + ":" + ($rows[0].cache_read | tostring))) as $key
       | (reduce $rows[] as $row (
           {cands: ($index0[$key] // []), pairs: [], unpaired: []};
           . as $st
           | ([ $st.cands[] as $i
                | $claude0[$i] as $c
                | (ts_gap($c.ts; $row.ts)) as $gap
                | (($c.dispatch != null) and ($row.dispatch != null) and ($c.dispatch == $row.dispatch)) as $same_dispatch
                | select(
                    (($c.dispatch == null) or ($row.dispatch == null) or ($c.dispatch == $row.dispatch))
                    and model_compatible($c.model; $row.model)
                    and ($same_dispatch or ($gap <= 300000))
                  )
                | {i:$i, same_dispatch:$same_dispatch, gap:$gap}
              ]
              | sort_by([(if .same_dispatch then 0 else 1 end), .gap, .i])
              | .[0] // null) as $best
           | ($best.i // null) as $idx
           | if $idx == null then
               .unpaired = (.unpaired + [$row])
             else
               .cands = ($st.cands - [$idx])
               | .pairs = (.pairs + [{i:$idx, patch: merge_pair($claude0[$idx]; $row)}])
             end
         ))
       | {pairs: .pairs, unpaired: .unpaired}
     ]) as $group_pairs
  | ([$group_pairs[].pairs[]]
     | map({key:(.i | tostring), value:.patch})
     | from_entries) as $patches
  | ([$claude0 | to_entries[]
      | ($patches[(.key | tostring)] // null) as $patch
      | if $patch == null then .value else (.value + $patch + {used:true}) end]) as $claude_paired
  | ([$group_pairs[].unpaired[]]) as $unpaired_all
  | ([$claude_paired[], $unpaired_all[], $db_other[]]
     | map(select(.ts != null and .ts >= $cutoff_ms))) as $window
  | ($window | map(. as $r
      | ($r.cwd // $r.dir // "") as $d
      | if ($r.dispatch_ambiguous // false) then
          $r + {group:"unmatched", stage:null, reason:"ambiguous", place:($d | place_of)}
        elif $r.dispatch != null and (($dmap[$r.dispatch] // null) == null) then
          $r + {group:"unmatched", stage:null, reason:"unknown-dispatch", place:($d | place_of)}
        elif $r.dispatch != null and $dmap[$r.dispatch].ambiguous then
          $r + {group:"unmatched", stage:null, reason:"ambiguous", place:($d | place_of)}
        elif $r.dispatch != null then
          ($dmap[$r.dispatch]) as $info
          | if ($info.issue != null and (($merged_map[$info.issue] // null) != null)) then
              $r + {group:"merged", stage:$info.stage, reason:null, place:null}
            else
              $r + {group:"not_merged", stage:$info.stage, reason:null, place:null}
            end
        elif (($d | bot_name) as $b | $b != null and ($b | test($lead_re))) then
          $r + {group:"coordination", stage:null, reason:null, place:null}
        else
          $r + {group:"unmatched", stage:null, reason:"no-dispatch", place:($d | place_of)}
        end
    )) as $classified
  | ($classified | map(. as $r
      | ($r | row_cost($prices)) as $rc
      | {
          group:$r.group, stage:$r.stage, model:($r.model // "unknown"),
          provider:($r.provider // null),
          reason:($r.reason // null), place:($r.place // null),
          issue:(if $r.dispatch != null and (($dmap[$r.dispatch] // null) != null) then $dmap[$r.dispatch].issue else null end),
          fresh_input:$r.input, cache_write:$r.cache_write, cache_read:$r.cache_read, output:$r.output,
          total:($r.input + $r.cache_write + $r.cache_read + $r.output),
          usd:$rc.usd, unpriced_tokens:$rc.unpriced_tokens,
          assumed_cache_write_tokens:$rc.assumed_cache_write_tokens
        })) as $flat
  | ($flat | group_by([.group, (.stage // ""), (.model // "")])
     | map(tok_sum(.) + {group:.[0].group, stage:.[0].stage, model:.[0].model,
                         cost:(cost_sum(.) | round_cost)})
     | sort_by([.group, (.stage // ""), .model])) as $rows
  | (($claude_status == "ok" or $claude_status == "partial") or ($oc_status == "ok" or $oc_status == "partial")) as $any_readable
  | ($any_readable
     | if $any_readable then tok_sum($flat) else null end) as $totals
  | (if $any_readable then {
       all: cost_sum($flat),
       merged: cost_sum($flat | map(select(.group == "merged"))),
       not_merged: cost_sum($flat | map(select(.group == "not_merged"))),
       coordination: cost_sum($flat | map(select(.group == "coordination"))),
       unmatched: cost_sum($flat | map(select(.group == "unmatched")))
     } else null end) as $ct
  | (if ($merged_prs > 0 and $ct != null) then {
       all: per_cost($ct.all; $merged_prs),
       merged: per_cost($ct.merged; $merged_prs),
       not_merged: per_cost($ct.not_merged; $merged_prs),
       coordination: per_cost($ct.coordination; $merged_prs),
       unmatched: per_cost($ct.unmatched; $merged_prs)
     } else null end) as $cpr
  | ($flat | map(select(.usd == null))
     | group_by([.model, (.provider // "")])
     | map({
         model: .[0].model,
         provider: .[0].provider,
         tokens: (map(.total) | add // 0),
         reason: unpriced_reason(.[0].model)
       })
     | sort_by([-(.tokens), .model, (.provider // "")])) as $unpriced
  | ($flat | map(select(.group == "merged" and .issue != null))
     | group_by(.issue)
     | map(. as $trows
         | (cost_sum($trows)) as $tc
         | {issue:$trows[0].issue,
            prs:($merged_map[$trows[0].issue] // []),
            usd:$tc.usd,
            unpriced_tokens:$tc.unpriced_tokens})
     | sort_by([
         (if .unpriced_tokens == 0 then 0 else 1 end),
         (if .unpriced_tokens == 0 then -(if .usd == null then 0 else .usd end)
          elif .usd == null then 1 else 0 end),
         (if (.unpriced_tokens > 0 and .usd != null) then -.usd else 0 end),
         .issue
       ])) as $ranked_tickets
  | ($ranked_tickets[0:10] | map(.usd |= r6)) as $top_tickets
  | (if ($ranked_tickets | length) > 10 then
       ($ranked_tickets[10:] | map(select(.unpriced_tokens > 0)) | length)
     else 0 end) as $unpriced_not_shown
  | {
      days:$days,
      cutoff:$cutoff,
      merged_prs:$merged_prs,
      sources:[
        {name:"claude", status:$claude_status, message:(if $claude_msg == "" then null else $claude_msg end)},
        {name:"opencode", status:$oc_status, message:(if $oc_msg == "" then null else $oc_msg end)}
      ],
      complete:(($claude_status == "ok") and ($oc_status == "ok")),
      totals:$totals,
      per_merged_pr:(if ($merged_prs == 0 or $totals == null) then null else
        {
          all: avg(tok_sum($flat); $merged_prs),
          merged: avg(tok_sum($flat | map(select(.group == "merged"))); $merged_prs),
          not_merged: avg(tok_sum($flat | map(select(.group == "not_merged"))); $merged_prs),
          coordination: avg(tok_sum($flat | map(select(.group == "coordination"))); $merged_prs),
          unmatched: avg(tok_sum($flat | map(select(.group == "unmatched"))); $merged_prs)
        } end),
      rows:$rows,
      unmatched:($flat | map(select(.group == "unmatched"))
        | group_by([.reason // "unmatched", .place // "other"])
        | map({
            reason: (.[0].reason // "unmatched"),
            place: (.[0].place // "other"),
            total: (map(.total) | add // 0)
          })
        | sort_by(.reason, .place)),
      cost:{
        estimate:true,
        prices:$prices,
        totals:(if $ct == null then null else {
          all:($ct.all | round_cost),
          merged:($ct.merged | round_cost),
          not_merged:($ct.not_merged | round_cost),
          coordination:($ct.coordination | round_cost),
          unmatched:($ct.unmatched | round_cost)
        } end),
        per_merged_pr:$cpr,
        unpriced:$unpriced,
        top_tickets:$top_tickets,
        unpriced_tickets_not_shown:$unpriced_not_shown
      }
    }
' --argjson prices "$PRICE_TABLE" \
  --argjson days "$DAYS" --arg cutoff "$CUTOFF" --argjson cutoff_ms "$CUTOFF_MS" \
  --arg lead_re "$LEAD_RE" \
  --arg claude_status "$CLAUDE_STATUS" --arg claude_msg "$CLAUDE_MSG" \
  --arg oc_status "$OC_STATUS" --arg oc_msg "$OC_MSG" \
  --slurpfile claude "$TMP/claude-dedup.jsonl" \
  --slurpfile DB "$TMP/db-usage.jsonl" \
  --slurpfile log "$TMP/log.json" > "$TMP/result.json" || jq_fail

cat "$TMP/result.json"
