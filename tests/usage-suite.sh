#!/bin/bash
# tests/usage-suite.sh
# Tests bin/usage.sh with fixture Claude records, an OpenCode fixture database and fixture logs.
# Never reads the real home folder and never calls the network.
D="$(cd "$(dirname "$0")/.." && pwd)"
. "$D/tests/portable.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-usage.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
check_jq() { # DESCRIPTION JSON FILTER
  if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi
}

BASE=$(( $(date -u +%s) - 7200 ))
at() { epoch_to_iso $((BASE + $1)); }
ms_at() { echo $(( (BASE + $1) * 1000 )); }
WS="/Users/test/orca/workspaces/repo/dev-1"
LEAD="/Users/test/.orca/bots/factory-lead-2"
REVIEW="/Users/test/.orca/bots/code-reviewer"

dispatch_text() { printf 'You are working inside Orca, a multi-agent IDE. You are a dispatched worker.\nUse --dispatch-id %s --type worker_done.\n' "$1"; }

claude_user() { # FILE SESSION TS CWD TEXT
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg txt "$5" \
    '{type:"user",sessionId:$s,timestamp:$t,cwd:$c,message:{role:"user",content:[{type:"text",text:$txt}]}}' >> "$1"
}
claude_tool_result() { # FILE SESSION TS CWD TEXT
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg txt "$5" \
    '{type:"user",sessionId:$s,timestamp:$t,cwd:$c,message:{role:"user",content:[{type:"tool_result",tool_use_id:"t1",content:$txt}]}}' >> "$1"
}
claude_dispatch() { # FILE SESSION TS CWD DISPATCH
  claude_user "$1" "$2" "$3" "$4" "$(dispatch_text "$5")"
}
claude_assistant() { # FILE SESSION TS CWD MID MODEL IN CW CR OUT [THINKING]
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg mid "$5" --arg m "$6" \
    --argjson i "$7" --argjson cw "$8" --argjson cr "$9" --argjson o "${10}" --argjson th "${11:-0}" \
    '{type:"assistant",sessionId:$s,timestamp:$t,cwd:$c,message:{id:$mid,model:$m,usage:{input_tokens:$i,cache_creation_input_tokens:$cw,cache_read_input_tokens:$cr,output_tokens:$o,output_tokens_details:{thinking_tokens:$th}}}}' >> "$1"
}
claude_assistant_split() { # FILE SESSION TS CWD MID MODEL IN CW5M CW1H CR OUT [CW_TOTAL]
  local cw="${12:-$(( ${8} + ${9} ))}"
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg mid "$5" --arg m "$6" \
    --argjson i "$7" --argjson w5 "$8" --argjson w1 "$9" --argjson cr "${10}" --argjson o "${11}" --argjson cw "$cw" \
    '{type:"assistant",sessionId:$s,timestamp:$t,cwd:$c,message:{id:$mid,model:$m,usage:{input_tokens:$i,cache_creation_input_tokens:$cw,cache_creation:{ephemeral_5m_input_tokens:$w5,ephemeral_1h_input_tokens:$w1},cache_read_input_tokens:$cr,output_tokens:$o}}}' >> "$1"
}

sql_quote() { printf '%s' "$1" | sed "s/'/''/g"; }
oc_init() { # DB
  sqlite3 "$1" "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, model TEXT); CREATE TABLE session_message (session_id TEXT, type TEXT, time_created INTEGER, data TEXT);"
}
oc_session() { # DB ID PARENT DIR MODEL_JSON
  local db="$1" id="$2" parent="$3" dir="$4" model="$5" ps="NULL" ms="NULL"
  [ -n "$parent" ] && ps="'$(sql_quote "$parent")'"
  [ -n "$model" ] && ms="'$(sql_quote "$model")'"
  sqlite3 "$db" "INSERT INTO session_v2(id,parent_id,directory,model) VALUES ('$(sql_quote "$id")', $ps, '$(sql_quote "$dir")', $ms);"
}
oc_message() { # DB SESSION TYPE TIME_MS DATA_JSON
  sqlite3 "$1" "INSERT INTO session_message(session_id,type,time_created,data) VALUES ('$(sql_quote "$2")','$3',$4,'$(sql_quote "$5")');"
}
oc_data() { # MODEL_ID PROVIDER IN CW CR OUT REASON
  if [ -n "$1" ]; then
    jq -cn --arg m "$1" --arg p "$2" --argjson i "$3" --argjson cw "$4" --argjson cr "$5" --argjson o "$6" --argjson r "$7" \
      '{model:{id:$m,providerID:$p},tokens:{input:$i,cache:{write:$cw,read:$cr},output:$o,reasoning:$r}}'
  else
    jq -cn --argjson i "$3" --argjson cw "$4" --argjson cr "$5" --argjson o "$6" --argjson r "$7" \
      '{tokens:{input:$i,cache:{write:$cw,read:$cr},output:$o,reasoning:$r}}'
  fi
}
oc_user_data() { jq -cn --arg t "$1" '{text:$t}'; }

log_worker_start() { # LOG TIME ISSUE STAGE DISPATCH
  jq -cn --arg t "$2" --arg i "$3" --arg s "$4" --arg d "$5" '{time:$t,issue:$i,stage:$s,dispatch:$d,event:"worker_start"}' >> "$1"
}
log_merged() { # LOG TIME ISSUE PR
  jq -cn --arg t "$2" --arg i "$3" --argjson p "$4" '{time:$t,issue:$i,pr:$p,event:"merged"}' >> "$1"
}

new_fix() { # NAME
  FIX="$T/$1"
  mkdir -p "$FIX/claude"
  DB="$FIX/opencode.db"
  LOG="$FIX/factory.jsonl"
  : > "$LOG"
  oc_init "$DB"
}
usage_run() {
  FACTORY_USAGE_CLAUDE_DIR="$FIX/claude" FACTORY_USAGE_OPENCODE_DB="$DB" FACTORY_LOG="$LOG" \
    FACTORY_SF="$FIX/sf" "$D/bin/usage.sh" "$@"
}

# 1. One message on three lines, and copied into a forked file, counts once.
new_fix t1
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t1
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 100
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 100
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 100
claude_assistant "$FIX/claude/fork.jsonl" s2 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 100
log_worker_start "$LOG" "$(at 0)" DEV-1 dev ctx_t1
log_merged "$LOG" "$(at 20)" DEV-1 1
OUT=$(usage_run)
check_jq "one message on three lines and a fork counts once" "$OUT" '.totals.total == 106 and .rows[0].total == 106 and .rows[0].group == "merged"'

# 2. A claude-agent session in both sources counts once with the real model id; an unpaired row still counts.
new_fix t2
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t2
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 20 30 40
oc_session "$DB" sdb "" "$WS" '{"id":"sonnet","providerID":"claude-agent"}'
oc_message "$DB" sdb user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t2)")"
oc_message "$DB" sdb assistant "$(ms_at 10)" "$(oc_data sonnet claude-agent 10 20 30 30 10)"
oc_session "$DB" sdb2 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" sdb2 assistant "$(ms_at 20)" "$(oc_data deepseek-v4.1-flash opencode-go 100 0 0 7 3)"
log_worker_start "$LOG" "$(at 0)" DEV-2 dev ctx_t2
log_merged "$LOG" "$(at 20)" DEV-2 2
OUT=$(usage_run)
check_jq "paired claude-agent counts once with real model id" "$OUT" '.totals.total == 210 and (.rows | map(select(.group == "merged" and .model == "claude-sonnet-5" and .total == 100)) | length) == 1'
check_jq "unpaired opencode database row still counts" "$OUT" '(.rows | map(select(.group == "unmatched" and .model == "deepseek-v4.1-flash" and .total == 110)) | length) == 1'

# 3. Two Claude messages with equal counts and one database row leave a total of two.
new_fix t3
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t3
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5-6 5 6 7 8
claude_assistant "$F" s1 "$(at 20)" "$WS" m2 claude-opus-5-6 5 6 7 8
oc_session "$DB" sdb "" "$WS" '{"id":"opus","providerID":"claude-agent"}'
oc_message "$DB" sdb assistant "$(ms_at 10)" "$(oc_data opus claude-agent 5 6 7 8 0)"
log_worker_start "$LOG" "$(at 0)" DEV-3 dev ctx_t3
log_merged "$LOG" "$(at 20)" DEV-3 3
OUT=$(usage_run)
check_jq "one database row pairs with one of two equal Claude messages" "$OUT" '.totals.total == 52 and .rows[0].total == 52'

# 4. A claude-agent pair where only the database has the dispatch is matched to its stage.
new_fix t4
F="$FIX/claude/s1.jsonl"
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5-6 1 2 3 4
oc_session "$DB" sdb "" "$WS" '{"id":"opus","providerID":"claude-agent"}'
oc_message "$DB" sdb user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t4)")"
oc_message "$DB" sdb assistant "$(ms_at 10)" "$(oc_data opus claude-agent 1 2 3 4 0)"
log_worker_start "$LOG" "$(at 0)" DEV-4 dev ctx_t4
log_merged "$LOG" "$(at 20)" DEV-4 4
OUT=$(usage_run)
check_jq "database dispatch applies to its Claude pair" "$OUT" '.totals.total == 10 and (.rows | map(select(.group == "merged" and .stage == "dev" and .model == "claude-opus-5-6" and .total == 10)) | length) == 1'

# 5. Two dispatches in one session split at the right message.
new_fix t5
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t5a
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 0 0 99
claude_dispatch "$F" s1 "$(at 100)" "$WS" ctx_t5b
claude_assistant "$F" s1 "$(at 110)" "$WS" m2 claude-sonnet-5 2 0 0 198
log_worker_start "$LOG" "$(at 0)" DEV-5 dev ctx_t5a
log_worker_start "$LOG" "$(at 100)" DEV-6 review ctx_t5b
log_merged "$LOG" "$(at 20)" DEV-5 5
OUT=$(usage_run)
check_jq "two dispatches in one session split at the right message" "$OUT" '(.rows | map(select(.group == "merged" and .stage == "dev" and .total == 100)) | length) == 1 and (.rows | map(select(.group == "not_merged" and .stage == "review" and .total == 200)) | length) == 1 and .totals.total == 300'

# 6. A dispatch id inside a tool result does not match, and the Factory Lead session is coordination.
new_fix t6
F="$FIX/claude/s1.jsonl"
claude_tool_result "$F" s1 "$(at 0)" "$WS" "$(dispatch_text ctx_fake)"
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 0 0 10
F2="$FIX/claude/s2.jsonl"
claude_assistant "$F2" s2 "$(at 10)" "$LEAD" m2 claude-opus-5-6 20 0 0 20
log_worker_start "$LOG" "$(at 0)" DEV-7 dev ctx_fake
log_merged "$LOG" "$(at 20)" DEV-7 7
OUT=$(usage_run)
check_jq "a dispatch inside a tool result does not match" "$OUT" '(.rows | map(select(.group == "unmatched" and .total == 20)) | length) == 1 and (.unmatched | map(select(.reason == "no-dispatch" and .place == "workspace")) | length) == 1'
check_jq "Factory Lead session is coordination" "$OUT" '(.rows | map(select(.group == "coordination" and .total == 40)) | length) == 1'

# 7. A subagent file and a child database session use the parent's dispatch.
new_fix t7
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" parent1 "$(at 0)" "$WS" ctx_t7a
mkdir -p "$FIX/claude/proj/parent1/subagents"
claude_assistant "$FIX/claude/proj/parent1/subagents/agent-a.jsonl" parent1 "$(at 10)" "$WS" m1 claude-haiku-5-5 1 0 0 99
oc_session "$DB" root1 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" root1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t7b)")"
oc_session "$DB" child1 root1 "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" child1 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash opencode-go 2 0 0 198 0)"
log_worker_start "$LOG" "$(at 0)" DEV-8 dev ctx_t7a
log_worker_start "$LOG" "$(at 0)" DEV-9 qa ctx_t7b
log_merged "$LOG" "$(at 20)" DEV-8 8
log_merged "$LOG" "$(at 20)" DEV-9 9
OUT=$(usage_run)
check_jq "subagent file uses parent's dispatch" "$OUT" '(.rows | map(select(.group == "merged" and .stage == "dev" and .total == 100)) | length) == 1'
check_jq "child database session uses root parent's dispatch" "$OUT" '(.rows | map(select(.group == "merged" and .stage == "qa" and .total == 200)) | length) == 1'

# 8. A dispatch missing from the log is unknown-dispatch; a bot session without one is no-dispatch with its place.
new_fix t8
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_missing
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 0 0 0
F2="$FIX/claude/s2.jsonl"
claude_assistant "$F2" s2 "$(at 10)" "$REVIEW" m2 claude-sonnet-5 20 0 0 0
F3="$FIX/claude/s3.jsonl"
claude_assistant "$F3" s3 "$(at 10)" "/tmp/somewhere" m3 claude-sonnet-5 30 0 0 0
OUT=$(usage_run)
check_jq "dispatch missing from the log is unknown-dispatch" "$OUT" '(.unmatched | map(select(.reason == "unknown-dispatch" and .place == "workspace" and .total == 10)) | length) == 1'
check_jq "bot session without dispatch is no-dispatch with its place" "$OUT" '(.unmatched | map(select(.reason == "no-dispatch" and .place == "bot:code-reviewer" and .total == 20)) | length) == 1 and (.unmatched | map(select(.reason == "no-dispatch" and .place == "other" and .total == 30)) | length) == 1'

# 9. A ticket whose worker started before the window is still matched; usage before the window is excluded.
new_fix t9
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at -864000)" "$WS" ctx_t9
claude_assistant "$F" s1 "$(at -777600)" "$WS" m_old claude-sonnet-5 500 0 0 500
claude_assistant "$F" s1 "$(at 10)" "$WS" m_new claude-sonnet-5 100 0 0 100
log_worker_start "$LOG" "$(at -864000)" DEV-10 dev ctx_t9
log_merged "$LOG" "$(at 20)" DEV-10 10
OUT=$(usage_run)
check_jq "old worker start still matches ticket merged in window" "$OUT" '.totals.total == 200 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 200)) | length) == 1'
check_jq "usage before the window is excluded" "$OUT" '.totals.total != 1200 and .per_merged_pr.all.total == 200'

# 10. Reasoning is added to database output only.
new_fix t10
oc_session "$DB" s1 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" s1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t10)")"
oc_message "$DB" s1 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash opencode-go 7 0 0 13 17)"
log_worker_start "$LOG" "$(at 0)" DEV-11 dev ctx_t10
log_merged "$LOG" "$(at 20)" DEV-11 11
OUT=$(usage_run)
check_jq "database output adds reasoning" "$OUT" '.rows[0].output == 30 and .rows[0].total == 37'

# 11. Missing, corrupt, table-less database and no sqlite3 each report the source and make complete false.
new_fix t11
rm -rf "$FIX/claude" "$DB"
OUT=$(usage_run)
check_jq "both missing gives null totals and complete false" "$OUT" '.complete == false and .totals == null and .sources[0].status == "missing" and .sources[1].status == "missing"'
printf 'not a database' > "$DB"
OUT=$(usage_run)
check_jq "corrupt database is unreadable" "$OUT" '.complete == false and .sources[1].status == "unreadable" and .sources[1].message != null'
rm -f "$DB"; sqlite3 "$DB" "CREATE TABLE unrelated (id TEXT);"
OUT=$(usage_run)
check_jq "database without tables is unreadable" "$OUT" '.complete == false and .sources[1].status == "unreadable"'
rm -f "$DB"; oc_init "$DB"
mkdir -p "$T/no-sqlite"
for tool in date find xargs cat jq mktemp rm; do
  p=$(command -v "$tool" 2>/dev/null) && ln -sf "$p" "$T/no-sqlite/$tool"
done
OUT=$(PATH="$T/no-sqlite" FACTORY_USAGE_CLAUDE_DIR="$FIX/claude" FACTORY_USAGE_OPENCODE_DB="$DB" FACTORY_LOG="$LOG" FACTORY_SF="$FIX/sf" "$D/bin/usage.sh")
check_jq "missing sqlite3 is unreadable" "$OUT" '.complete == false and .sources[1].status == "unreadable" and (.sources[1].message | contains("sqlite3"))'

# 12. An unreadable file gives partial (skip as root). A torn last line is ignored.
new_fix t12
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t12
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 20 30 40
printf '{"type":"assistant","sessionId":"s1","timestamp":"%s","message":{"id":"m2"' "$(at 20)" >> "$F"
log_worker_start "$LOG" "$(at 0)" DEV-12 dev ctx_t12
log_merged "$LOG" "$(at 20)" DEV-12 12
if [ "$(id -u)" != 0 ]; then
  B="$FIX/claude/bad.jsonl"
  claude_assistant "$B" s2 "$(at 10)" "$WS" m9 claude-sonnet-5 1 1 1 1
  chmod 000 "$B"
  OUT=$(usage_run)
  check_jq "unreadable file makes Claude partial and keeps readable rows" "$OUT" '.sources[0].status == "partial" and .sources[0].message != null and .complete == false and .totals.total == 100'
  chmod 600 "$B"
  rm -f "$B"
fi
OUT=$(usage_run)
check_jq "torn last line is ignored" "$OUT" '.totals.total == 100'

# 13. No prompt text or full path in output, and fixtures are unchanged after the run.
new_fix t13
F="$FIX/claude/s1.jsonl"
SECRET_PATH="/Users/test/orca/workspaces/HIDDEN_PATH_MARKER_813"
SECRET_TEXT="HIDDEN_PROMPT_MARKER_813"
claude_user "$F" s1 "$(at 0)" "$SECRET_PATH" "$(dispatch_text ctx_t13) $SECRET_TEXT"
claude_assistant "$F" s1 "$(at 10)" "$SECRET_PATH" m1 claude-sonnet-5 1 2 3 4
log_worker_start "$LOG" "$(at 0)" DEV-13 dev ctx_t13
log_merged "$LOG" "$(at 20)" DEV-13 13
# shellcheck disable=SC2034 # BEFORE and AFTER are read inside eval
BEFORE=$(tree_stat "$FIX")
OUT=$(usage_run)
# shellcheck disable=SC2034 # BEFORE and AFTER are read inside eval
AFTER=$(tree_stat "$FIX")
ok "output has no prompt text or full path" "! printf '%s' \"\$OUT\" | grep -q 'HIDDEN_PROMPT_MARKER_813' && ! printf '%s' \"\$OUT\" | grep -q 'HIDDEN_PATH_MARKER_813' && ! printf '%s' \"\$OUT\" | grep -qF '$FIX'"
ok "fixtures are unchanged after the run" "[ \"\$BEFORE\" = \"\$AFTER\" ]"

# 14. The groups add up to totals.
new_fix t14
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t14a
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 4
claude_dispatch "$FIX/claude/s2.jsonl" s2 "$(at 0)" "$WS" ctx_t14b
claude_assistant "$FIX/claude/s2.jsonl" s2 "$(at 10)" "$WS" m2 claude-sonnet-5 5 6 7 8
claude_assistant "$FIX/claude/s3.jsonl" s3 "$(at 10)" "$LEAD" m3 claude-sonnet-5 9 10 11 12
claude_assistant "$FIX/claude/s4.jsonl" s4 "$(at 10)" "$REVIEW" m4 claude-sonnet-5 13 14 15 16
claude_dispatch "$FIX/claude/s5.jsonl" s5 "$(at 0)" "$WS" ctx_unknown
claude_assistant "$FIX/claude/s5.jsonl" s5 "$(at 10)" "$WS" m5 claude-sonnet-5 17 18 19 20
log_worker_start "$LOG" "$(at 0)" DEV-14 dev ctx_t14a
log_worker_start "$LOG" "$(at 0)" DEV-15 review ctx_t14b
log_merged "$LOG" "$(at 20)" DEV-14 14
OUT=$(usage_run)
check_jq "groups add up to totals" "$OUT" '(.rows | map(.fresh_input) | add) == .totals.fresh_input and (.rows | map(.cache_write) | add) == .totals.cache_write and (.rows | map(.cache_read) | add) == .totals.cache_read and (.rows | map(.output) | add) == .totals.output and (.rows | map(.total) | add) == .totals.total and (.rows | map(select(.group == "merged")) | map(.total) | add) == 10 and (.rows | map(select(.group == "not_merged")) | map(.total) | add) == 26 and (.rows | map(select(.group == "coordination")) | map(.total) | add) == 42 and (.unmatched | map(.total) | add) == 132'
check_jq "JSON flag and summary fields are present" "$(usage_run --json)" '.days == 7 and .merged_prs == 1 and (.cutoff | type) == "string" and .complete == true'

# 15. A symlinked Claude folder is followed.
new_fix t15
rmdir "$FIX/claude"
mkdir -p "$FIX/real-claude"
ln -s "$FIX/real-claude" "$FIX/claude"
F="$FIX/real-claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t15
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 0 0 9
log_worker_start "$LOG" "$(at 0)" DEV-15 dev ctx_t15
log_merged "$LOG" "$(at 20)" DEV-15 15
OUT=$(usage_run)
check_jq "symlinked Claude folder is read" "$OUT" '.sources[0].status == "ok" and .totals.total == 10 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 10)) | length) == 1'

# 16. A torn last line does not consume the next file's records or its dispatch.
new_fix t16
F1="$FIX/claude/a-torn.jsonl"
claude_dispatch "$F1" s1 "$(at 0)" "$WS" ctx_t16
claude_assistant "$F1" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 20 30 40
printf '{"type":"assistant","sessionId":"s1","timestamp":"%s","message":{"id":"m2"' "$(at 20)" >> "$F1"
F2="$FIX/claude/b-next.jsonl"
claude_dispatch "$F2" s2 "$(at 0)" "$WS" ctx_t16b
claude_assistant "$F2" s2 "$(at 10)" "$WS" m3 claude-sonnet-5 1 2 3 4
log_worker_start "$LOG" "$(at 0)" DEV-16 dev ctx_t16
log_worker_start "$LOG" "$(at 0)" DEV-17 review ctx_t16b
log_merged "$LOG" "$(at 20)" DEV-16 16
log_merged "$LOG" "$(at 20)" DEV-17 17
OUT=$(usage_run)
check_jq "torn line does not consume the next file" "$OUT" '.sources[0].status == "ok" and .totals.total == 110 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 100)) | length) == 1 and (.rows | map(select(.group == "merged" and .stage == "review" and .total == 10)) | length) == 1'

# 17. Equal token counts pair by dispatch and time, not by record order.
new_fix t17
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_f4a
claude_dispatch "$F" s1 "$(at 100)" "$WS" ctx_f4b
# Later dispatch is written first with a message id that sorts first.
claude_assistant "$F" s1 "$(at 110)" "$WS" a-later claude-opus-5-6 5 6 7 8
claude_assistant "$F" s1 "$(at 10)" "$WS" z-earlier claude-opus-5-6 5 6 7 8
oc_session "$DB" sdb "" "$WS" '{"id":"opus","providerID":"claude-agent"}'
oc_message "$DB" sdb user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_f4a)")"
oc_message "$DB" sdb assistant "$(ms_at 10)" "$(oc_data opus claude-agent 5 6 7 8 0)"
oc_message "$DB" sdb user "$(ms_at 100)" "$(oc_user_data "$(dispatch_text ctx_f4b)")"
oc_message "$DB" sdb assistant "$(ms_at 110)" "$(oc_data opus claude-agent 5 6 7 8 0)"
log_worker_start "$LOG" "$(at 0)" DEV-18 dev ctx_f4a
log_worker_start "$LOG" "$(at 100)" DEV-19 review ctx_f4b
log_merged "$LOG" "$(at 20)" DEV-18 18
log_merged "$LOG" "$(at 120)" DEV-19 19
OUT=$(usage_run)
check_jq "equal counts pair by dispatch and time" "$OUT" '.totals.total == 52 and (.unmatched | length) == 0 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 26)) | length) == 1 and (.rows | map(select(.group == "merged" and .stage == "review" and .total == 26)) | length) == 1'

# 18. Unrelated same-count records from both sources stay separate.
new_fix t18
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_c1
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 10 20 30 50
oc_session "$DB" sdb "" "$WS" '{"id":"haiku","providerID":"claude-agent"}'
oc_message "$DB" sdb user "$(ms_at 1010)" "$(oc_user_data "$(dispatch_text ctx_c2)")"
oc_message "$DB" sdb assistant "$(ms_at 1010)" "$(oc_data haiku claude-agent 10 20 30 910 30)"
log_worker_start "$LOG" "$(at 0)" DEV-20 dev ctx_c1
log_worker_start "$LOG" "$(at 1010)" DEV-21 qa ctx_c2
log_merged "$LOG" "$(at 20)" DEV-20 20
log_merged "$LOG" "$(at 1020)" DEV-21 21
OUT=$(usage_run)
check_jq "unrelated same-count records stay separate" "$OUT" '.totals.total == 1110 and (.unmatched | length) == 0 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 110)) | length) == 1 and (.rows | map(select(.group == "merged" and .stage == "qa" and .total == 1000)) | length) == 1'

# 19. Leading zeros in --days are decimal, not octal.
new_fix t19
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t19
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 0 0 9
log_worker_start "$LOG" "$(at 0)" DEV-22 dev ctx_t19
log_merged "$LOG" "$(at 20)" DEV-22 22
check_jq "--days 09 is decimal 9" "$(usage_run --days 09)" '.days == 9 and .totals.total == 10'
check_jq "--days 010 is decimal 10" "$(usage_run --days 010)" '.days == 10 and .totals.total == 10'

# 20. An OpenCode child session prefers its own dispatch over its parent's, and inherits when it has none yet.
new_fix t20
oc_session "$DB" root1 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" root1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t20a)")"
oc_session "$DB" child1 root1 "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" child1 user "$(ms_at 100)" "$(oc_user_data "$(dispatch_text ctx_t20b)")"
oc_message "$DB" child1 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash opencode-go 1 0 0 9 0)"
oc_message "$DB" child1 assistant "$(ms_at 110)" "$(oc_data deepseek-v4.1-flash opencode-go 10 0 0 90 0)"
log_worker_start "$LOG" "$(at 0)" DEV-30 dev ctx_t20a
log_worker_start "$LOG" "$(at 100)" DEV-31 qa ctx_t20b
log_merged "$LOG" "$(at 20)" DEV-30 30
log_merged "$LOG" "$(at 120)" DEV-31 31
OUT=$(usage_run)
check_jq "child session prefers its own dispatch and inherits parent before it" "$OUT" '.totals.total == 110 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 10)) | length) == 1 and (.rows | map(select(.group == "merged" and .stage == "qa" and .total == 100)) | length) == 1 and (.rows | map(select(.group == "not_merged")) | length) == 0 and (.rows | map(select(.group == "unmatched")) | length) == 0'

# 21. A Claude file that fails to read after the readability check makes the source partial.
new_fix t21
F1="$FIX/claude/a.jsonl"
claude_dispatch "$F1" s1 "$(at 0)" "$WS" ctx_t21a
claude_assistant "$F1" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 4
F2="$FIX/claude/b.jsonl"
claude_dispatch "$F2" s2 "$(at 0)" "$WS" ctx_t21b
claude_assistant "$F2" s2 "$(at 10)" "$WS" m2 claude-sonnet-5 1 2 3 4
log_worker_start "$LOG" "$(at 0)" DEV-32 dev ctx_t21a
log_merged "$LOG" "$(at 20)" DEV-32 32
mkdir -p "$T/catfail"
REAL_CAT=$(command -v cat)
printf '#!/bin/bash\nif [ "$1" = "%s" ]; then exit 1; fi\nexec "%s" "$@"\n' "$F2" "$REAL_CAT" > "$T/catfail/cat"
chmod +x "$T/catfail/cat"
OUT=$(PATH="$T/catfail:$PATH" FACTORY_USAGE_CLAUDE_DIR="$FIX/claude" FACTORY_USAGE_OPENCODE_DB="$DB" FACTORY_LOG="$LOG" FACTORY_SF="$FIX/sf" "$D/bin/usage.sh")
check_jq "a failed cat makes Claude partial and keeps readable rows" "$OUT" '.sources[0].status == "partial" and .sources[0].message != null and .complete == false and .totals.total == 10'

# 22. A recent subagent file finds its dispatch in an old parent file outside the file window.
new_fix t22
F="$FIX/claude/parent1.jsonl"
claude_dispatch "$F" parent1 "$(at 0)" "$WS" ctx_t22
touch -t "$(date -u -v-10d +%Y%m%d%H%M 2>/dev/null || date -u -d '10 days ago' +%Y%m%d%H%M)" "$F"
mkdir -p "$FIX/claude/parent1/subagents"
claude_assistant "$FIX/claude/parent1/subagents/agent-a.jsonl" parent1 "$(at 10)" "$WS" m1 claude-sonnet-5 1 2 3 4
log_worker_start "$LOG" "$(at 0)" DEV-33 dev ctx_t22
log_merged "$LOG" "$(at 20)" DEV-33 33
OUT=$(usage_run)
check_jq "an old parent file still supplies dispatch markers for a recent subagent" "$OUT" '.totals.total == 10 and (.rows | map(select(.group == "merged" and .stage == "dev" and .total == 10)) | length) == 1 and (.rows | map(select(.group == "unmatched")) | length) == 0'

# 23. An OpenCode schema with no model column on session_v2 reads models from message data.
new_fix t23
rm -f "$DB"
sqlite3 "$DB" "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT); CREATE TABLE session_message (session_id TEXT, type TEXT, time_created INTEGER, data TEXT);"
sqlite3 "$DB" "INSERT INTO session_v2(id,parent_id,directory) VALUES ('s1', NULL, '$(sql_quote "$WS")');"
oc_message "$DB" s1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t23)")"
oc_message "$DB" s1 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash opencode-go 7 0 0 13 17)"
log_worker_start "$LOG" "$(at 0)" DEV-34 dev ctx_t23
log_merged "$LOG" "$(at 20)" DEV-34 34
OUT=$(usage_run)
check_jq "session_v2 without a model column reads models from message data" "$OUT" '.sources[1].status == "ok" and .complete == true and .totals.total == 37 and (.rows | map(select(.group == "merged" and .stage == "dev" and .model == "deepseek-v4.1-flash" and .total == 37)) | length) == 1'

# 24. When session_v2 has a model column and a message row has no model, the session model is used.
new_fix t24
oc_session "$DB" s1 "" "$WS" '{"id":"session-model","providerID":"opencode-go"}'
oc_message "$DB" s1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t24)")"
oc_message "$DB" s1 assistant "$(ms_at 10)" "$(oc_data '' '' 5 0 0 15 0)"
log_worker_start "$LOG" "$(at 0)" DEV-35 dev ctx_t24
log_merged "$LOG" "$(at 20)" DEV-35 35
OUT=$(usage_run)
check_jq "session model is the fallback when a message row has none" "$OUT" '.sources[1].status == "ok" and .totals.total == 20 and (.rows | map(select(.group == "merged" and .stage == "dev" and .model == "session-model" and .total == 20)) | length) == 1'

# 25. Opus 5.6 prices 5 minute and 1 hour cache writes separately.
new_fix t25
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t25
claude_assistant_split "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5-6 1000000 1000000 1000000 1000000 1000000
log_worker_start "$LOG" "$(at 0)" DEV-40 dev ctx_t25
log_merged "$LOG" "$(at 20)" DEV-40 40
OUT=$(usage_run)
check_jq "Opus 5.6 split prices 5 minute and 1 hour writes separately" "$OUT" '.rows[0].cost.usd == 37.2 and .cost.totals.all.usd == 37.2 and .cost.totals.all.assumed_cache_write_tokens == 0'
check_jq "price table is dated with both sources" "$OUT" '.cost.estimate == true and .cost.prices.checked == "2026-12-29" and .cost.prices.currency == "USD" and (.cost.prices.sources | length) == 2 and .cost.prices.models["claude-opus-5-6"].cache_write_5m == 5 and .cost.prices.models["claude-opus-5-6"].cache_write_1h == 8'

# 26. Cache write without a split is counted at the input price.
new_fix t26
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t26
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5-6 1000000 2000000 1000000 1000000
log_worker_start "$LOG" "$(at 0)" DEV-41 dev ctx_t26
log_merged "$LOG" "$(at 20)" DEV-41 41
OUT=$(usage_run)
check_jq "unsplit Opus 5.6 cache write costs the input price" "$OUT" '.rows[0].cost.usd == 32.2 and .rows[0].cost.assumed_cache_write_tokens == 2000000 and .cost.totals.all.assumed_cache_write_tokens == 2000000'

# 27. A split larger than cache write is unknown; a partial split prices the remainder at input.
new_fix t27a
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t27a
claude_assistant_split "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5 0 700000 500000 0 0 1000000
log_worker_start "$LOG" "$(at 0)" DEV-42 dev ctx_t27a
log_merged "$LOG" "$(at 20)" DEV-42 42
OUT=$(usage_run)
check_jq "split larger than cache write is treated as unknown" "$OUT" '.rows[0].cost.usd == 5 and .rows[0].cost.assumed_cache_write_tokens == 1000000 and .totals.cache_write == 1000000'
new_fix t27b
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t27b
claude_assistant_split "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5 0 300000 200000 0 0 1000000
log_worker_start "$LOG" "$(at 0)" DEV-42 dev ctx_t27b
log_merged "$LOG" "$(at 20)" DEV-42 42
OUT=$(usage_run)
check_jq "partial split prices only the remainder at input price" "$OUT" '.rows[0].cost.usd == 6.375 and .rows[0].cost.assumed_cache_write_tokens == 500000 and .totals.cache_write == 1000000'

# 28. Each Claude model uses its own rates, aliases do not cross-match, a dated suffix matches.
new_fix t28
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t28
claude_assistant_split "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5-6 1000000 1000000 1000000 1000000 1000000
claude_assistant_split "$F" s1 "$(at 20)" "$WS" m2 claude-sonnet-5 1000000 1000000 1000000 1000000 1000000
claude_assistant_split "$F" s1 "$(at 30)" "$WS" m3 claude-opus-5 1000000 1000000 1000000 1000000 1000000
claude_assistant_split "$F" s1 "$(at 40)" "$WS" m4 claude-opus-5-20250101 1000000 1000000 1000000 1000000 1000000
claude_assistant_split "$F" s1 "$(at 50)" "$WS" m5 claude-opus-5-5 1000000 1000000 1000000 1000000 1000000
log_worker_start "$LOG" "$(at 0)" DEV-43 dev ctx_t28
log_merged "$LOG" "$(at 20)" DEV-43 43
OUT=$(usage_run)
check_jq "each Claude model is priced at its own rates" "$OUT" '(.rows | map(select(.model == "claude-sonnet-5-6")) | .[0].cost.usd) == 18.6 and (.rows | map(select(.model == "claude-sonnet-5")) | .[0].cost.usd) == 18.7 and (.rows | map(select(.model == "claude-opus-5")) | .[0].cost.usd) == 46.75'
check_jq "a dated model suffix matches and opus 5 never prices opus 5.5" "$OUT" '(.rows | map(select(.model == "claude-opus-5-20250101")) | .[0].cost.usd) == 46.75 and (.rows | map(select(.model == "claude-opus-5-5")) | .[0].cost.usd) == null and .cost.totals.all.unpriced_tokens == 5000000'

# 29. DeepSeek on opencode-go prices cache writes at input; another provider is unpriced.
new_fix t29
oc_session "$DB" d1 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"opencode-go"}'
oc_message "$DB" d1 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t29a)")"
oc_message "$DB" d1 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash opencode-go 1000000 1000000 1000000 1000000 0)"
oc_session "$DB" d2 "" "$WS" '{"id":"deepseek-v4.1-flash","providerID":"other"}'
oc_message "$DB" d2 user "$(ms_at 0)" "$(oc_user_data "$(dispatch_text ctx_t29b)")"
oc_message "$DB" d2 assistant "$(ms_at 10)" "$(oc_data deepseek-v4.1-flash other 1000000 0 0 0 0)"
log_worker_start "$LOG" "$(at 0)" DEV-44 dev ctx_t29a
log_worker_start "$LOG" "$(at 0)" DEV-45 qa ctx_t29b
log_merged "$LOG" "$(at 20)" DEV-44 44
log_merged "$LOG" "$(at 20)" DEV-45 45
OUT=$(usage_run)
check_jq "DeepSeek opencode-go prices cache writes at input price" "$OUT" '(.rows | map(select(.group == "merged" and .stage == "dev" and .model == "deepseek-v4.1-flash")) | .[0]) as $r | $r.cost.usd == 0.903 and $r.cost.assumed_cache_write_tokens == 1000000 and $r.cost.unpriced_tokens == 0'
check_jq "DeepSeek on another provider is unpriced" "$OUT" '(.rows | map(select(.group == "merged" and .stage == "qa" and .model == "deepseek-v4.1-flash")) | .[0]) as $r | ($r.cost | has("usd")) and $r.cost.usd == null and $r.cost.unpriced_tokens == 1000000 and (.cost.unpriced | map(select(.model == "deepseek-v4.1-flash" and .provider == "other" and .tokens == 1000000 and .reason == "not in the price table")) | length) == 1'

# 30. Haiku 5.5 is unpriced, never zero, listed with its reason, and keeps its tokens.
new_fix t30
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t30
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-haiku-5-5 100 200 300 400
claude_assistant "$F" s1 "$(at 20)" "$WS" m2 haiku 100 0 0 0
log_worker_start "$LOG" "$(at 0)" DEV-46 dev ctx_t30
log_merged "$LOG" "$(at 20)" DEV-46 46
OUT=$(usage_run)
check_jq "Haiku 5.5 is unpriced, not zero, and keeps its tokens" "$OUT" '(.rows | map(select(.model == "claude-haiku-5-5")) | .[0]) as $r | ($r.cost | has("usd")) and $r.cost.usd == null and $r.cost.usd != 0 and $r.cost.unpriced_tokens == 1000 and .totals.total == 1100 and .cost.totals.all.usd == null and .cost.totals.all.unpriced_tokens == 1100 and .cost.unpriced[0].model == "claude-haiku-5-5" and .cost.unpriced[0].tokens == 1000 and (.cost.unpriced[0].reason | contains("no rate or source was supplied")) and (.cost.unpriced | map(select(.model == "haiku" and .reason == "model alias without a version")) | length) == 1'

# 31. A mixed group sums only priced rows and reports unpriced tokens.
new_fix t31
F1="$FIX/claude/s1.jsonl"
claude_dispatch "$F1" s1 "$(at 0)" "$WS" ctx_t31a
claude_assistant "$F1" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1000000 0 0 0
F2="$FIX/claude/s2.jsonl"
claude_dispatch "$F2" s2 "$(at 0)" "$WS" ctx_t31b
claude_assistant "$F2" s2 "$(at 10)" "$WS" m2 claude-haiku-5-5 500 0 0 500
log_worker_start "$LOG" "$(at 0)" DEV-47 dev ctx_t31a
log_worker_start "$LOG" "$(at 0)" DEV-47 dev ctx_t31b
log_merged "$LOG" "$(at 20)" DEV-47 47
OUT=$(usage_run)
check_jq "mixed group sums priced rows and reports unpriced tokens" "$OUT" '.cost.totals.all.usd == 2 and .cost.totals.all.unpriced_tokens == 1000 and .cost.totals.merged.usd == 2 and .cost.totals.merged.unpriced_tokens == 1000 and .cost.per_merged_pr.all.usd == 2 and .cost.per_merged_pr.all.unpriced_tokens == 1000 and (.cost.top_tickets | length) == 1 and .cost.top_tickets[0].issue == "DEV-47" and .cost.top_tickets[0].usd == 2 and .cost.top_tickets[0].unpriced_tokens == 1000'

# 32. Factory Lead and unmatched rows carry cost by model and row costs add up to total cost.
new_fix t32
F1="$FIX/claude/s1.jsonl"
claude_dispatch "$F1" s1 "$(at 0)" "$WS" ctx_t32a
claude_assistant "$F1" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1000000 0 0 0
F2="$FIX/claude/s2.jsonl"
claude_dispatch "$F2" s2 "$(at 0)" "$WS" ctx_t32b
claude_assistant "$F2" s2 "$(at 10)" "$WS" m2 claude-sonnet-5 500000 0 0 0
F3="$FIX/claude/s3.jsonl"
claude_assistant "$F3" s3 "$(at 10)" "$LEAD" m3 claude-sonnet-5 250000 0 0 0
F4="$FIX/claude/s4.jsonl"
claude_assistant "$F4" s4 "$(at 10)" "$REVIEW" m4 claude-sonnet-5 100000 0 0 0
F5="$FIX/claude/s5.jsonl"
claude_dispatch "$F5" s5 "$(at 0)" "$WS" ctx_unknown
claude_assistant "$F5" s5 "$(at 10)" "$WS" m5 claude-sonnet-5 50000 0 0 0
log_worker_start "$LOG" "$(at 0)" DEV-48 dev ctx_t32a
log_worker_start "$LOG" "$(at 0)" DEV-49 review ctx_t32b
log_merged "$LOG" "$(at 20)" DEV-48 48
OUT=$(usage_run)
check_jq "Factory Lead and unmatched rows carry cost by model" "$OUT" '(.rows | map(select(.group == "coordination" and .model == "claude-sonnet-5")) | .[0].cost.usd) == 0.5 and (.rows | map(select(.group == "unmatched" and .model == "claude-sonnet-5")) | .[0].cost.usd) == 0.3 and .cost.per_merged_pr.coordination.usd == 0.5 and .cost.per_merged_pr.unmatched.usd == 0.3'
check_jq "row costs add up to the total cost" "$OUT" '(.rows | map(.cost.usd) | add) == .cost.totals.all.usd and .cost.totals.all.usd == 3.8'

# 33. Ranking: ten tickets descending, an unmerged expensive ticket is absent, unpriced tickets are counted.
new_fix t33
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  issue=$(printf 'DEV-%d' $((100 + i)))
  F="$FIX/claude/s$i.jsonl"
  claude_dispatch "$F" "s$i" "$(at 0)" "$WS" "ctx_r$i"
  claude_assistant "$F" "s$i" "$(at 10)" "$WS" "m$i" claude-sonnet-5 $((i * 1000000)) 0 0 0
  log_worker_start "$LOG" "$(at 0)" "$issue" dev "ctx_r$i"
  log_merged "$LOG" "$(at 20)" "$issue" "$i"
done
FU="$FIX/claude/unpriced.jsonl"
claude_dispatch "$FU" su "$(at 0)" "$WS" ctx_rp
claude_assistant "$FU" su "$(at 10)" "$WS" mu claude-haiku-5-5 1000000 0 0 0
log_worker_start "$LOG" "$(at 0)" DEV-113 dev ctx_rp
log_merged "$LOG" "$(at 20)" DEV-113 13
FX="$FIX/claude/unmerged.jsonl"
claude_dispatch "$FX" sx "$(at 0)" "$WS" ctx_un
claude_assistant "$FX" sx "$(at 10)" "$WS" mx claude-sonnet-5 100000000 0 0 0
log_worker_start "$LOG" "$(at 0)" DEV-999 dev ctx_un
OUT=$(usage_run)
check_jq "ten most expensive merged tickets are shown in descending order" "$OUT" '(.cost.top_tickets | length) == 10 and .cost.top_tickets[0].issue == "DEV-112" and .cost.top_tickets[0].usd == 24 and .cost.top_tickets[0].prs == [12] and .cost.top_tickets[9].issue == "DEV-103" and .cost.top_tickets[9].usd == 6 and [.cost.top_tickets[].usd] == ([.cost.top_tickets[].usd] | sort | reverse)'
check_jq "unmerged expensive ticket is absent and hidden unpriced ticket is counted" "$OUT" '(.cost.top_tickets | map(.issue) | index("DEV-999")) == null and (.cost.top_tickets | map(.issue) | index("DEV-113")) == null and .cost.unpriced_tickets_not_shown == 1'

# 34. With fewer than ten priced tickets an unpriced ticket ranks last even with the highest known cost.
new_fix t34
F1="$FIX/claude/s1.jsonl"
claude_dispatch "$F1" s1 "$(at 0)" "$WS" ctx_t34a
claude_assistant "$F1" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 1000000 0 0 0
F2="$FIX/claude/s2.jsonl"
claude_dispatch "$F2" s2 "$(at 0)" "$WS" ctx_t34b
claude_assistant "$F2" s2 "$(at 10)" "$WS" m2 claude-sonnet-5 100000 0 0 0
F3="$FIX/claude/s3a.jsonl"
claude_dispatch "$F3" s3a "$(at 0)" "$WS" ctx_t34c
claude_assistant "$F3" s3a "$(at 10)" "$WS" m3a claude-sonnet-5 100000000 0 0 0
F4="$FIX/claude/s3b.jsonl"
claude_dispatch "$F4" s3b "$(at 0)" "$WS" ctx_t34d
claude_assistant "$F4" s3b "$(at 10)" "$WS" m3b claude-haiku-5-5 1000 0 0 0
log_worker_start "$LOG" "$(at 0)" DEV-201 dev ctx_t34a
log_worker_start "$LOG" "$(at 0)" DEV-202 dev ctx_t34b
log_worker_start "$LOG" "$(at 0)" DEV-203 dev ctx_t34c
log_worker_start "$LOG" "$(at 0)" DEV-203 dev ctx_t34d
log_merged "$LOG" "$(at 20)" DEV-201 1
log_merged "$LOG" "$(at 20)" DEV-202 2
log_merged "$LOG" "$(at 20)" DEV-203 3
OUT=$(usage_run)
check_jq "an unpriced ticket ranks last below priced tickets" "$OUT" '(.cost.top_tickets | map(.issue)) == ["DEV-201","DEV-202","DEV-203"] and .cost.top_tickets[0].usd == 2 and .cost.top_tickets[1].usd == 0.2 and .cost.top_tickets[2].usd == 200 and .cost.top_tickets[2].unpriced_tokens == 1000 and .cost.unpriced_tickets_not_shown == 0'

# 35. A paired claude-agent row keeps the Claude split and is priced once.
new_fix t35
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t35
claude_assistant_split "$F" s1 "$(at 10)" "$WS" m1 claude-opus-5-6 1000000 1000000 1000000 1000000 1000000
oc_session "$DB" sdb "" "$WS" '{"id":"opus","providerID":"claude-agent"}'
oc_message "$DB" sdb assistant "$(ms_at 10)" "$(oc_data opus claude-agent 1000000 2000000 1000000 1000000 0)"
log_worker_start "$LOG" "$(at 0)" DEV-60 dev ctx_t35
log_merged "$LOG" "$(at 20)" DEV-60 60
OUT=$(usage_run)
check_jq "paired claude-agent row keeps the Claude split and is priced once" "$OUT" '(.rows | length) == 1 and .rows[0].cost.usd == 37.2 and .rows[0].cost.assumed_cache_write_tokens == 0 and .rows[0].cache_write == 2000000 and .totals.total == 5000000'

# 36. No merged pull request gives a null per-merged cost and keeps the totals estimate.
new_fix t36
F="$FIX/claude/s1.jsonl"
claude_dispatch "$F" s1 "$(at 0)" "$WS" ctx_t36
claude_assistant "$F" s1 "$(at 10)" "$WS" m1 claude-sonnet-5 0 0 0 100
log_worker_start "$LOG" "$(at 0)" DEV-61 dev ctx_t36
OUT=$(usage_run)
check_jq "no merged pull request gives null per-merged cost and a totals estimate" "$OUT" '.cost.per_merged_pr == null and .cost.totals != null and .cost.totals.all.usd == 0.001 and .cost.top_tickets == []'

# 37. No readable source gives null cost totals and an empty ticket list.
new_fix t37
rm -rf "$FIX/claude" "$DB"
OUT=$(usage_run)
check_jq "no readable source gives null cost totals and per-merged cost" "$OUT" '.cost.totals == null and .cost.per_merged_pr == null and .cost.unpriced == [] and .cost.top_tickets == [] and .cost.estimate == true'

# Bad arguments exit 2.
rc=0; usage_run --days x >/dev/null 2>&1 || rc=$?
ok "bad --days exits 2" "[ $rc = 2 ]"
rc=0; usage_run --days 00 >/dev/null 2>&1 || rc=$?
ok "zero --days exits 2" "[ $rc = 2 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
