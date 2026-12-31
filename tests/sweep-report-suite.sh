#!/bin/bash
# tests/sweep-report-suite.sh [REPO_DIR]
# Fixture suite for bin/sweep-report.sh: totals, duplicate Claude message ids, missing sources and date edges.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-sweep-report.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
H="$T/home"; SF="$H/.orca/software-factory"
mkdir -p "$H/.claude/projects/-x--orca-bots-factory-lead" "$H/.local/share/opencode" "$SF/logs"
cat > "$H/.claude/projects/-x--orca-bots-factory-lead/a.jsonl" <<'JSON'
{"type":"assistant","timestamp":"2026-12-22T00:00:00.000Z","sessionId":"s1","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":2,"cache_read_input_tokens":5,"cache_creation_input_tokens":1}}}
{"type":"assistant","timestamp":"2026-12-22T00:00:01.000Z","sessionId":"s1","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":2,"cache_read_input_tokens":5,"cache_creation_input_tokens":1}}}
{"type":"assistant","timestamp":"2026-12-22T00:00:02.000Z","sessionId":"s3","entrypoint":"opencode","message":{"id":"m4","usage":{"input_tokens":1000,"output_tokens":200,"cache_read_input_tokens":50,"cache_creation_input_tokens":10}}}
{"type":"assistant","timestamp":"2026-12-23T12:00:00.000Z","sessionId":"s2","message":{"id":"m2","usage":{"input_tokens":20,"output_tokens":3,"cache_read_input_tokens":7,"cache_creation_input_tokens":2}}}
{"type":"assistant","timestamp":"2026-12-23T23:59:59.000Z","sessionId":"s2","message":{"id":"m3","usage":{"input_tokens":30,"output_tokens":4,"cache_read_input_tokens":8,"cache_creation_input_tokens":3}}}
JSON
if command -v sqlite3 >/dev/null 2>&1; then
  sqlite3 "$H/.local/share/opencode/opencode.db" "CREATE TABLE session_v2(id text primary key, parent_id text, directory text, time_created integer);
CREATE TABLE session_message(id text primary key, session_id text, type text, seq integer, time_created integer, data text);
INSERT INTO session_v2 VALUES('o1',NULL,'/x/.orca/bots/factory-lead',1797981190000),('o2',NULL,'/x/.orca/bots/code-reviewer',1797981190000);
INSERT INTO session_message VALUES('m1','o1','assistant',1,1797981190000,'{\"tokens\":{\"input\":100,\"output\":20,\"reasoning\":2,\"cache\":{\"read\":5,\"write\":1}}}');
INSERT INTO session_message VALUES('m2','o1','assistant',2,1797981200000,'{\"tokens\":{\"input\":50,\"output\":10,\"reasoning\":0,\"cache\":{\"read\":7,\"write\":2}}}');
INSERT INTO session_message VALUES('m3','o2','assistant',1,1797981190000,'{\"tokens\":{\"input\":999,\"output\":999,\"reasoning\":0,\"cache\":{\"read\":999,\"write\":999}}}');"
fi
cat > "$SF/logs/factory.jsonl" <<'JSON'
{"time":"2026-12-22T02:00:00Z","event":"sweep_run","kind":"intake","outcome":"quiet","seconds":1,"claimed":0,"started":0}
{"time":"2026-12-22T03:00:00Z","event":"sweep_run","kind":"intake","outcome":"decision","seconds":1,"claimed":0,"started":0}
{"time":"2026-12-23T03:00:00Z","event":"sweep_run","kind":"health","outcome":"failure","seconds":1,"claimed":0,"started":0}
JSON
run() { rc=0; HOME="$H" FACTORY_SF="$SF" bash "$D/bin/sweep-report.sh" "$@" > "$T/out" 2> "$T/err" || rc=$?; }
run --since 2026-12-22 --until 2026-12-23 --json
ok "JSON has three day rows in range" "[ $rc = 0 ] && jq -e '.days|length==2' '$T/out' >/dev/null"
ok "duplicate Claude message ids count once and sessions are distinct per day" "jq -e '.days[0].claude.sessions==1 and .days[0].claude.tokens.input==10 and .days[0].claude.tokens.output==2 and .days[0].claude.tokens.cacheRead==5 and .days[0].claude.tokens.cacheWrite==1' '$T/out' >/dev/null"
ok "OpenCode-origin Claude records are excluded from the Claude totals" "jq -e '.days[0].claude.sessions==1 and .days[0].claude.tokens.input==10 and .days[0].claude.tokens.output==2' '$T/out' >/dev/null"
if command -v sqlite3 >/dev/null 2>&1; then
  ok "OpenCode Factory Lead session usage is summed from session_message and other directories ignored" "jq -e '.days[0].opencode.sessions==1 and .days[0].opencode.tokens.input==150 and .days[0].opencode.tokens.output==32 and .days[0].opencode.tokens.cacheRead==12 and .days[0].opencode.tokens.cacheWrite==3' '$T/out' >/dev/null"
else
  ok "OpenCode source absent reports not reported" "jq -e '.sources.opencode==\"not reported\"' '$T/out' >/dev/null"
fi
ok "sweep_run outcomes are grouped by day" "jq -e '.days[0].sweep_runs.quiet==1 and .days[0].sweep_runs.decision==1 and .days[1].sweep_runs.failure==1' '$T/out' >/dev/null"
ok "the last day includes a record late in the day (fixed 00:00:00 parse)" "jq -e '(.days|length)==2 and .days[1].claude.tokens.output==7 and .days[1].claude.tokens.input==50' '$T/out' >/dev/null"
run --since 2026-12-22 --until 2026-12-23
ok "text report prints the date range and totals" "grep -q 'Sweep report 2026-12-22 to 2026-12-23' '$T/out' && grep -q '2026-12-23' '$T/out'"
# missing Claude source
mv "$H/.claude" "$T/claude-off"
run --since 2026-12-22 --until 2026-12-22 --json
ok "missing Claude source says not reported, never 0" "jq -e '.sources.claude==\"not reported\" and .days[0].claude.sessions==null and .days[0].claude.status==\"not reported\"' '$T/out' >/dev/null"
run --since 2026-12-22 --until 2026-12-22
ok "missing source text says not reported" "grep -q 'not reported' '$T/out' && ! grep -q '2026-12-22  0 ' '$T/out'"
run --since bad --until 2026-12-22
ok "bad date exits 2" "[ $rc = 2 ]"
# Later entry for the same message id carries the completed usage: keep the greatest output.
mkdir -p "$T/claude-dup/-x--orca-bots-factory-lead"
cat > "$T/claude-dup/-x--orca-bots-factory-lead/a.jsonl" <<'JSON'
{"type":"assistant","timestamp":"2026-12-22T00:00:00.000Z","sessionId":"s1","message":{"id":"m5","usage":{"input_tokens":100,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-12-22T00:00:01.000Z","sessionId":"s1","message":{"id":"m5","usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
JSON
rc=0; HOME="$H" FACTORY_SF="$SF" FACTORY_CLAUDE_PROJECTS_DIR="$T/claude-dup" bash "$D/bin/sweep-report.sh" --since 2026-12-22 --until 2026-12-22 --json > "$T/out" 2> "$T/err" || rc=$?
ok "duplicate Claude message id keeps the copy with the greatest output" "[ $rc = 0 ] && jq -e '.days[0].claude.sessions==1 and .days[0].claude.tokens.input==100 and .days[0].claude.tokens.output==50' '$T/out' >/dev/null"
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
