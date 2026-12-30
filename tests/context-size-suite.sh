#!/bin/bash
# shellcheck disable=SC2034 # variables used inside the eval'd ok() assertions
# tests/context-size-suite.sh
# Stub suite for bin/context-size.sh and the limits.maxContextTokens validator rules.
# Builds a fixture log, policy, bots folder, Claude folder and sqlite3 database in a temporary folder.
set -uo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-context-size-suite.XXXXXX") || exit 2
. "$D/tests/portable.sh" || exit 2
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
SCRIPT="$D/bin/context-size.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

F="$T/fixtures"
SF="$F/sf"
LOG="$SF/logs/factory.jsonl"
POLICY="$SF/intake-policy.json"
BOTS="$F/bots"
CLAUDE="$F/claude/projects"
DB="$F/db/opencode.db"
mkdir -p "$SF/logs" "$BOTS/factory-lead-2" "$BOTS/other-bot" "$CLAUDE" "$(dirname "$DB")" "$F/worktrees" || exit 2
printf '{"name":"Factory Lead"}\n' > "$BOTS/factory-lead-2/bot.json"
printf '{"name":"Other Bot"}\n' > "$BOTS/other-bot/bot.json"
printf '{"limits":{"maxContextTokens":200000}}\n' > "$POLICY"

export FACTORY_SF="$SF"
export FACTORY_LOG="$LOG"
export FACTORY_POLICY="$POLICY"
export FACTORY_BOTS_DIR="$BOTS"
export FACTORY_CONTEXT_CLAUDE_DIR="$CLAUDE"
export FACTORY_CONTEXT_OPENCODE_DB="$DB"

NOW=$(date -u +%s)
NOW_MS=$((NOW * 1000))
MSID=0

sqlq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"; }

db_init() { # FILE
  rm -f "$1"
  sqlite3 "$1" "CREATE TABLE session_v2 (id text PRIMARY KEY, parent_id text, directory text NOT NULL, time_created integer, time_updated integer);
CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL, seq integer NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL);"
}
db_session() { # DB ID PARENT DIR
  local parent="NULL"
  [ -n "$3" ] && parent=$(sqlq "$3")
  sqlite3 "$1" "INSERT INTO session_v2(id,parent_id,directory,time_created,time_updated) VALUES($(sqlq "$2"),$parent,$(sqlq "$4"),$NOW_MS,$NOW_MS);"
}
db_msg() { # DB SESSION TYPE SEQ TIME_MS DATA
  MSID=$((MSID + 1))
  sqlite3 "$1" "INSERT INTO session_message(id,session_id,type,seq,time_created,time_updated,data) VALUES('m$MSID',$(sqlq "$2"),$(sqlq "$3"),$4,$5,$5,$(sqlq "$6"));"
}
db_dispatch() { # DB SESSION SEQ TIME_MS ID
  local data
  data=$(jq -nc --arg text "$(printf 'You are a dispatched worker.\nYour task.\n--dispatch-id %s\nSECRET_MESSAGE_TEXT' "$5")" --argjson t "$4" '{text:$text,time:{created:$t}}')
  db_msg "$1" "$2" user "$3" "$4" "$data"
}
db_user_text() { # DB SESSION SEQ TIME_MS TEXT
  local data
  data=$(jq -nc --arg text "$5" --argjson t "$4" '{text:$text,time:{created:$t}}')
  db_msg "$1" "$2" user "$3" "$4" "$data"
}
db_step() { # DB SESSION SEQ TIME_MS INPUT READ WRITE OUTPUT
  local data
  data=$(jq -nc --argjson input "$5" --argjson read "$6" --argjson write "$7" --argjson out "$8" --argjson t "$4" \
    '{agent:"test",content:"SECRET_MESSAGE_TEXT",model:{providerID:"stub",id:"model-a"},tokens:{input:$input,output:$out,reasoning:0,cache:{read:$read,write:$write}},time:{created:$t}}')
  db_msg "$1" "$2" assistant "$3" "$4" "$data"
}

cl_text_user() { # FILE TS EP TEXT [SIDECHAIN]
  jq -nc --arg ts "$2" --arg ep "$3" --arg text "$4" --argjson side "${5:-false}" \
    '{type:"user",isSidechain:$side,entrypoint:$ep,timestamp:$ts,message:{content:[{type:"text",text:$text}]}}' >> "$1"
}
cl_tool_result_user() { # FILE TS EP TEXT
  jq -nc --arg ts "$2" --arg ep "$3" --arg text "$4" \
    '{type:"user",isSidechain:false,entrypoint:$ep,timestamp:$ts,message:{content:[{type:"tool_result",content:[{type:"text",text:$text}]}]}}' >> "$1"
}
cl_assistant() { # FILE TS EP INPUT READ WRITE OUTPUT [SIDECHAIN]
  local side="false"
  [ "${8:-false}" = true ] && side=true
  jq -nc --arg ts "$2" --arg ep "$3" --argjson input "$4" --argjson read "$5" --argjson write "$6" --argjson out "$7" --argjson side "$side" \
    '{type:"assistant",isSidechain:$side,entrypoint:$ep,timestamp:$ts,message:{model:"claude-test",usage:{input_tokens:$input,cache_read_input_tokens:$read,cache_creation_input_tokens:$write,output_tokens:$out},content:[{type:"text",text:"SECRET_MESSAGE_TEXT"}]}}' >> "$1"
}
cl_dispatch_text() { # ID
  printf 'You are a dispatched worker.\nYour task.\n--dispatch-id %s\nSECRET_MESSAGE_TEXT' "$1"
}
log_worker() { # ISO ISSUE STAGE MODEL DISPATCH
  jq -nc --arg time "$1" --arg issue "$2" --arg stage "$3" --arg model "$4" --arg dispatch "$5" \
    '{time:$time,project:"P",issue:$issue,stage:$stage,result:"worker started",event:"worker_start",model:$model,dispatch:$dispatch}' >> "$LOG"
}
proj_name() {
  local resolved
  resolved=$(cd -P "$1" 2>/dev/null && pwd -P) || resolved="$1"
  printf '%s' "$resolved" | sed 's/[^A-Za-z0-9]/-/g'
}

db_init "$DB"
mkdir -p "$F/worktrees/under" "$F/worktrees/equal" "$F/worktrees/peak" "$F/worktrees/both" \
  "$F/worktrees/d" "$F/worktrees/main" \
  "$F/worktrees/child" "$F/worktrees/zero" "$F/worktrees/torn" "$F/worktrees/tool" \
  "$F/worktrees/notopen" "$F/worktrees/cl1" "$F/worktrees/srcoc" "$F/worktrees/srcccl" \
  "$CLAUDE/-worktrees/sub/sesssub/subagents" || exit 2

# OpenCode boundary and peak rows.
T_M1=$((NOW_MS - 1200000))
T_M2=$((NOW_MS - 900000))
db_session "$DB" ses_under "" "$F/worktrees/under"
db_dispatch "$DB" ses_under 5 "$T_M1" ctx_under
db_step "$DB" ses_under 10 "$T_M1" 99999 50000 50000 123456
db_session "$DB" ses_equal "" "$F/worktrees/equal"
db_dispatch "$DB" ses_equal 5 "$T_M1" ctx_equal
db_step "$DB" ses_equal 10 "$T_M1" 100000 50000 50000 999999
db_session "$DB" ses_peak "" "$F/worktrees/peak"
db_dispatch "$DB" ses_peak 5 "$T_M1" ctx_peak
db_step "$DB" ses_peak 10 "$T_M1" 210000 0 0 10
db_step "$DB" ses_peak 20 "$T_M2" 190000 0 0 10

# OpenCode run on a Claude model, also present in the Claude folder with entrypoint opencode.
db_session "$DB" ses_both "" "$F/worktrees/both"
db_dispatch "$DB" ses_both 5 "$T_M1" ctx_both
db_step "$DB" ses_both 10 "$T_M1" 123456 0 0 5
mkdir -p "$CLAUDE/-worktrees"
cl_text_user "$CLAUDE/-worktrees/dup.jsonl" "$(utc_ago 10 M)" opencode "$(cl_dispatch_text ctx_both)"
cl_assistant "$CLAUDE/-worktrees/dup.jsonl" "$(utc_ago 9 M)" opencode 999999 0 0 5

# Claude worker row.
cl_text_user "$CLAUDE/-worktrees/cl1.jsonl" "$(utc_ago 12 M)" orca "$(cl_dispatch_text ctx_cl1)"
cl_assistant "$CLAUDE/-worktrees/cl1.jsonl" "$(utc_ago 11 M)" orca 50000 50000 50000 100

# Two dispatches in one session.
db_session "$DB" ses_d "" "$F/worktrees/d"
db_dispatch "$DB" ses_d 5 "$T_M1" ctx_d1
db_step "$DB" ses_d 10 "$T_M1" 1000 0 0 0
db_step "$DB" ses_d 20 "$T_M1" 2000 0 0 0
db_dispatch "$DB" ses_d 30 "$T_M2" ctx_d2
db_step "$DB" ses_d 40 "$T_M2" 3000 0 0 0
db_step "$DB" ses_d 50 "$T_M2" 4000 0 0 0

# Dispatch id in a user message without the opening text (OpenCode and Claude) and in a tool result.
db_session "$DB" ses_tool "" "$F/worktrees/tool"
db_user_text "$DB" ses_tool 5 "$T_M1" "not an opening message --dispatch-id ctx_db_tool"
db_step "$DB" ses_tool 10 "$T_M1" 5000 0 0 0
cl_tool_result_user "$CLAUDE/-worktrees/tool.jsonl" "$(utc_ago 10 M)" orca "$(cl_dispatch_text ctx_cl_tool)"
cl_text_user "$CLAUDE/-worktrees/tool.jsonl" "$(utc_ago 9 M)" orca "plain text without the marker --dispatch-id ctx_cl_tool"
cl_assistant "$CLAUDE/-worktrees/tool.jsonl" "$(utc_ago 8 M)" orca 5000 0 0 0
cl_text_user "$CLAUDE/-worktrees/notopen.jsonl" "$(utc_ago 10 M)" orca "plain text --dispatch-id ctx_cl_notopen"
cl_assistant "$CLAUDE/-worktrees/notopen.jsonl" "$(utc_ago 9 M)" orca 5000 0 0 0

# Subagent and sidechain records are skipped.
cl_text_user "$CLAUDE/-worktrees/main.jsonl" "$(utc_ago 10 M)" orca "$(cl_dispatch_text ctx_main)"
cl_assistant "$CLAUDE/-worktrees/main.jsonl" "$(utc_ago 9 M)" orca 1000 0 0 0
cl_assistant "$CLAUDE/-worktrees/main.jsonl" "$(utc_ago 8 M)" orca 999999 0 0 0 true
cl_text_user "$CLAUDE/-worktrees/sub/sesssub/subagents/agent.jsonl" "$(utc_ago 10 M)" orca "$(cl_dispatch_text ctx_sub)"
cl_assistant "$CLAUDE/-worktrees/sub/sesssub/subagents/agent.jsonl" "$(utc_ago 9 M)" orca 888888 0 0 0
db_session "$DB" ses_child ses_parent "$F/worktrees/child"
db_dispatch "$DB" ses_child 5 "$T_M1" ctx_child
db_step "$DB" ses_child 10 "$T_M1" 777777 0 0 0

# Zero-count last step and torn last line.
db_session "$DB" ses_zero "" "$F/worktrees/zero"
db_dispatch "$DB" ses_zero 5 "$T_M1" ctx_zero
db_step "$DB" ses_zero 10 "$T_M1" 5000 0 0 0
db_step "$DB" ses_zero 20 "$T_M2" 0 0 0 1000
cl_text_user "$CLAUDE/-worktrees/torn.jsonl" "$(utc_ago 10 M)" orca "$(cl_dispatch_text ctx_torn)"
cl_assistant "$CLAUDE/-worktrees/torn.jsonl" "$(utc_ago 9 M)" orca 7000 0 0 0
printf '{"type":"assistant","isSidechain":false,"entrypoint":"orca","timestamp":"%s"' "$(utc_ago 8 M)" >> "$CLAUDE/-worktrees/torn.jsonl"

# No session and session with no step after the dispatch.
db_session "$DB" ses_nostep "" "$F/worktrees/d"
db_step "$DB" ses_nostep 1 "$T_M1" 1000 0 0 0
db_dispatch "$DB" ses_nostep 5 "$T_M1" ctx_nostep

# Source missing tests.
db_session "$DB" ses_srcoc "" "$F/worktrees/srcoc"
db_dispatch "$DB" ses_srcoc 5 "$T_M1" ctx_src_oc
db_step "$DB" ses_srcoc 10 "$T_M1" 1000 0 0 0
cl_text_user "$CLAUDE/-worktrees/srcccl.jsonl" "$(utc_ago 10 M)" orca "$(cl_dispatch_text ctx_src_cl)"
cl_assistant "$CLAUDE/-worktrees/srcccl.jsonl" "$(utc_ago 9 M)" orca 2000 0 0 0

# Old run for --days and --dispatch.
OLD_ISO=$(utc_ago 10 d)
OLD_MS=$(( $(iso_epoch "$OLD_ISO") * 1000 ))
db_session "$DB" ses_old "" "$F/worktrees/old"
db_dispatch "$DB" ses_old 5 "$OLD_MS" ctx_old
db_step "$DB" ses_old 10 "$OLD_MS" 1000 0 0 0

# Long dispatch id (ctx_ plus 48 letters) for OpenCode matching.
LONG_DISPATCH="ctx_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
db_session "$DB" ses_long "" "$F/worktrees/under"
db_dispatch "$DB" ses_long 5 "$T_M1" "$LONG_DISPATCH"
db_step "$DB" ses_long 10 "$T_M1" 12345 0 0 0

# Factory Lead chats in both sources, plus another bot that must not be listed.
LEAD_DIR="$BOTS/factory-lead-2"
OTHER_DIR="$BOTS/other-bot"
LEAD_PROJ=$(proj_name "$LEAD_DIR")
OTHER_PROJ=$(proj_name "$OTHER_DIR")
mkdir -p "$CLAUDE/$LEAD_PROJ" "$CLAUDE/$OTHER_PROJ"
db_session "$DB" ses_lead_oc "" "$LEAD_DIR"
db_step "$DB" ses_lead_oc 10 "$T_M1" 90000 0 0 0
db_step "$DB" ses_lead_oc 20 "$T_M1" 50000 50000 50000 0
db_step "$DB" ses_lead_oc 30 "$T_M2" 60000 60000 0 0
db_session "$DB" ses_lead_other "" "$OTHER_DIR"
db_step "$DB" ses_lead_other 10 "$T_M1" 999999 0 0 0
cl_assistant "$CLAUDE/$LEAD_PROJ/lead-cl.jsonl" "$(utc_ago 15 M)" orca 80000 0 0 0
cl_assistant "$CLAUDE/$LEAD_PROJ/lead-cl.jsonl" "$(utc_ago 14 M)" orca 60000 50000 0 0
cl_assistant "$CLAUDE/$LEAD_PROJ/lead-cl.jsonl" "$(utc_ago 13 M)" orca 999999 0 0 0 true
cl_assistant "$CLAUDE/$OTHER_PROJ/other-lead.jsonl" "$(utc_ago 13 M)" orca 888888 0 0 0
cl_assistant "$CLAUDE/$LEAD_PROJ/lead-old.jsonl" "$(utc_ago 10 d)" orca 777777 0 0 0

# Worker starts in the log.
log_worker "$(utc_ago 20 M)" DEV-1 dev opencode-go/model-a ctx_under
log_worker "$(utc_ago 19 M)" DEV-2 dev opencode-go/model-a ctx_equal
log_worker "$(utc_ago 18 M)" DEV-3 dev opencode-go/model-a ctx_peak
log_worker "$(utc_ago 17 M)" DEV-4 dev opencode/anthropic/claude-sonnet ctx_both
log_worker "$(utc_ago 16 M)" DEV-5 dev claude/claude-sonnet ctx_cl1
log_worker "$(utc_ago 15 M)" DEV-6 dev opencode-go/model-a ctx_d1
log_worker "$(utc_ago 14 M)" DEV-7 dev opencode-go/model-a ctx_d2
log_worker "$(utc_ago 13 M)" DEV-8 dev opencode-go/model-a ctx_db_tool
log_worker "$(utc_ago 12 M)" DEV-9 dev claude/claude-sonnet ctx_cl_tool
log_worker "$(utc_ago 11 M)" DEV-10 dev claude/claude-sonnet ctx_cl_notopen
log_worker "$(utc_ago 10 M)" DEV-11 dev claude/claude-sonnet ctx_main
log_worker "$(utc_ago 9 M)" DEV-12 dev claude/claude-sonnet ctx_sub
log_worker "$(utc_ago 8 M)" DEV-13 dev opencode-go/model-a ctx_child
log_worker "$(utc_ago 7 M)" DEV-14 dev opencode-go/model-a ctx_zero
log_worker "$(utc_ago 6 M)" DEV-15 dev claude/claude-sonnet ctx_torn
log_worker "$(utc_ago 5 M)" DEV-16 dev opencode-go/model-a ctx_nosession
log_worker "$(utc_ago 4 M)" DEV-17 dev opencode-go/model-a ctx_nostep
log_worker "$OLD_ISO" DEV-18 dev opencode-go/model-a ctx_old
log_worker "$(utc_ago 3 M)" DEV-19 dev opencode-go/model-a ctx_src_oc
log_worker "$(utc_ago 2 M)" DEV-20 dev claude/claude-sonnet ctx_src_cl
log_worker "$(utc_ago 1 M)" DEV-21 dev opencode-go/model-a "$LONG_DISPATCH"

FIXTURES_BEFORE=$(tree_stat "$F")

# 1. Limit setting defaults and validation.
for bad in 0 -1 1.5 '"200000"' null; do
  jq -n --argjson v "$bad" '{limits:{maxContextTokens:$v}}' > "$T/bad-limit.json"
  rc=0; out=$(FACTORY_POLICY="$T/bad-limit.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
  ok "invalid maxContextTokens $bad gives 200000 from default" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 200000 and .limitSource == \"default\"' >/dev/null"
done
printf '{}\n' > "$T/no-key.json"
rc=0; out=$(FACTORY_POLICY="$T/no-key.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
ok "a policy without maxContextTokens gives 200000 from default" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 200000 and .limitSource == \"default\"' >/dev/null"
rc=0; out=$(FACTORY_POLICY="$T/does-not-exist.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
ok "a missing policy gives 200000 from default" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 200000 and .limitSource == \"default\"' >/dev/null"
printf '{"limits":{"maxContextTokens":250000}}\n' > "$T/valid-limit.json"
rc=0; out=$(FACTORY_POLICY="$T/valid-limit.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
ok "a valid maxContextTokens is used from policy" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 250000 and .limitSource == \"policy\"' >/dev/null"
printf '{"limits":{"maxContextTokens":2e5}}\n' > "$T/exponent-limit.json"
rc=0; out=$(FACTORY_POLICY="$T/exponent-limit.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
ok "an exponent-form maxContextTokens is used from policy" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 200000 and .limitSource == \"policy\"' >/dev/null"
printf '{"limits":{"maxContextTokens":3e5}}\n' > "$T/exponent-limit-2.json"
rc=0; out=$(FACTORY_POLICY="$T/exponent-limit-2.json" bash "$SCRIPT" --days 1 --json 2>/dev/null) || rc=$?
ok "an exponent-form maxContextTokens 3e5 applies 300000" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.limit == 300000 and .limitSource == \"policy\"' >/dev/null"

# Base report for the rest of the cases.
rc=0; bash "$SCRIPT" --days 1 --json > "$T/base.json" 2> "$T/base.err" || rc=$?
ok "the base JSON report exits 0" "[ $rc = 0 ]"
ok "the base report uses the policy limit" "jq -e '.limit == 200000 and .limitSource == \"policy\" and .days == 1' '$T/base.json' >/dev/null"
ok "both sources are ok and complete" "jq -e '.complete == true and ([.sources[] | .status] | all(. == \"ok\")) and ([.sources[] | .message] | all(. == null))' '$T/base.json' >/dev/null"

# 2. Boundary at 200000 and output tokens ignored.
ok "199999 is not over the limit" "jq -e '[.workers[] | select(.dispatch == \"ctx_under\")] | length == 1 and .[0].tokens == 199999 and .[0].over == false and .[0].reason == null' '$T/base.json' >/dev/null"
ok "200000 is over the limit and output tokens do not change the size" "jq -e '[.workers[] | select(.dispatch == \"ctx_equal\")] | length == 1 and .[0].tokens == 200000 and .[0].over == true' '$T/base.json' >/dev/null"

# 3. Peak above the limit is not over when the latest step is below.
ok "a run that peaked above and dropped is not over and shows its peak" "jq -e '[.workers[] | select(.dispatch == \"ctx_peak\")] | length == 1 and .[0].tokens == 190000 and .[0].peak == 210000 and .[0].over == false' '$T/base.json' >/dev/null"

# 4. OpenCode on a Claude model in both sources gives one row.
ok "an OpenCode run on a Claude model in both sources gives one row" "jq -e '[.workers[] | select(.dispatch == \"ctx_both\")] | length == 1 and .[0].source == \"opencode\" and .[0].tokens == 123456' '$T/base.json' >/dev/null"

# 5. Claude worker row.
ok "a claude/ worker is read from the Claude folder" "jq -e '[.workers[] | select(.dispatch == \"ctx_cl1\")] | length == 1 and .[0].source == \"claude\" and .[0].tokens == 150000' '$T/base.json' >/dev/null"
ok "a long OpenCode dispatch id is matched without truncation" "jq -e '[.workers[] | select(.dispatch == \"$LONG_DISPATCH\")] | length == 1 and .[0].tokens == 12345 and .[0].reason == null' '$T/base.json' >/dev/null"

# 6. Two dispatches in one session.
ok "two dispatches in one session each get their own last step" "jq -e '([.workers[] | select(.dispatch == \"ctx_d1\")][0].tokens == 2000) and ([.workers[] | select(.dispatch == \"ctx_d2\")][0].tokens == 4000)' '$T/base.json' >/dev/null"

# 7. Tool results and messages without the opening text.
ok "a dispatch id in a user message without the opening text is not matched in the database" "jq -e '[.workers[] | select(.dispatch == \"ctx_db_tool\")][0].reason == \"no-session\"' '$T/base.json' >/dev/null"
ok "a dispatch id in a tool result or without the opening text is not matched in Claude files" "jq -e '([.workers[] | select(.dispatch == \"ctx_cl_tool\")][0].reason == \"no-session\") and ([.workers[] | select(.dispatch == \"ctx_cl_notopen\")][0].reason == \"no-session\")' '$T/base.json' >/dev/null"

# 8. Subagent records do not count.
ok "isSidechain and subagents/ records do not count" "jq -e '([.workers[] | select(.dispatch == \"ctx_main\")][0].tokens == 1000) and ([.workers[] | select(.dispatch == \"ctx_sub\")][0].reason == \"no-session\")' '$T/base.json' >/dev/null"
ok "a child database session does not count" "jq -e '[.workers[] | select(.dispatch == \"ctx_child\")][0].reason == \"no-session\"' '$T/base.json' >/dev/null"

# 9. Zero-count last step and torn last line.
ok "a zero-count last step is skipped" "jq -e '[.workers[] | select(.dispatch == \"ctx_zero\")][0].tokens == 5000' '$T/base.json' >/dev/null"
ok "a torn last line is ignored" "jq -e '[.workers[] | select(.dispatch == \"ctx_torn\")][0].tokens == 7000' '$T/base.json' >/dev/null"

# 10. Lead chats in both sources, other bot not listed.
ok "Factory Lead chats are found in both sources" "jq -e '([.leads[] | select(.source == \"opencode\" and .bot == \"factory-lead-2\" and .session == \"ses_lead_oc\")][0] | .tokens == 120000 and .peak == 150000 and .over == false) and ([.leads[] | select(.source == \"claude\" and .bot == \"factory-lead-2\" and .session == \"lead-cl\")][0] | .tokens == 110000 and .peak == 110000 and .over == false)' '$T/base.json' >/dev/null"
ok "another bot's chat is not listed" "jq -e '([.leads[] | select(.bot == \"other-bot\")] | length == 0) and ([.leads[] | select(.session == \"ses_lead_other\" or .session == \"other-lead\")] | length == 0)' '$T/base.json' >/dev/null"

# 11. Window and dispatch options.
ok "--days leaves out an older worker run and older lead step" "jq -e '([.workers[] | select(.dispatch == \"ctx_old\")] | length == 0) and ([.leads[] | select(.session == \"lead-old\")] | length == 0)' '$T/base.json' >/dev/null"
rc=0; bash "$SCRIPT" --dispatch ctx_old --json > "$T/old.json" 2> "$T/old.err" || rc=$?
ok "--dispatch finds an old run and returns no leads" "[ $rc = 0 ] && jq -e '.days == null and (.leads | length) == 0 and ([.workers[] | select(.dispatch == \"ctx_old\")][0].tokens == 1000)' '$T/old.json' >/dev/null"
rc=0; bash "$SCRIPT" --dispatch ctx_unknown --json > "$T/unknown.out" 2> "$T/unknown.err" || rc=$?
ok "an unknown dispatch id exits 2" "[ $rc = 2 ]"

# 12. Missing and unreadable sources are named, incomplete and null.
rc=0; FACTORY_CONTEXT_CLAUDE_DIR="$T/no-such-claude" bash "$SCRIPT" --days 1 --json > "$T/nocl.json" 2>/dev/null || rc=$?
ok "a missing Claude folder is named, incomplete and gives null sizes" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"missing\" and .message != null) and ([.workers[] | select(.dispatch == \"ctx_src_cl\")][0] | .tokens == null and .peak == null and .at == null and .over == null and .reason == \"source-unreadable\") and ([.workers[] | select(.dispatch == \"ctx_src_oc\")][0].tokens == 1000)' '$T/nocl.json' >/dev/null"
rc=0; FACTORY_CONTEXT_OPENCODE_DB="$T/no-such.db" bash "$SCRIPT" --days 1 --json > "$T/nodb.json" 2>/dev/null || rc=$?
ok "a missing database is named, incomplete and gives null sizes" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"opencode\")][0].status == \"missing\") and ([.workers[] | select(.dispatch == \"ctx_src_oc\")][0] | .tokens == null and .peak == null and .at == null and .over == null and .reason == \"source-unreadable\") and ([.workers[] | select(.dispatch == \"ctx_src_cl\")][0].tokens == 2000)' '$T/nodb.json' >/dev/null"
printf 'not a sqlite database\n' > "$T/corrupt.db"
rc=0; FACTORY_CONTEXT_OPENCODE_DB="$T/corrupt.db" bash "$SCRIPT" --days 1 --json > "$T/corrupt.json" 2>/dev/null || rc=$?
ok "a corrupt database is named, incomplete and gives null sizes" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"opencode\")][0].status == \"unreadable\" and ([.sources[] | select(.name == \"opencode\")][0].message != null)) and ([.workers[] | select(.dispatch == \"ctx_src_oc\")][0] | .tokens == null and .over == null and .reason == \"source-unreadable\")' '$T/corrupt.json' >/dev/null"
sqlite3 "$T/empty.db" "CREATE TABLE x(a);"
rc=0; FACTORY_CONTEXT_OPENCODE_DB="$T/empty.db" bash "$SCRIPT" --days 1 --json > "$T/empty.json" 2>/dev/null || rc=$?
ok "a table-less database is named, incomplete and gives null sizes" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"opencode\")][0].status == \"unreadable\") and ([.workers[] | select(.dispatch == \"ctx_src_oc\")][0] | .tokens == null and .over == null and .reason == \"source-unreadable\")' '$T/empty.json' >/dev/null"
mkdir -p "$T/no-sqlite-bin"
for c in jq mktemp date sed grep find xargs tr sort touch rm basename cat mv; do
  p=$(command -v "$c" 2>/dev/null) || continue
  ln -sf "$p" "$T/no-sqlite-bin/$c"
done
rm -f "$T/no-sqlite-bin/sqlite3"
rc=0; PATH="$T/no-sqlite-bin" /bin/bash "$SCRIPT" --days 1 --json > "$T/nosqlite.json" 2> "$T/nosqlite.err" || rc=$?
ok "no sqlite3 on PATH is named, incomplete and gives null sizes" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"opencode\")][0].status == \"unreadable\" and ([.sources[] | select(.name == \"opencode\")][0].message | test(\"sqlite3\"))) and ([.workers[] | select(.dispatch == \"ctx_src_oc\")][0] | .tokens == null and .over == null and .reason == \"source-unreadable\")' '$T/nosqlite.json' >/dev/null"

mkdir -p "$T/sqlite-stdin-bin"
REAL_SQLITE=$(command -v sqlite3)
cat > "$T/sqlite-stdin-bin/sqlite3" <<SH
#!/bin/bash
for a in "\$@"; do
  case "\$a" in *SELECT*) echo "SQL passed as an argument" >&2; exit 3;; esac
done
exec "$REAL_SQLITE" "\$@"
SH
chmod +x "$T/sqlite-stdin-bin/sqlite3"
rc=0; PATH="$T/sqlite-stdin-bin:$PATH" bash "$SCRIPT" --days 1 --json > "$T/sqlite-stdin.json" 2>/dev/null || rc=$?
ok "the OpenCode SQL is passed to sqlite3 on stdin" "[ $rc = 0 ] && jq -e '.complete == true and ([.workers[] | select(.dispatch == \"ctx_under\")][0].tokens == 199999)' '$T/sqlite-stdin.json' >/dev/null"

# Invalid OpenCode step rows keep their run and report it source-unreadable.
BAD_DB="$T/invalid-steps.db"
db_init "$BAD_DB"
db_session "$BAD_DB" ses_bad "" "$F/worktrees/under"
db_dispatch "$BAD_DB" ses_bad 5 "$T_M1" ctx_bad
db_step "$BAD_DB" ses_bad 10 "$T_M1" 5000 0 0 0
db_msg "$BAD_DB" ses_bad assistant 20 "$T_M1" '{"tokens":{"input":300000'
db_session "$BAD_DB" ses_good "" "$F/worktrees/equal"
db_dispatch "$BAD_DB" ses_good 5 "$T_M1" ctx_good
db_step "$BAD_DB" ses_good 10 "$T_M1" 1000 0 0 0
db_session "$BAD_DB" ses_bad_lead "" "$LEAD_DIR"
db_msg "$BAD_DB" ses_bad_lead assistant 10 "$T_M1" '{"tokens":'
INVALID_LOG="$T/invalid-log.jsonl"
: > "$INVALID_LOG"
printf '{"time":"%s","project":"P","issue":"DEV-90","stage":"dev","result":"worker started","event":"worker_start","model":"opencode-go/model-a","dispatch":"ctx_bad"}\n' "$(utc_ago 10 M)" >> "$INVALID_LOG"
printf '{"time":"%s","project":"P","issue":"DEV-91","stage":"dev","result":"worker started","event":"worker_start","model":"opencode-go/model-a","dispatch":"ctx_good"}\n' "$(utc_ago 10 M)" >> "$INVALID_LOG"
rc=0; FACTORY_CONTEXT_OPENCODE_DB="$BAD_DB" FACTORY_LOG="$INVALID_LOG" bash "$SCRIPT" --days 1 --json > "$T/invalid-steps.json" 2>/dev/null || rc=$?
ok "an invalid OpenCode step marks its owning run source-unreadable, not an earlier step" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"opencode\")][0] | .status == \"partial\" and .message != null) and ([.workers[] | select(.dispatch == \"ctx_bad\")][0] | .tokens == null and .peak == null and .at == null and .over == null and .reason == \"source-unreadable\") and ([.workers[] | select(.dispatch == \"ctx_good\")][0].tokens == 1000)' '$T/invalid-steps.json' >/dev/null"
ok "an invalid OpenCode step marks its owning lead chat not measured" "jq -e '.leads | map(select(.session == \"ses_bad_lead\")) | length == 1 and .[0].tokens == null and .[0].over == null and .[0].reason == \"source-unreadable\"' '$T/invalid-steps.json' >/dev/null"

# 13. Reasons.
ok "a logged run with no session is no-session and one with no step is no-step" "jq -e '([.workers[] | select(.dispatch == \"ctx_nosession\")][0] | .reason == \"no-session\" and .tokens == null and .over == null) and ([.workers[] | select(.dispatch == \"ctx_nostep\")][0] | .reason == \"no-step\" and .tokens == null and .over == null)' '$T/base.json' >/dev/null"

# 14. Arguments.
rc=0; bash "$SCRIPT" --days 0 >/dev/null 2>&1 || rc=$?; ok "--days 0 exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --days -1 >/dev/null 2>&1 || rc=$?; ok "--days -1 exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --days abc >/dev/null 2>&1 || rc=$?; ok "--days abc exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --days >/dev/null 2>&1 || rc=$?; ok "--days without a value exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --dispatch >/dev/null 2>&1 || rc=$?; ok "--dispatch without a value exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --dispatch= >/dev/null 2>&1 || rc=$?; ok "--dispatch= with an empty value exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --dispatch "" >/dev/null 2>&1 || rc=$?; ok "--dispatch with an empty value exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --bogus >/dev/null 2>&1 || rc=$?; ok "an unknown option exits 2" "[ $rc = 2 ]"
rc=0; bash "$SCRIPT" --help >/dev/null 2>&1 || rc=$?; ok "--help exits 0" "[ $rc = 0 ]"

# 15. Output privacy and fixtures unchanged.
rc=0; bash "$SCRIPT" --days 1 > "$T/base.txt" 2> "$T/base-txt.err" || rc=$?
ok "the text report lists the limit source and measured counts" "[ $rc = 0 ] && grep -q 'Context size limit: 200000 (from policy)' '$T/base.txt' && grep -q 'Workers: .* measured, .* at or over the limit, .* not measured' '$T/base.txt' && grep -q 'Lead chats: .* measured, .* at or over the limit, .* not measured' '$T/base.txt'"
ok "the text report lists only over-limit rows, largest first" "grep -q '  ctx_equal DEV-2 dev opencode latest 200000 peak 200000' '$T/base.txt' && ! grep -q 'ctx_under' '$T/base.txt' && [ \"\$(grep -c '^  ctx_' '$T/base.txt')\" = 1 ]"
ok "neither output contains message text or a full fixture path" "! grep -qF 'SECRET_MESSAGE_TEXT' '$T/base.txt' '$T/base.json' && ! grep -qF '$F' '$T/base.txt' '$T/base.json'"
FIXTURES_AFTER=$(tree_stat "$F")
ok "the fixture files are unchanged after a run" "[ \"\$FIXTURES_BEFORE\" = \"\$FIXTURES_AFTER\" ]"

# 16. Validator rules for limits.maxContextTokens.
V="$T/validator"
mkdir -p "$V"
BASE_POLICY='{"version":1,"enabled":false,"linear":{"teams":["ENG"],"projects":["P"],"eligibleStates":["Todo"],"claimState":"In Progress","onlyIssues":[]},"repositories":{"P":{"path":"/tmp/repo","github":"o/r","baseBranch":"main","checksRe":"^ci$","requiredCheckCount":1}},"merge":{"allowBotMerge":false,"method":"squash","mode":"onApproval","requiredCheckCount":1,"requires":["ci-passing"]},"limits":{"maxConcurrentImplementations":1,"maxRemediationAttempts":3,"stageTimeoutMinutes":45}}'
printf '%s\n' "$BASE_POLICY" > "$V/missing.json"
rc=0; out=$(bash "$D/bin/validate-policy.sh" "$V/missing.json" --offline 2>&1) || rc=$?
ok "validator passes a missing maxContextTokens key" "[ $rc = 0 ] && printf '%s' \"\$out\" | grep -q '^PASS  limits.maxContextTokens, when present, is a whole number of at least 1$'"
jq '.limits.maxContextTokens=200000' "$V/missing.json" > "$V/ok.json"
rc=0; out=$(bash "$D/bin/validate-policy.sh" "$V/ok.json" --offline 2>&1) || rc=$?
ok "validator passes maxContextTokens 200000" "[ $rc = 0 ] && printf '%s' \"\$out\" | grep -q '^PASS  limits.maxContextTokens, when present, is at least 100000$'"
jq '.limits.maxContextTokens=50000' "$V/missing.json" > "$V/low.json"
rc=0; out=$(bash "$D/bin/validate-policy.sh" "$V/low.json" --offline 2>&1) || rc=$?
ok "validator warns on maxContextTokens 50000" "[ $rc = 0 ] && printf '%s' \"\$out\" | grep -q '^WARN  limits.maxContextTokens, when present, is at least 100000$' && ! printf '%s' \"\$out\" | grep -q '^FAIL  limits.maxContextTokens'"
for bad in 0 1.5 '"200000"'; do
  jq --argjson v "$bad" '.limits.maxContextTokens=$v' "$V/missing.json" > "$V/bad.json"
  rc=0; out=$(bash "$D/bin/validate-policy.sh" "$V/bad.json" --offline 2>&1) || rc=$?
  ok "validator fails on maxContextTokens $bad" "[ $rc = 1 ] && printf '%s' \"\$out\" | grep -q '^FAIL  limits.maxContextTokens, when present, is a whole number of at least 1$'"
done

# 17. Unreadable inputs are named, never silently skipped.
CL_W="$CLAUDE/-worktrees/cl1.jsonl"
chmod 000 "$CL_W"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-worker-file.json" 2>/dev/null || rc=$?
chmod 644 "$CL_W"
ok "an unreadable Claude worker file makes claude partial and keeps readable workers" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"partial\" and .message != null) and ([.workers[] | select(.dispatch == \"ctx_cl1\")][0] | .tokens == null and .over == null and .reason == \"source-unreadable\") and ([.workers[] | select(.dispatch == \"ctx_main\")][0].tokens == 1000)' '$T/unreadable-worker-file.json' >/dev/null"

mkdir -p "$T/vanish-jq-bin"
REAL_JQ=$(command -v jq)
cat > "$T/vanish-jq-bin/jq" <<SH
#!/bin/bash
for a in "\$@"; do
  case "\$a" in
    *claude_worker.jq) [ -f "\${VANISH_FILE:-/nonexistent}" ] && rm -f "\$VANISH_FILE";;
  esac
done
exec "$REAL_JQ" "\$@"
SH
chmod +x "$T/vanish-jq-bin/jq"
cp "$CL_W" "$T/cl1.backup"
rc=0; VANISH_FILE="$CL_W" PATH="$T/vanish-jq-bin:$PATH" bash "$SCRIPT" --days 1 --json > "$T/vanish-worker-file.json" 2>/dev/null || rc=$?
cp "$T/cl1.backup" "$CL_W"
ok "a Claude worker file that disappears before jq makes claude partial" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"partial\" and .message != null) and ([.workers[] | select(.dispatch == \"ctx_main\")][0].tokens == 1000)' '$T/vanish-worker-file.json' >/dev/null"

chmod 000 "$CLAUDE/-worktrees"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-worker-dir.json" 2>/dev/null || rc=$?
chmod 755 "$CLAUDE/-worktrees"
ok "an unreadable Claude worker project folder makes claude partial and reports source-unreadable" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"partial\" and .message != null) and ([.workers[] | select(.dispatch == \"ctx_cl1\")][0] | .tokens == null and .over == null and .reason == \"source-unreadable\")' '$T/unreadable-worker-dir.json' >/dev/null"

chmod 000 "$CLAUDE/$LEAD_PROJ"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-lead-dir.json" 2>/dev/null || rc=$?
chmod 755 "$CLAUDE/$LEAD_PROJ"
ok "an unreadable Claude Lead project folder makes claude partial and is named" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"partial\" and .message != null) and ([.leads[] | select(.session == \"lead-cl\")] | length == 0) and ([.leads[] | select(.session == \"ses_lead_oc\")][0].tokens == 120000)' '$T/unreadable-lead-dir.json' >/dev/null"

chmod 000 "$CLAUDE/$LEAD_PROJ/lead-cl.jsonl"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-lead-file.json" 2> "$T/unreadable-lead-file.err" || rc=$?
chmod 644 "$CLAUDE/$LEAD_PROJ/lead-cl.jsonl"
ok "an unreadable Claude Lead file makes claude partial and reports the readable chat" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.name == \"claude\")][0] | .status == \"partial\" and .message != null) and ([.leads[] | select(.session == \"lead-cl\")] | length == 0) and ([.leads[] | select(.session == \"ses_lead_oc\")][0].tokens == 120000)' '$T/unreadable-lead-file.json' >/dev/null"

chmod 000 "$BOTS/factory-lead-2/bot.json"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-bot.json" 2>/dev/null || rc=$?
chmod 644 "$BOTS/factory-lead-2/bot.json"
ok "an unreadable Lead bot.json makes both sources partial and is named" "[ $rc = 0 ] && jq -e '.complete == false and ([.sources[] | select(.status == \"partial\" and .message != null)] | length == 2)' '$T/unreadable-bot.json' >/dev/null"

chmod 000 "$LOG"
rc=0; bash "$SCRIPT" --days 1 --json > "$T/unreadable-log.json" 2> "$T/unreadable-log.err" || rc=$?
chmod 644 "$LOG"
ok "an unreadable factory log exits 2 with an error" "[ $rc = 2 ] && grep -q 'factory log' '$T/unreadable-log.err'"
rc=0; FACTORY_LOG="$T/no-such-log.jsonl" bash "$SCRIPT" --days 1 --json > "$T/missing-log.json" 2> "$T/missing-log.err" || rc=$?
ok "a missing factory log exits 2 with an error" "[ $rc = 2 ] && grep -q 'factory log' '$T/missing-log.err'"

# 18. Many Claude dispatch ids are matched from a pattern file, not one argument.
MANY_LOG="$T/many-ids-log.jsonl"
MANY_TS=$(utc_ago 10 M)
{
  printf '{"time":"%s","project":"P","issue":"DEV-900","stage":"dev","result":"worker started","event":"worker_start","model":"claude/claude-sonnet","dispatch":"ctx_main"}\n' "$MANY_TS"
  i=0
  while [ "$i" -lt 5000 ]; do
    printf '{"time":"%s","project":"P","issue":"DEV-9%03d","stage":"dev","result":"worker started","event":"worker_start","model":"claude/claude-sonnet","dispatch":"ctx_many_%05d"}\n' "$MANY_TS" "$i" "$i"
    i=$((i + 1))
  done
} > "$MANY_LOG"
rc=0; FACTORY_LOG="$MANY_LOG" bash "$SCRIPT" --days 1 --json > "$T/many-ids.json" 2> "$T/many-ids.err" || rc=$?
ok "many Claude dispatch ids are matched without a large grep argument" "[ $rc = 0 ] && jq -e '.complete == true and ([.sources[] | select(.name == \"claude\")][0].status == \"ok\") and ([.workers[] | select(.dispatch == \"ctx_main\")][0].tokens == 1000) and (.workers | length) == 5001' '$T/many-ids.json' >/dev/null"

# 19. A failed jq call exits 2 instead of being replaced by an empty list.
mkdir -p "$T/fail-jq-bin"
REAL_JQ=$(command -v jq)
cat > "$T/fail-jq-bin/jq" <<SH
#!/bin/bash
for a in "\$@"; do
  if [ -n "\${FAIL_JQ_MATCH:-}" ]; then
    case "\$a" in *"\$FAIL_JQ_MATCH"*) echo "simulated jq failure" >&2; exit 5;; esac
  fi
done
exec "$REAL_JQ" "\$@"
SH
chmod +x "$T/fail-jq-bin/jq"
rc=0; FAIL_JQ_MATCH=--slurpfile PATH="$T/fail-jq-bin:$PATH" bash "$SCRIPT" --days 1 --json > "$T/jq-fail-workers.out" 2> "$T/jq-fail-workers.err" || rc=$?
ok "a failed jq call for target sessions exits 2" "[ $rc = 2 ] && grep -q 'jq failed' '$T/jq-fail-workers.err' && [ ! -s '$T/jq-fail-workers.out' ]"
rc=0; FAIL_JQ_MATCH='select(.kind == "step")' PATH="$T/fail-jq-bin:$PATH" bash "$SCRIPT" --days 1 --json > "$T/jq-fail-steps.out" 2> "$T/jq-fail-steps.err" || rc=$?
ok "a failed jq call splitting Claude steps exits 2" "[ $rc = 2 ] && grep -q 'jq failed' '$T/jq-fail-steps.err' && [ ! -s '$T/jq-fail-steps.out' ]"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
