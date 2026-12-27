#!/bin/bash
# tests/ticket-detail-suite.sh [REPO_DIR]
# Tests bin/ticket-detail.sh --json on invented fixture installs: two repositories with one key,
# registered project names, old and new claim layouts, session history, claim-only dispatches,
# Orca running states and failures, review rounds and findings, text limits and paths, errors,
# read-only behavior, scratch cleanup and the documented contract.
# Uses a fake HOME and a stub orca on PATH. Never touches real ~/.orca or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-ticket-detail-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/scratchbase"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export TMPDIR="$T/scratchbase"
TD="$D/bin/ticket-detail.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
okj() { if jq -e "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
if [ "$1 $2" = "orchestration worker-show" ]; then
  disp=$4
  if [ -n "${STUB_ORCA_SLOW_DISPATCH:-}" ] && [ "$disp" = "$STUB_ORCA_SLOW_DISPATCH" ]; then
    sleep "${STUB_ORCA_SLEEP:-3}"
  fi
  if [ -n "${STUB_ORCA_WORKER_MAP:-}" ]; then
    resp=$(printf '%s' "$STUB_ORCA_WORKER_MAP" | jq -c --arg d "$disp" '.[$d] // empty' 2>/dev/null)
    if [ -n "$resp" ]; then
      printf '%s\n' "$resp"
      if printf '%s' "$resp" | jq -e '.ok == false' >/dev/null 2>&1; then exit 1; fi
      exit 0
    fi
  fi
  printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
  exit 0
fi
exit 0
EOF
chmod +x "$T/stub/orca"
export STUB_LOG="$T/log/calls"
: > "$STUB_LOG"
unset STUB_ORCA_SLOW_DISPATCH STUB_ORCA_SLEEP STUB_ORCA_WORKER_MAP

write_policy() { # DIR
  local dir=$1
  mkdir -p "$dir"
  cat > "$dir/intake-policy.json" <<'EOF'
{
  "enabled": true,
  "linear": {"projects": ["Alpha App", "Beta App"]},
  "repositories": {
    "Alpha App": {"github": "acme/alpha", "slug": "alpha"},
    "Beta App": {"github": "acme/beta", "slug": "beta"}
  }
}
EOF
}

new_sf() { # NAME -> sets FX
  FX="$T/$1"
  write_policy "$FX"
}

put_claim() { # SF SLUG KEY JSON
  local sf=$1 slug=$2 key=$3 json=$4
  mkdir -p "$sf/state/claims/$slug/$key"
  printf '%s\n' "$json" > "$sf/state/claims/$slug/$key/state.json"
}

put_old_claim() { # SF KEY JSON
  local sf=$1 key=$2 json=$3
  mkdir -p "$sf/state/claims/$key"
  printf '%s\n' "$json" > "$sf/state/claims/$key/state.json"
}

add_log() { # SF JSON
  local sf=$1 line=$2
  mkdir -p "$sf/logs"
  printf '%s\n' "$line" >> "$sf/logs/factory.jsonl"
}

log_start() { # TIME PROJECT KEY STAGE MODEL DISPATCH
  jq -nc --arg t "$1" --arg p "$2" --arg k "$3" --arg s "$4" --arg m "$5" --arg d "$6" '
    {time: $t, project: $p, issue: $k, stage: $s, result: "worker started",
     event: "worker_start", model: $m, dispatch: $d}
  '
}

run_td() { # SF KEY [EXTRA...]
  local sf=$1 key=$2; shift 2
  "$TD" "$key" --json --sf "$sf" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

snapshot() { # DIR
  tree_stat "$1" | shasum | cut -c1-16
}

check_shape() { # LABEL FILE
  local L=$1 F=$2
  okj "$L: valid JSON object with exact top-level keys" 'type == "object" and keys == ["error","generatedAt","issue","kind","remote","repository","review","schemaVersion","sessionHistory","sessions","sessionsOmitted","sources","stage"]' "$F"
  okj "$L: schemaVersion 1 and error null" '.schemaVersion == 1 and .error == null' "$F"
  okj "$L: remote is null without --remote" '.remote == null' "$F"
  okj "$L: issue is a key string and kind is impl or idea" '(.issue | type == "string" and test("^[A-Za-z0-9]+-[0-9]+$")) and (.kind == "impl" or .kind == "idea")' "$F"
  okj "$L: sessions rows match documented keys" '.sessions | type == "array" and all(.[]; type == "object" and keys == ["dispatchId","model","role","running","source","stage","startedAt"])' "$F"
  okj "$L: sessionHistory keys match documented set" '.sessionHistory | type == "object" and keys == ["message","state"]' "$F"
  okj "$L: review is null or has documented keys" '.review == null or (.review | type == "object" and keys == ["findings","findingsOmitted","pr","rounds","roundsOmitted","stopped"])' "$F"
  okj "$L: review rounds match documented keys" '.review == null or (.review.rounds | type == "array" and all(.[]; type == "object" and keys == ["at","blocking","count","head","new","repeated","round","verdict"]))' "$F"
  okj "$L: review findings match documented keys" '.review == null or (.review.findings | type == "array" and all(.[]; type == "object" and keys == ["answer","answerShortened","blocking","firstRound","id","lastRound","note","noteShortened","status","text","textShortened"]))' "$F"
  okj "$L: sources rows match documented keys and order" '.sources | type == "array" and map(.name) == ["factory-files","factory-log","orca","forge"] and all(.[]; keys == ["message","name","readAt","state"])' "$F"
  okj "$L: every timestamp is null or UTC YYYY-MM-DDTHH:MM:SSZ" '
    def tsok: . == null or (type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"));
    (.generatedAt | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
    (.sessions | all(.[]; (.startedAt | tsok))) and
    ((.review // {}).rounds // [] | all(.[]; (.at | tsok))) and
    (.sources | all(.[]; (.readAt | tsok)))
  ' "$F"
  okj "$L: closed enums and running values are valid" '
    ([.sessions[].running] | all(.[]; . == "yes" or . == "no" or . == "unknown")) and
    ([.sessions[].source] | all(.[]; . == "log" or . == "claim")) and
    (.sessionHistory.state == "complete" or .sessionHistory.state == "incomplete" or .sessionHistory.state == "unknown") and
    (.sources | all(.[]; .state == "ok" or .state == "failed" or .state == "not-requested")) and
    (.review == null or (([.review.rounds[].verdict] | all(.[]; . == null or . == "approved" or . == "changes-requested")) and
      ([.review.findings[].status] | all(.[]; . == null or . == "open" or . == "closed")))) and
    (.review == null or ((.review.roundsOmitted | type == "number") and (.review.findingsOmitted | type == "number")))
  ' "$F"
  okj "$L: output has no absolute or home path" 'tostring | test("/(Users|home|private|var|tmp)/|~/") | not' "$F"
}

echo "--- 1. two repositories holding the same key"
new_sf fx1
put_claim "$FX" alpha ENG-1 '{"issue":"ENG-1","repo":"acme/alpha","stage":"dev","dispatchId":"disp-alpha","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
put_claim "$FX" beta ENG-1 '{"issue":"ENG-1","repo":"acme/beta","stage":"dev","dispatchId":"disp-beta","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-1 dev acme/model-alpha disp-alpha)"
add_log "$FX" "$(log_start 2026-12-21T09:05:00Z "Beta App" ENG-1 dev acme/model-beta disp-beta)"
export STUB_ORCA_WORKER_MAP='{"disp-alpha":{"ok":true,"result":{"stage":"running"}},"disp-beta":{"ok":true,"result":{"stage":"settled"}}}'
: > "$STUB_LOG"
run_td "$FX" ENG-1
ok "ambiguous: exits 4" "[ $RC = 4 ]"
okj "ambiguous: stdout is the failure object with code ambiguous and both slugs" 'keys == ["error","generatedAt","schemaVersion"] and .error.code == "ambiguous" and .error.message == "multiple factory claims for ENG-1" and .error.repositories == ["alpha","beta"]' "$T/log/out"
ok "ambiguous: stderr has the same message on one line" "[ \"\$(cat '$T/log/err')\" = 'multiple factory claims for ENG-1' ]"
ok "ambiguous: no orca lookup is made" "[ ! -s '$STUB_LOG' ]"

: > "$STUB_LOG"
run_td "$FX" ENG-1 --repo alpha
ok "alpha selection: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "alpha" "$T/log/out"
okj "alpha selection: reports only alpha sessions and model" '.repository == "alpha" and (.sessions | length == 1) and .sessions[0].dispatchId == "disp-alpha" and .sessions[0].model == "acme/model-alpha" and .sessions[0].running == "yes" and .sessionHistory.state == "complete"' "$T/log/out"
okj "alpha selection: no beta dispatch appears" '([.. | strings | select(test("disp-beta|model-beta"))] | length) == 0' "$T/log/out"

run_td "$FX" ENG-1 --repo=beta
ok "beta selection: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "beta selection: reports only beta session with running no" '.repository == "beta" and (.sessions | length == 1) and .sessions[0].dispatchId == "disp-beta" and .sessions[0].model == "acme/model-beta" and .sessions[0].running == "no" and .sessions[0].role == "developer"' "$T/log/out"
unset STUB_ORCA_WORKER_MAP

echo "--- 2. registered project name that is not a policy key"
new_sf fx2
put_claim "$FX" alpha ENG-50 '{"issue":"ENG-50","repo":"acme/alpha","stage":"dev","dispatchId":"disp-reg","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
cat > "$FX/state/projects.json" <<'EOF'
[{"idea":"ENG-50","name":"Registered Project","repository":"Alpha App","github":"acme/alpha"}]
EOF
mkdir -p "$FX/state/ideas"
cat > "$FX/state/ideas/ENG-50.project.json" <<'EOF'
{"registration":{"idea":"ENG-50","name":"Registered Project","repository":"Alpha App","github":"acme/alpha"},"plan":{"project":{"name":"Registered Project"}},"repository":"Alpha App","github":"acme/alpha"}
EOF
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Registered Project" ENG-50 dev acme/model-reg disp-reg)"
run_td "$FX" ENG-50
ok "registered project: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "registered" "$T/log/out"
okj "registered project: session resolves to the repository and appears" '.repository == "alpha" and (.sessions | length == 1) and .sessions[0].dispatchId == "disp-reg" and .sessions[0].model == "acme/model-reg" and .sessions[0].source == "log" and .sessionHistory.state == "complete"' "$T/log/out"

put_claim "$FX" alpha ENG-51 '{"issue":"ENG-51","repo":"acme/alpha","stage":"dev","dispatchId":"disp-unknown","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:10:00Z "Unregistered Project" ENG-51 dev acme/model-x disp-unknown)"
run_td "$FX" ENG-51
ok "unresolved project line: exits 0" "[ $RC = 0 ]"
okj "unresolved project line: not attached and history incomplete" '.sessions[0].dispatchId == "disp-unknown" and (.sessions | length == 1) and .sessions[0].source == "claim" and .sessions[0].stage == "dev" and .sessions[0].model == null and .sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded"' "$T/log/out"

put_claim "$FX" alpha ENG-52 '{"issue":"ENG-52","repo":"acme/alpha","stage":"claimed","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "not json at all ENG-52"
run_td "$FX" ENG-52
ok "unparseable line with the key: exits 0" "[ $RC = 0 ]"
okj "unparseable line with the key: history incomplete, not the new claim exception" '.sessions == [] and .sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded"' "$T/log/out"

echo "--- 3. claim older than the oldest log line"
new_sf fx3
put_claim "$FX" alpha ENG-3 '{"issue":"ENG-3","repo":"acme/alpha","stage":"dev","dispatchId":"disp-old","dispatchStage":"dev","startedAt":"2026-12-01T00:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-3 dev acme/model-a disp-old)"
run_td "$FX" ENG-3
ok "older claim: exits 0" "[ $RC = 0 ]"
check_shape "older claim" "$T/log/out"
okj "older claim: history is incomplete with the fixed message and session still listed" '.sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded" and (.sessions | length == 1) and .sessions[0].dispatchId == "disp-old" and .sessions[0].source == "log"' "$T/log/out"

echo "--- 4. unreadable log"
new_sf fx4
put_claim "$FX" alpha ENG-4 '{"issue":"ENG-4","repo":"acme/alpha","stage":"dev","dispatchId":"disp-4","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
mkdir -p "$FX/logs"
printf '%s\n' "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-4 dev acme/model-a disp-4)" > "$FX/logs/factory.jsonl"
chmod 000 "$FX/logs/factory.jsonl"
run_td "$FX" ENG-4
chmod 644 "$FX/logs/factory.jsonl"
ok "unreadable log: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "unreadable log" "$T/log/out"
okj "unreadable log: history unknown and factory-log failed with fixed message" '.sessionHistory.state == "unknown" and .sessionHistory.message == "session log could not be read" and (.sources | map(select(.name == "factory-log"))[0] | .state == "failed" and .message == "session log could not be read")' "$T/log/out"
okj "unreadable log: claim-known session still listed with source claim" '.sessions[0].dispatchId == "disp-4" and (.sessions | length == 1) and .sessions[0].source == "claim" and .sessions[0].model == null and .sessions[0].startedAt == null and .sessions[0].stage == "dev"' "$T/log/out"

echo "--- 5. new claimed claim with no dispatch id"
new_sf fx5
put_claim "$FX" alpha ENG-5 '{"issue":"ENG-5","repo":"acme/alpha","stage":"claimed"}'
run_td "$FX" ENG-5
ok "new claim with missing log: exits 0" "[ $RC = 0 ]"
check_shape "new claim" "$T/log/out"
okj "new claim with missing log: complete with no sessions and orca not requested" '.sessions == [] and .sessionsOmitted == 0 and .sessionHistory.state == "complete" and .sessionHistory.message == null and (.sources | map(select(.name == "orca"))[0] | .state == "not-requested" and .readAt == null)' "$T/log/out"

new_sf fx5b
put_claim "$FX" alpha ENG-5 '{"issue":"ENG-5","repo":"acme/alpha","stage":"claimed","startedAt":"2026-12-01T00:00:00Z"}'
mkdir -p "$FX/logs"
: > "$FX/logs/factory.jsonl"
run_td "$FX" ENG-5
ok "new claim with empty log: exits 0" "[ $RC = 0 ]"
okj "new claim with empty log: complete with no sessions" '.sessions == [] and .sessionHistory.state == "complete" and .sessionHistory.message == null and (.sources | map(select(.name == "factory-log"))[0].state == "ok")' "$T/log/out"

put_claim "$FX" alpha ENG-6 '{"issue":"ENG-6","repo":"acme/alpha","stage":"dev","startedAt":"2026-12-01T00:00:00Z"}'
run_td "$FX" ENG-6
okj "non-claimed claim with empty log: incomplete" '.sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded"' "$T/log/out"

echo "--- 6. claim-only dispatch ids, ordering and score role"
new_sf fx6
put_claim "$FX" alpha ENG-7 '{"issue":"ENG-7","repo":"acme/alpha","stage":"review","dispatchId":"disp-current","dispatchStage":"dev","stoppedDispatchId":"disp-stopped","staleDispatchIds":["disp-stale1","disp-stale2"],"staleDispatchId":"disp-legacy","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:10:00Z "Alpha App" ENG-7 dev acme/model-old disp-stopped)"
add_log "$FX" "$(log_start 2026-12-21T09:05:00Z "Alpha App" ENG-7 score acme/model-judge disp-score)"
run_td "$FX" ENG-7
ok "claim-only: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "claim-only" "$T/log/out"
okj "claim-only: ordered current first, newest log rows, other claim rows last" '.sessions | map(.dispatchId) == ["disp-current","disp-stopped","disp-score","disp-stale1","disp-stale2","disp-legacy"]' "$T/log/out"
okj "claim-only: current row has dispatchStage dev and source claim" '.sessions[0] | .source == "claim" and .stage == "dev" and .role == "developer" and .model == null and .startedAt == null' "$T/log/out"
okj "claim-only: score log row gets role judge and log model and start time" '.sessions | map(select(.dispatchId == "disp-score"))[0] | .source == "log" and .stage == "score" and .role == "judge" and .model == "acme/model-judge" and .startedAt == "2026-12-21T09:05:00Z"' "$T/log/out"
okj "claim-only: stale and legacy rows have null stage and role" '[.sessions[] | select(.dispatchId == "disp-stale1" or .dispatchId == "disp-stale2" or .dispatchId == "disp-legacy")] | all(.[]; .source == "claim" and .stage == null and .role == null and .model == null and .startedAt == null)' "$T/log/out"
okj "claim-only: history incomplete because claim dispatch ids are missing from the log" '.sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded"' "$T/log/out"

echo "--- 7. dispatch_not_found, timeout and malformed Orca answer"
new_sf fx7
put_claim "$FX" alpha ENG-8 '{"issue":"ENG-8","repo":"acme/alpha","stage":"dev","dispatchId":"disp-gone","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-8 dev acme/model-a disp-gone)"
export STUB_ORCA_WORKER_MAP='{"disp-gone":{"ok":false,"error":{"code":"dispatch_not_found"}}}'
run_td "$FX" ENG-8
ok "dispatch_not_found: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "dispatch_not_found: running no and orca source ok" '.sessions[0].running == "no" and (.sources | map(select(.name == "orca"))[0] | .state == "ok" and .message == null)' "$T/log/out"
unset STUB_ORCA_WORKER_MAP

new_sf fx7b
put_claim "$FX" alpha ENG-9 '{"issue":"ENG-9","repo":"acme/alpha","stage":"dev","dispatchId":"disp-slow","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-9 dev acme/model-a disp-slow)"
STUB_ORCA_SLOW_DISPATCH=disp-slow STUB_ORCA_SLEEP=3 FACTORY_TICKET_DETAIL_ORCA_TIMEOUT=1 run_td "$FX" ENG-9
ok "orca timeout: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "orca timeout" "$T/log/out"
okj "orca timeout: running unknown and orca source failed" '.sessions[0].running == "unknown" and (.sources | map(select(.name == "orca"))[0] | .state == "failed" and .message == "orca not reachable")' "$T/log/out"

export STUB_ORCA_WORKER_MAP='{"disp-bad":"not an object"}'
put_claim "$FX" alpha ENG-10 '{"issue":"ENG-10","repo":"acme/alpha","stage":"dev","dispatchId":"disp-bad","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-10 dev acme/model-a disp-bad)"
run_td "$FX" ENG-10
ok "malformed orca answer: exits 0" "[ $RC = 0 ]"
okj "malformed orca answer: running unknown and orca failed" '.sessions[0].running == "unknown" and (.sources | map(select(.name == "orca"))[0].state == "failed")' "$T/log/out"
unset STUB_ORCA_WORKER_MAP

echo "--- 8. review rounds, findings, text limits and paths"
new_sf fx8
LONG=$(jq -rn '"a" * 2500')
ANSWER_LONG=$(jq -rn '"fixed - " + ("b" * 2500)')
NOTE_LONG=$(jq -rn '"c" * 2500')
REVIEW=$(jq -n \
  --arg long "$LONG" \
  --arg answer_long "$ANSWER_LONG" \
  --arg note_long "$NOTE_LONG" '
  {
    pr: 77,
    stop: false,
    rounds: [
      {round: 1, verdict: "CHANGES_REQUESTED", head: "abc1234", at: "2026-12-21T09:30:00Z", count: 4, blocking: 1, new: 4, repeated: 0},
      {round: 2, verdict: "APPROVED", head: "def56789", at: "2026-12-21T10:00:00Z", count: 0, blocking: 0, new: 0, repeated: 0}
    ],
    findings: [
      {id: "F1", blocking: true, status: "open", text: $long, answer: null, note: null, whyMissed: "internal", firstRound: 1, lastRound: 1},
      {id: "F2", blocking: false, status: "closed", text: "Read /Users/alice/secret/file.txt and /home/bob/x and /tmp/foo and ~/priv and /private/var/db and /var/log/x; keep docs/guide.md", answer: "not fixed - because /Users/me/private note", note: "Reviewer saw /tmp/notes.txt and more", whyMissed: "internal", firstRound: 1, lastRound: 2},
      {id: "F3", blocking: false, status: "open", text: "first\nsecond\tthird", answer: null, note: "note\ntext", firstRound: 2, lastRound: 2},
      {id: "F4", blocking: false, status: "closed", text: "short", answer: $answer_long, note: $note_long, firstRound: 2, lastRound: 2}
    ]
  }')
CLAIM=$(jq -nc --argjson rr "$REVIEW" '{issue:"ENG-11",repo:"acme/alpha",stage:"review",dispatchId:"disp-11",dispatchStage:"review",startedAt:"2026-12-21T09:00:00Z",reviewRounds:$rr}')
put_claim "$FX" alpha ENG-11 "$CLAIM"
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-11 review acme/model-b disp-11)"
run_td "$FX" ENG-11
ok "review fixture: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "review" "$T/log/out"
okj "review: pr, stopped, two rounds oldest first with mapped verdicts" '.review.pr == 77 and .review.stopped == false and (.review.rounds | length == 2) and .review.rounds[0].verdict == "changes-requested" and .review.rounds[1].verdict == "approved" and .review.rounds[0].head == "abc1234" and .review.rounds[1].head == "def56789" and .review.roundsOmitted == 0' "$T/log/out"
okj "review: findings stay in stored order with whyMissed omitted" '.review as $r | ($r.findings | map(.id)) == ["F1","F2","F3","F4"] and $r.findingsOmitted == 0 and ($r.findings | all(.[]; (has("whyMissed") | not)))' "$T/log/out"
okj "long finding text is cut at 2000 characters with textShortened true and no marker" '.review.findings[0] | (.text | length) == 2000 and .textShortened == true and .text == ("a" * 2000) and .answer == null and .answerShortened == false and .note == null and .noteShortened == false' "$T/log/out"
okj "long answer and note are cut with their shortened flags" '.review.findings[3] | (.answer | length) == 2000 and .answerShortened == true and (.note | length) == 2000 and .noteShortened == true and (.answer | startswith("fixed - "))' "$T/log/out"
okj "absolute paths in finding text, answer and note become [path] and relative paths stay" '.review.findings[1] | (.text | contains("[path]")) and (.text | contains("docs/guide.md")) and (.text | contains("/Users/") | not) and (.answer | startswith("not fixed - ")) and (.answer | contains("[path]")) and (.note | contains("[path]")) and (.textShortened == false) and (.answerShortened == false) and (.noteShortened == false)' "$T/log/out"
okj "control characters and line breaks become spaces" '.review.findings[2] | .text == "first second third" and .note == "note text"' "$T/log/out"
ok "whole review output contains no absolute or home path" "! grep -Eq '/(Users|home|private|var|tmp)/|~/' '$T/log/out'"

new_sf fx8b
put_claim "$FX" alpha ENG-12 '{"issue":"ENG-12","repo":"acme/alpha","stage":"dev","startedAt":"2026-12-21T09:00:00Z","reviewRounds":"not an object"}'
run_td "$FX" ENG-12
ok "malformed reviewRounds: exits 0" "[ $RC = 0 ]"
check_shape "malformed review" "$T/log/out"
okj "malformed reviewRounds: review null and factory-files failed" '.review == null and (.sources | map(select(.name == "factory-files"))[0] | .state == "failed" and .message == "factory files read failed")' "$T/log/out"

echo "--- 9. old claim layout, new wins, unmapped folders ignored"
new_sf fx9
put_old_claim "$FX" ENG-20 '{"issue":"ENG-20","repo":"acme/alpha","stage":"dev","dispatchId":"disp-20","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-20 dev acme/model-a disp-20)"
run_td "$FX" ENG-20
ok "old layout claim: exits 0" "[ $RC = 0 ]"
okj "old layout claim maps by repo field to alpha" '.repository == "alpha" and .sessions[0].dispatchId == "disp-20"' "$T/log/out"

put_old_claim "$FX" ENG-21 '{"issue":"ENG-21","stage":"dev","dispatchId":"disp-21","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-21 dev acme/model-a disp-21)"
run_td "$FX" ENG-21
ok "old layout claim with empty repo uses first configured project" "[ $RC = 0 ]"
okj "old layout claim with empty repo reports alpha" '.repository == "alpha"' "$T/log/out"

put_old_claim "$FX" ENG-22 '{"issue":"ENG-22","repo":"acme/alpha","stage":"claimed","startedAt":"2026-12-21T09:00:00Z"}'
put_claim "$FX" alpha ENG-22 '{"issue":"ENG-22","repo":"acme/alpha","stage":"dev","dispatchId":"disp-22","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-22 dev acme/model-a disp-22)"
run_td "$FX" ENG-22
ok "new layout wins over old for same repository: exits 0" "[ $RC = 0 ]"
okj "new layout wins over old for same repository: stage comes from new claim" '.stage == "dev" and .repository == "alpha" and (.sessions | length == 1)' "$T/log/out"

mkdir -p "$FX/state/claims/unknown-slug/ENG-23"
printf '%s\n' '{"issue":"ENG-23","stage":"dev"}' > "$FX/state/claims/unknown-slug/ENG-23/state.json"
run_td "$FX" ENG-23
ok "claim folder matching no configured repository is ignored: exits 3" "[ $RC = 3 ]"
okj "claim folder matching no configured repository: not-found" '.error.code == "not-found"' "$T/log/out"

echo "--- 10. unknown key, not-found and factory-unreadable"
run_td "$FX" ENG-999
ok "unknown key: exits 3" "[ $RC = 3 ]"
okj "unknown key: failure object with not-found and repositories null" 'keys == ["error","generatedAt","schemaVersion"] and .error.code == "not-found" and .error.message == "no factory claim for ENG-999" and .error.repositories == null' "$T/log/out"
ok "unknown key: same message on stderr" "[ \"\$(cat '$T/log/err')\" = 'no factory claim for ENG-999' ]"

run_td "$FX" ENG-20 --repo beta
ok "known key in another repo: exits 3" "[ $RC = 3 ]"
okj "known key in another repo: not-found with null repositories" '.error.code == "not-found" and .error.message == "no factory claim for ENG-20" and .error.repositories == null' "$T/log/out"

new_sf fx10
put_claim "$FX" alpha ENG-30 '{"issue":"ENG-30","repo":"acme/alpha","stage":"dev"}'
chmod 000 "$FX/intake-policy.json"
run_td "$FX" ENG-30
chmod 644 "$FX/intake-policy.json"
ok "unreadable policy: exits 1" "[ $RC = 1 ]"
okj "unreadable policy: factory-unreadable, never not-found" '.error.code == "factory-unreadable" and (.error.code != "not-found") and .error.repositories == null and (.error.message | type == "string")' "$T/log/out"
ok "unreadable policy: error message on stderr too" "[ -s '$T/log/err' ] && [ \"\$(cat '$T/log/err')\" = \"\$(jq -r '.error.message' '$T/log/out')\" ]"

printf '{ not json\n' > "$FX/state/claims/alpha/ENG-30/state.json"
run_td "$FX" ENG-30
ok "malformed claim: exits 1" "[ $RC = 1 ]"
okj "malformed claim: factory-unreadable, never not-found" '.error.code == "factory-unreadable" and (.error.code != "not-found")' "$T/log/out"

new_sf fx10b
put_claim "$FX" alpha ENG-31 '{"issue":"ENG-31","repo":"acme/alpha","stage":"dev"}'
chmod 000 "$FX/state/claims/alpha/ENG-31/state.json"
run_td "$FX" ENG-31
chmod 644 "$FX/state/claims/alpha/ENG-31/state.json"
ok "unreadable claim: exits 1 with factory-unreadable" "[ $RC = 1 ] && jq -e '.error.code == \"factory-unreadable\"' '$T/log/out' >/dev/null"

echo "--- 11. argument handling"
arg_case() { # LABEL ARGS...
  local label=$1; shift
  "$TD" "$@" > "$T/log/out" 2> "$T/log/err"
  local rc=$?
  if [ "$rc" = 2 ] && [ ! -s "$T/log/out" ] && grep -q '^usage: ticket-detail.sh' "$T/log/err"; then
    echo "PASS  $label"; pass=$((pass+1))
  else
    echo "FAIL  $label (rc=$rc stdout=$(wc -c < "$T/log/out" | tr -d ' ') stderr=$(head -1 "$T/log/err"))"; fail=$((fail+1))
  fi
}
arg_case "missing --json exits 2 with usage and no JSON" ENG-20 --sf "$FX"
arg_case "bad key exits 2 with usage and no JSON" "bad_key" --json --sf "$FX"
arg_case "bad key chars exit 2 with usage and no JSON" "../ENG-1" --json --sf "$FX"
arg_case "bad slug exits 2 with usage and no JSON" ENG-20 --json --repo "../bad" --sf "$FX"
arg_case "--remote without --json exits 2 with usage and no JSON" ENG-20 --remote --sf "$FX"
arg_case "missing key exits 2 with usage and no JSON" --json --sf "$FX"
arg_case "two keys exit 2 with usage and no JSON" ENG-20 ENG-21 --json --sf "$FX"
arg_case "unknown option exits 2 with usage and no JSON" ENG-20 --json --bogus --sf "$FX"

echo "--- 12. read-only behavior and scratch cleanup"
new_sf fx12
put_claim "$FX" alpha ENG-40 '{"issue":"ENG-40","repo":"acme/alpha","stage":"review","dispatchId":"disp-40","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z","reviewRounds":{"pr":5,"stop":false,"rounds":[{"round":1,"verdict":"APPROVED","head":"abc1234","at":"2026-12-21T09:30:00Z","count":0,"blocking":0,"new":0,"repeated":0}],"findings":[]}}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-40 dev acme/model-a disp-40)"
before=$(snapshot "$FX")
: > "$STUB_LOG"
run_td "$FX" ENG-40
after=$(snapshot "$FX")
ok "read-only: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "read-only: fixture tree is byte-identical before and after" "[ '$before' = '$after' ]"
ok "read-only: scratch directory is removed on exit" "[ -z \"\$(find '$T/scratchbase' -mindepth 1 -maxdepth 1 -name 'ofs-ticket-detail.*' 2>/dev/null)\" ]"
ok "read-only: only worker-show orca calls are made" "grep -Eq '^orca orchestration worker-show --dispatch disp-40 --json$' '$STUB_LOG' && ! grep -Eq '^(gh|glab) ' '$STUB_LOG'"
okj "plain --json keeps remote null and the forge source not-requested" '.remote == null and (.sources | map(select(.name == "forge"))[0] | .state == "not-requested" and .readAt == null and .message == "not requested")' "$T/log/out"

echo "--- 13. contract document"
DOC="$D/docs/TICKET-DETAIL-JSON.md"
EM_DASH=$(printf '\342\200\224')
EN_DASH=$(printf '\342\200\223')
ok "contract document exists next to STATUS-JSON.md" "[ -f '$DOC' ]"
ok "contract document has no em dash" "! grep -Fq '$EM_DASH' '$DOC'"
ok "contract document has no en dash" "! grep -Fq '$EN_DASH' '$DOC'"
ok "contract document names the required sections and limits" "grep -Fq 'sessionHistory' '$DOC' && grep -Fq 'Running rule' '$DOC' && grep -Fq '2000' '$DOC' && grep -Fq 'older sessions not recorded' '$DOC' && grep -Fq 'textShortened' '$DOC' && grep -Fq 'not-found' '$DOC' && grep -Fq 'ambiguous' '$DOC' && grep -Fq 'factory-unreadable' '$DOC'"
ok "contract documents link each other" "grep -Fq '](STATUS-JSON.md)' '$DOC' && grep -Fq '](TICKET-DETAIL-JSON.md)' '$D/docs/STATUS-JSON.md'"
ok "contract document has documented field rows for every key" "for f in schemaVersion generatedAt error issue repository kind stage sessions sessionsOmitted sessionHistory review sources dispatchId role model startedAt running source pr stopped rounds roundsOmitted findings findingsOmitted verdict head at count blocking new repeated id status text textShortened answer answerShortened note noteShortened firstRound lastRound readAt message repositories; do grep -Fq \"\\\`\$f\\\`\" '$DOC' || exit 1; done"
ok "contract document known limit records status.sh key-only dedupe" "grep -Fq 'bin/status.sh' '$DOC' && grep -Fq 'dedupes claims by key alone' '$DOC' && grep -Fq 'always pass \`--repo\`' '$DOC'"

echo "--- 14. path redaction: glued paths, spaces, relative paths and web addresses"
new_sf fx14
ROUNDS14=$(jq -n '[{round: 1, verdict: "CHANGES_REQUESTED", head: "abc1234", at: "2026-12-21T09:30:00Z", count: 5, blocking: 1, new: 5, repeated: 0}]')
FINDINGS14=$(jq -n '[
  {id: "F1", blocking: true, status: "open", text: "flag -I/Users/bob/inc is unused", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F2", blocking: false, status: "open", text: "see /Users/bob/Library/Application Support/orca/x.json for the cache", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F3", blocking: false, status: "open", text: "relative paths bin/status.sh and docs/guide.md stay as is", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F4", blocking: false, status: "open", text: "see https://github.com/acme/widgets/blob/main/src/app.py for context", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F5", blocking: false, status: "open", text: "config~/dotfile.local was skipped", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F6", blocking: false, status: "open", text: "see /Users/bob/Library/Application Support today for context", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F7", blocking: false, status: "open", text: "/Users/bob/My Documents/notes.txt was skipped", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F8", blocking: false, status: "open", text: "edit src/home/page.tsx next", answer: null, note: null, firstRound: 1, lastRound: 1},
  {id: "F9", blocking: false, status: "open", text: "see https://example.com/home/docs for context", answer: null, note: null, firstRound: 1, lastRound: 1}
]')
CLAIM14=$(jq -nc --argjson rounds "$ROUNDS14" --argjson findings "$FINDINGS14" '{issue:"ENG-60",repo:"acme/alpha",stage:"review",dispatchId:"disp-60",dispatchStage:"review",startedAt:"2026-12-21T09:00:00Z",reviewRounds:{pr:90,stop:false,rounds:$rounds,findings:$findings}}')
put_claim "$FX" alpha ENG-60 "$CLAIM14"
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-60 review acme/model-b disp-60)"
run_td "$FX" ENG-60
ok "path redaction fixture: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "a path glued to a dash flag is redacted" '.review.findings[0].text == "flag -I[path] is unused"' "$T/log/out"
okj "Application Support's embedded space does not end the path" '.review.findings[1].text == "see [path] for the cache"' "$T/log/out"
okj "relative paths stay unredacted" '.review.findings[2].text == "relative paths bin/status.sh and docs/guide.md stay as is"' "$T/log/out"
okj "a plain web address stays unredacted" '.review.findings[3].text == "see https://github.com/acme/widgets/blob/main/src/app.py for context"' "$T/log/out"
okj "a tilde path glued to other text is redacted" '.review.findings[4].text == "config[path] was skipped"' "$T/log/out"
okj "an ordinary word after Application Support stays outside the path" '.review.findings[5].text == "see [path] today for context"' "$T/log/out"
okj "another folder name with a space still keeps the documented limit" '.review.findings[6].text == "[path] Documents/notes.txt was skipped"' "$T/log/out"
okj "a relative path containing a marker folder is still redacted" '.review.findings[7].text == "edit src[path] next"' "$T/log/out"
okj "a web address containing a marker folder is still redacted" '.review.findings[8].text == "see https://example.com[path] for context"' "$T/log/out"

echo "--- 15. unreadable state and logs folders are never read as absent"
new_sf fx15c
run_td "$FX" ENG-99
ok "state folder truly missing: exits 3 not-found, today's result" "[ $RC = 3 ]"
okj "state folder truly missing: not-found code" '.error.code == "not-found"' "$T/log/out"

if [ "$(id -u)" != 0 ]; then
  new_sf fx15
  put_claim "$FX" alpha ENG-61 '{"issue":"ENG-61","repo":"acme/alpha","stage":"dev"}'
  chmod 000 "$FX/state"
  run_td "$FX" ENG-61
  chmod 755 "$FX/state"
  ok "unreadable state folder: exits 1 with factory-unreadable, never not-found" "[ $RC = 1 ] && jq -e '.error.code == \"factory-unreadable\"' '$T/log/out' >/dev/null"

  new_sf fx15b
  put_claim "$FX" alpha ENG-62 '{"issue":"ENG-62","repo":"acme/alpha","stage":"dev","dispatchId":"disp-62","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
  mkdir -p "$FX/logs"
  printf '%s\n' "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-62 dev acme/model-a disp-62)" > "$FX/logs/factory.jsonl"
  chmod 000 "$FX/logs"
  run_td "$FX" ENG-62
  chmod 755 "$FX/logs"
  ok "unreadable logs folder: exits 0" "[ $RC = 0 ]"
  okj "unreadable logs folder: history unknown and factory-log failed, never complete and ok" '.sessionHistory.state == "unknown" and .sessionHistory.message == "session log could not be read" and (.sources | map(select(.name == "factory-log"))[0] | .state == "failed" and .message == "session log could not be read")' "$T/log/out"
else
  echo "SKIP  unreadable state and logs folder permission tests (running as root)"
fi

echo "--- 16. a claim over 1 MB is read without --argjson"
new_sf fx16
jq -n '[range(600) | {id: ("F" + (. | tostring)), blocking: false, status: "open", text: ("x" * 1800), answer: null, note: null, firstRound: 1, lastRound: 1}]' > "$T/big_findings.json"
jq -n '[{round: 1, verdict: "CHANGES_REQUESTED", head: "abc1234", at: "2026-12-21T09:30:00Z", count: 600, blocking: 0, new: 600, repeated: 0}]' > "$T/big_rounds.json"
jq -nc --slurpfile rounds "$T/big_rounds.json" --slurpfile findings "$T/big_findings.json" '{issue:"ENG-70",repo:"acme/alpha",stage:"review",dispatchId:"disp-70",dispatchStage:"review",startedAt:"2026-12-21T09:00:00Z",reviewRounds:{pr:95,stop:false,rounds:$rounds[0],findings:$findings[0]}}' > "$T/claim16.json"
mkdir -p "$FX/state/claims/alpha/ENG-70"
cp "$T/claim16.json" "$FX/state/claims/alpha/ENG-70/state.json"
ok "fixture claim is over 1 MB" "[ \$(wc -c < '$FX/state/claims/alpha/ENG-70/state.json') -gt 1048576 ]"
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-70 review acme/model-b disp-70)"
run_td "$FX" ENG-70
ok "a claim over 1 MB (600 findings): exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "a claim over 1 MB: findings still cap at 100 with the rest omitted" '(.review.findings | length) == 100 and .review.findingsOmitted == 500' "$T/log/out"

echo "--- 17. limits: 100 sessions, 50 rounds, 100 findings and 40 worker lookups"
new_sf fx17
unset STUB_ORCA_WORKER_MAP
: > "$STUB_LOG"
for i in $(seq -w 1 110); do
  min=$((10#$i))
  hh=$((9 + min / 60))
  mm=$((min % 60))
  t=$(printf '2026-12-21T%02d:%02d:00Z' "$hh" "$mm")
  add_log "$FX" "$(log_start "$t" "Alpha App" ENG-80 dev acme/model-a "d$i")"
done
LIM_ROUNDS=$(jq -n '[range(1;61) | {round: ., verdict: "APPROVED", head: ("abc" + ((. + 1000) | tostring)), at: "2026-12-21T09:00:00Z", count: 0, blocking: 0, new: 0, repeated: 0}]')
LIM_FINDINGS=$(jq -n '
  ([range(1;51) | {id: ("C" + (. | tostring)), blocking: false, status: "closed", text: "closed finding", answer: null, note: null, firstRound: 1, lastRound: 1}]) as $closed
  | ([range(1;71) | {id: ("F" + (. | tostring)), blocking: false, status: "open", text: "open finding", answer: null, note: null, firstRound: 1, lastRound: 1}]) as $open
  | $closed + $open
')
CLAIM17=$(jq -nc --argjson rounds "$LIM_ROUNDS" --argjson findings "$LIM_FINDINGS" '{issue:"ENG-80",repo:"acme/alpha",stage:"review",startedAt:"2026-12-21T09:00:00Z",reviewRounds:{pr:100,stop:false,rounds:$rounds,findings:$findings}}')
put_claim "$FX" alpha ENG-80 "$CLAIM17"
run_td "$FX" ENG-80
ok "limits fixture (110 sessions, 60 rounds, 120 findings): exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "limits" "$T/log/out"
okj "sessions cap at 100 with sessionsOmitted 10" '(.sessions | length) == 100 and .sessionsOmitted == 10' "$T/log/out"
okj "sessions kept are the newest, newest first" '.sessions[0].dispatchId == "d110" and .sessions[99].dispatchId == "d011"' "$T/log/out"
okj "worker lookups cap at 40: only the newest 40 shown sessions are looked up" '([.sessions[0:40][] | .running] | all(.[]; . == "yes")) and ([.sessions[40:100][] | .running] | all(.[]; . == "unknown"))' "$T/log/out"
okj "review rounds cap at 50 with roundsOmitted 10, newest kept, oldest first among those" '(.review.rounds | length) == 50 and .review.roundsOmitted == 10 and .review.rounds[0].round == 11 and .review.rounds[49].round == 60' "$T/log/out"
okj "findings cap at 100 with findingsOmitted 20, open findings kept first" '(.review.findings | length) == 100 and .review.findingsOmitted == 20 and ([.review.findings[] | select(.status == "open")] | length) == 70 and ([.review.findings[] | select(.id == "C31" or .id == "C50")] | length) == 0' "$T/log/out"
okj "surviving findings remain in stored order" '.review.findings[0].id == "C1" and .review.findings[29].id == "C30" and .review.findings[30].id == "F1" and .review.findings[99].id == "F70"' "$T/log/out"

echo "--- 18. bad_key matches the exact ticket key"
new_sf fx18
put_claim "$FX" alpha ENG-1 '{"issue":"ENG-1","repo":"acme/alpha","stage":"dev","dispatchId":"disp-1","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-1 dev acme/model-a disp-1)"
add_log "$FX" "not valid json mentioning ENG-10 only"
run_td "$FX" ENG-1
ok "bad_key for a different ticket key: exits 0" "[ $RC = 0 ]"
okj "an unreadable log line for ENG-10 does not mark ENG-1 incomplete" '.sessionHistory.state == "complete" and .sessionHistory.message == null' "$T/log/out"

new_sf fx18b
put_claim "$FX" alpha ENG-1 '{"issue":"ENG-1","repo":"acme/alpha","stage":"dev","dispatchId":"disp-1","dispatchStage":"dev","startedAt":"2026-12-21T09:00:00Z"}'
add_log "$FX" "$(log_start 2026-12-21T09:00:00Z "Alpha App" ENG-1 dev acme/model-a disp-1)"
add_log "$FX" "not valid json mentioning ENG-1 exactly"
run_td "$FX" ENG-1
ok "bad_key for the exact ticket key: exits 0" "[ $RC = 0 ]"
okj "an unreadable log line for the exact key marks history incomplete" '.sessionHistory.state == "incomplete" and .sessionHistory.message == "older sessions not recorded"' "$T/log/out"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
