#!/bin/bash
# tests/status-questions-suite.sh [REPO_DIR]
# Tests the open questions in bin/status.sh --json: card pages, asked-time lookups,
# ordering, link matching, failures, caps, cleaning and read-only Orca calls.
# Uses a fake HOME, stub orca on PATH and local fixture installs. Never touches real ~/.orca or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-questions-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/qresp"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
STATUS="$D/bin/status.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
okj() { if jq -e "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
stub_pair() { # SELF_TAG OTHER_TAG
  if [ -z "${STUB_PAIR_DIR:-}" ]; then return 0; fi
  mkdir -p "$STUB_PAIR_DIR" 2>/dev/null || true
  : > "$STUB_PAIR_DIR/$1.start"
  pair_deadline=$((SECONDS + ${STUB_PAIR_GUARD:-20}))
  while [ ! -f "$STUB_PAIR_DIR/$2.start" ]; do
    if [ "$SECONDS" -ge "$pair_deadline" ]; then
      : > "$STUB_PAIR_DIR/$1.waited-out"
      return 0
    fi
    sleep 0.05
  done
  : > "$STUB_PAIR_DIR/$1.saw-$2"
}
case "$*" in
  "automations list --json")
    if [ -n "${STUB_ORCA_AUTOMATIONS:-}" ]; then
      printf '%s\n' "$STUB_ORCA_AUTOMATIONS"
    else
      printf '%s\n' '{"ok":true,"result":{"automations":[]}}'
    fi
    ;;
  "automations runs --id "*" --limit 1 --json")
    id=$4
    if [ -n "${STUB_Q_RUNS_SLEEP:-}" ]; then sleep "$STUB_Q_RUNS_SLEEP"; fi
    if [ -n "${STUB_Q_RUNS_PAIR:-}" ]; then stub_pair runs "$STUB_Q_RUNS_PAIR"; fi
    if [ -n "${STUB_ORCA_RUNS_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_RUNS_MAP" | jq -c --arg id "$id" '.[$id] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '{"ok":true,"result":{"runs":%s}}\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"ok":true,"result":{"runs":[]}}'
    ;;
  "orchestration worker-show --dispatch "*" --json --full")
    disp=$4
    if [ -n "${STUB_Q_WORKER_SLEEP:-}" ]; then sleep "$STUB_Q_WORKER_SLEEP"; fi
    if [ -n "${STUB_Q_WORKER_PAIR:-}" ]; then stub_pair worker "$STUB_Q_WORKER_PAIR"; fi
    if [ -n "${STUB_ORCA_WORKER_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_WORKER_MAP" | jq -c --arg d "$disp" '.[$d] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then
        printf '%s\n' "$resp"
        if printf '%s' "$resp" | jq -e '.ok == false' >/dev/null 2>&1; then exit 1; fi
        exit 0
      fi
    fi
    printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
    ;;
  "bot item list "*)
    cursor=""; prev=""
    for a in "$@"; do
      if [ "$prev" = "--cursor" ]; then cursor="$a"; fi
      prev="$a"
    done
    [ "${STUB_Q_LIST_FAIL:-0}" = "1" ] && exit 1
    if [ -n "$cursor" ]; then file="$STUB_Q_DIR/cursor-$cursor"; else file="$STUB_Q_DIR/page1"; fi
    if [ -f "$file.sleep" ]; then sleep "$(cat "$file.sleep")"; fi
    if [ -z "$cursor" ] && [ -n "${STUB_Q_LIST_PAIR:-}" ]; then stub_pair page1 "$STUB_Q_LIST_PAIR"; fi
    if [ -f "$file.fail" ]; then exit 1; fi
    if [ -f "$file" ]; then cat "$file"; exit 0; fi
    printf '{"ok":true,"result":{"botId":"%s","items":[]}}\n' "${STUB_Q_BOT_ID:-qtest-bot}"
    ;;
  "linear list-issues --team "*" --label needs-human --state open --limit 50 --json")
    if [ -n "${STUB_Q_NEEDS_SLEEP:-}" ]; then sleep "$STUB_Q_NEEDS_SLEEP"; fi
    if [ -n "${STUB_Q_NEEDS_PAIR:-}" ]; then stub_pair needs "$STUB_Q_NEEDS_PAIR"; fi
    printf '%s\n' '{"ok":true,"result":{"issues":[]}}'
    ;;
  "bot item show "*" --json")
    uid=$4
    [ "${STUB_Q_SHOW_FAIL:-0}" = "1" ] && exit 1
    file="$STUB_Q_DIR/show-$uid"
    if [ -f "$file.sleep" ]; then sleep "$(cat "$file.sleep")"; fi
    if [ -n "${STUB_Q_SHOW_PAIR:-}" ]; then stub_pair "show-$uid" "$STUB_Q_SHOW_PAIR"; fi
    if [ -f "$file.fail" ]; then exit 1; fi
    if [ -f "$file" ]; then cat "$file"; exit 0; fi
    printf '%s\n' '{"ok":true,"result":{"item":{},"events":[]}}'
    ;;
esac
exit 0
EOF
cat > "$T/stub/shasum" <<'EOF'
#!/bin/bash
if [ "${STUB_SHASUM_FAIL:-0}" = "1" ]; then exit 1; fi
for p in /usr/bin/shasum /opt/homebrew/bin/shasum /usr/local/bin/shasum; do
  [ -x "$p" ] && exec "$p" "$@"
done
exit 127
EOF
chmod +x "$T/stub/orca" "$T/stub/shasum"
export STUB_LOG="$T/log/calls"
export STUB_Q_DIR="$T/qresp"
export STUB_PAIR_DIR="$T/pair"
unset STUB_ORCA_AUTOMATIONS STUB_ORCA_RUNS_MAP STUB_ORCA_WORKER_MAP STUB_Q_LIST_FAIL STUB_Q_SHOW_FAIL STUB_Q_BOT_ID STUB_Q_WORKER_SLEEP STUB_Q_RUNS_SLEEP STUB_Q_NEEDS_SLEEP STUB_Q_SHOW_PAIR STUB_Q_NEEDS_PAIR STUB_Q_RUNS_PAIR STUB_Q_WORKER_PAIR STUB_Q_LIST_PAIR STUB_PAIR_GUARD STUB_SHASUM_FAIL

NOW_EPOCH=$(date -u +%s)
iso_ago() { epoch_to_iso $((NOW_EPOCH - $1 * 60)); }
ms_ago() { echo $(( (NOW_EPOCH - $1 * 60) * 1000 )); }

write_policy() { # DIR
  mkdir -p "$1"
  jq -n '{
    enabled: true,
    linear: {projects: ["Test App"]},
    repositories: {
      "Test App": {github: "acme/test-app", slug: "test-app", mergeMode: "onApproval", allowBotMerge: true}
    },
    limits: {maxConcurrentImplementations: 3, maxHeldClaims: 10, stageTimeoutMinutes: 45, ciWaitMaxMinutes: 60, maxRemediationAttempts: 3},
    models: {developer: ["acme/model-a"]},
    merge: {allowBotMerge: true, mode: "onApproval", approval: {approvedLabel: "merge-approved", command: "/merge"}},
    stageRouting: {botReplyTimeoutMinutes: 10}
  }' > "$1/intake-policy.json"
}

FXN=0
new_fx() {
  FXN=$((FXN + 1))
  FX="$T/fx$FXN"
  write_policy "$FX"
  rm -rf "$T/qresp"
  mkdir -p "$T/qresp"
  rm -rf "$T/pair"
  mkdir -p "$T/pair"
  : > "$STUB_LOG"
}
put() { # RELPATH CONTENT
  local f="$STUB_Q_DIR/$1"
  mkdir -p "${f%/*}"
  printf '%s\n' "$2" > "$f"
}
put_page1() { put page1 "$1"; }
put_cursor() { put "cursor-$1" "$2"; }
put_show() { put "show-$1" "$2"; }
mark_fail() { : > "$STUB_Q_DIR/$1.fail"; }
mark_sleep() { printf '%s\n' "$2" > "$STUB_Q_DIR/$1.sleep"; }
paired() { [ -f "$STUB_PAIR_DIR/$1.saw-$2" ] && [ -f "$STUB_PAIR_DIR/$2.saw-$1" ]; }
no_wait_out() { # TAG_A TAG_B: neither read of this pair waited out
  local f
  for f in "$STUB_PAIR_DIR/$1.waited-out" "$STUB_PAIR_DIR/$2.waited-out"; do
    if [ -f "$f" ]; then return 1; fi
  done
  return 0
}
reset_responses() { rm -rf "$STUB_Q_DIR"; mkdir -p "$STUB_Q_DIR"; }

page_json() { # BOTID ITEMS_JSON [CURSOR]
  if [ -n "${3:-}" ]; then
    jq -nc --arg b "$1" --argjson items "$2" --arg c "$3" '{ok:true,result:{botId:$b,items:$items,nextCursor:$c}}'
  else
    jq -nc --arg b "$1" --argjson items "$2" '{ok:true,result:{botId:$b,items:$items}}'
  fi
}

show_json() { # EVENT_ID MS_EPOCH [EXTRA_EVENTS_ARRAY_JSON]
  local first='[]'
  first=$(jq -nc --arg e "$1" --argjson at "$2" '[{id:$e,kind:"commented",at:$at}]')
  if [ -n "${3:-}" ]; then
    jq -nc --argjson a "$first" --argjson b "$3" '{ok:true,result:{item:{},events:($a + $b)}}'
  else
    jq -nc --argjson ev "$first" '{ok:true,result:{item:{},events:$ev}}'
  fi
}

card_json() { # UID NUMBER TITLE QUESTION_JSON LINKS_JSON
  jq -nc --arg uid "$1" --argjson num "$2" --arg title "$3" --argjson q "$4" --argjson links "$5" \
    '{uid:$uid, number:$num, title:$title, question:$q, links:$links, comments:[{text:"COMMENT_SECRET"}], attachments:[{name:"ATTACH_SECRET"}], chatId:"CHAT_SECRET", description:"DESC_SECRET"}'
}

linear_link() { jq -nc --arg k "$1" '{kind:"url", ref:("https://linear.app/acme/issue/" + $k)}'; }

run_sf() { # DIR [EXTRA_ARGS...]
  local dir=$1; shift
  "$STATUS" --json --sf "$dir" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

AUTOS_Q=$(jq -nc --argjson ms "$(( (NOW_EPOCH - 120) * 1000 ))" '{ok:true,result:{automations:[{id:"q-intake",name:"Factory intake sweep",enabled:true,lastRunAt:$ms}]}}')
RUNS_Q=$(jq -nc --argjson ms "$(( (NOW_EPOCH - 120) * 1000 ))" '{"q-intake":[{status:"completed",startedAt:$ms}]}')

echo "--- 1. no cards"
new_fx
put_page1 "$(page_json qtest-bot '[]')"
run_sf "$FX"
ok "no cards: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "no cards: features includes questions" '.features | index("questions") != null' "$T/log/out"
okj "no cards: questions is empty" '.questions == []' "$T/log/out"
okj "no cards: orca-questions is ok with a readAt and null message" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null and (.readAt | type) == "string")' "$T/log/out"
okj "no cards: sources order is factory-files, orca, orca-questions, linear, forge" '.sources | map(.name) == ["factory-files","orca","orca-questions","linear","forge"]' "$T/log/out"
ok "no cards: no bot item show call is made" "! grep -q '^orca bot item show ' '$STUB_LOG'"
ok "no cards: bot item list called once for page 1" "grep -q '^orca bot item list --bot Factory Lead --status needs-you --limit 50 --json$' '$STUB_LOG' && [ \$(grep -c '^orca bot item list ' '$STUB_LOG') = 1 ]"

echo "--- 2. one card exact fields"
new_fx
BOT_ID="bot-test-1"
Q1_TEXT="Should we ship the beta on Friday?"
Q1=$(jq -nc --arg q "$Q1_TEXT" '{eventId:"evt-77", gist:"fallback gist", text:"not the text", decisions:[{question:$q, replies:[{label:"Ship it", detail:"Release today", recommended:true},{label:"Hold it"}], multi:false}]}')
CANON1=$(jq -cn --arg q "$Q1_TEXT" '["item-100","evt-77",0,$q,[{label:"Ship it",detail:"Release today",recommended:true},{label:"Hold it",detail:null,recommended:false}],false]')
ID1=$(printf '%s' "$CANON1" | shasum -a 256 | cut -c1-32)
LINKS1=$(jq -nc --argjson l "$(linear_link ENG-321)" '[ $l, {kind:"automation", ref:"AUTO_SECRET"}, {kind:"file", ref:"FILE_SECRET"} ]')
CARD1=$(card_json item-100 7 "$Q1_TEXT" "$Q1" "$LINKS1")
put_page1 "$(page_json "$BOT_ID" "[$CARD1]")"
EXTRA_EVENTS=$(jq -nc --argjson t "$(ms_ago 10)" '[{id:"evt-other",kind:"commented",at:$t}]')
put_show item-100 "$(show_json evt-77 "$(ms_ago 30)" "$EXTRA_EVENTS")"
run_sf "$FX"
ok "one card: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "one card: every field is exact" ".questions == [{botId:\"$BOT_ID\",number:7,title:\"$Q1_TEXT\",text:\"$Q1_TEXT\",askCount:1,issue:\"ENG-321\",since:\"$(iso_ago 30)\",asks:[{id:\"$ID1\",text:\"$Q1_TEXT\",shortened:false,choices:[{label:\"Ship it\",detail:\"Release today\",recommended:true,shortened:false},{label:\"Hold it\",detail:null,recommended:false,shortened:false}],multiple:false,freeText:true}]}]" "$T/log/out"
ok "one card: show uses the card uid and event lookup is one call" "grep -q '^orca bot item show item-100 --json$' '$STUB_LOG' && [ \$(grep -c '^orca bot item show ' '$STUB_LOG') = 1 ]"
jq 'del(.questions[].asks)' "$T/log/out" > "$T/log/no-asks.json" 2>/dev/null
ok "one card: choices appear only inside asks and no comment, attachment, chat id, description or link ref is emitted" "! grep -Eq 'Ship it|Hold it' '$T/log/no-asks.json' && jq -e '.questions[0].asks[0].choices | map(.label) == [\"Ship it\",\"Hold it\"]' '$T/log/out' >/dev/null && ! grep -Eq 'COMMENT_SECRET|ATTACH_SECRET|CHAT_SECRET|DESC_SECRET|AUTO_SECRET|FILE_SECRET|linear.app' '$T/log/out'"

echo "--- 3. several cards on one ticket, oldest first"
new_fx
LINKS3=$(jq -nc --argjson l "$(linear_link ENG-500)" '[$l]')
Q3=$(jq -nc '{eventId:"e3", gist:"g"}')
C3A=$(card_json u3a 4 "Card four" "$Q3" "$LINKS3")
C3B=$(card_json u3b 1 "Card one" "$Q3" "$LINKS3")
C3C=$(card_json u3c 2 "Card two" "$Q3" "$LINKS3")
C3D=$(card_json u3d 3 "Card three" "$Q3" "$LINKS3")
put_page1 "$(page_json qtest-bot "[$C3A,$C3B,$C3C,$C3D]")"
put_show u3a "$(show_json e3 "$(ms_ago 10)")"
put_show u3b "$(show_json e3 "$(ms_ago 30)")"
put_show u3c "$(show_json e3 "$(ms_ago 20)")"
put_show u3d "$(show_json e3 "$(ms_ago 20)")"
run_sf "$FX"
okj "several cards: all four rows are kept on the same ticket" '.questions | length == 4 and all(.[]; .issue == "ENG-500")' "$T/log/out"
okj "several cards: oldest since first and ties by card number" "(.questions | map(.number) == [1,2,3,4]) and (.questions | map(.since) == [\"$(iso_ago 30)\",\"$(iso_ago 20)\",\"$(iso_ago 20)\",\"$(iso_ago 10)\"])" "$T/log/out"

echo "--- 4. no ticket link"
new_fx
Q4=$(jq -nc '{eventId:"e4", gist:"No ticket link"}')
LINKS4='[{"kind":"automation","ref":"auto-1"},{"kind":"file","ref":"docs/notes.md"}]'
C4=$(card_json u4 8 "No ticket card" "$Q4" "$LINKS4")
put_page1 "$(page_json qtest-bot "[$C4]")"
put_show u4 "$(show_json e4 "$(ms_ago 5)")"
run_sf "$FX"
okj "no ticket: automation and file links give a null issue" '.questions | length == 1 and .[0].issue == null and .[0].title == "No ticket card"' "$T/log/out"

echo "--- 5. conflicting links"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-610" "$FX/state/claims/test-app/ENG-611"
T_CLAIM=$(iso_ago 10)
jq -nc --arg t "$T_CLAIM" '{issue:"ENG-610",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:10,dispatchId:"ctx_a"}' > "$FX/state/claims/test-app/ENG-610/state.json"
jq -nc --arg t "$T_CLAIM" '{issue:"ENG-611",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:11,dispatchId:"ctx_b"}' > "$FX/state/claims/test-app/ENG-611/state.json"
Q5=$(jq -nc '{eventId:"e5", gist:"Conflict"}')
L5A=$(jq -nc --argjson a "$(linear_link ENG-501)" --argjson b "$(linear_link ENG-502)" '[ $a, $b, {kind:"pr", ref:"acme/test-app#10"} ]')
C5A=$(card_json u5a 1 "Two Linear links" "$Q5" "$L5A")
L5B=$(jq -nc '[{kind:"pr", ref:"acme/test-app#10"},{kind:"pr", ref:"https://github.com/acme/test-app/pull/11"}]')
C5B=$(card_json u5b 2 "Two PR links" "$Q5" "$L5B")
L5C=$(jq -nc --argjson a "$(linear_link ENG-501)" --argjson b "$(linear_link ENG-501)" '[ $a, $b ]')
C5C=$(card_json u5c 3 "Same Linear link twice" "$Q5" "$L5C")
L5D=$(jq -nc '[{kind:"dispatch",ref:"ctx_a"},{kind:"dispatch",ref:"ctx_b"}]')
C5D=$(card_json u5d 4 "Two dispatch links" "$Q5" "$L5D")
put_page1 "$(page_json qtest-bot "[$C5A,$C5B,$C5C,$C5D]")"
for uid in u5a u5b u5c u5d; do put_show "$uid" "$(show_json e5 "$(ms_ago 20)")"; done
run_sf "$FX"
okj "conflicting links: linear conflict gives null without falling through to the PR link" '.questions | map(select(.number == 1))[0].issue == null' "$T/log/out"
okj "conflicting links: two PR links matching different claims give null" '.questions | map(select(.number == 2))[0].issue == null' "$T/log/out"
okj "conflicting links: the same Linear link twice resolves to its key" '.questions | map(select(.number == 3))[0].issue == "ENG-501"' "$T/log/out"
okj "conflicting links: two dispatch links matching different claims give null" '.questions | map(select(.number == 4))[0].issue == null' "$T/log/out"

echo "--- 6. approval plus card keeps ownerQueue and needsOwner"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-700"
AWAIT_SINCE=$(iso_ago 12)
STAGE_SINCE=$(iso_ago 15)
jq -nc --arg a "$AWAIT_SINCE" --arg t "$STAGE_SINCE" '{issue:"ENG-700",repo:"acme/test-app",stage:"awaiting-approval",awaitingSince:$a,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-700/state.json"
put_page1 "$(page_json qtest-bot '[]')"
run_sf "$FX"
ok "approval fixture baseline exits 0" "[ $RC = 0 ]"
BASE_QUEUE=$(jq -c '.ownerQueue' "$T/log/out")
BASE_OWNER=$(jq -c '.claims | map({issue, stage, status, statusReason, needsOwner, ownerAction})' "$T/log/out")
Q6=$(jq -nc '{eventId:"e6", gist:"Should this merge today?"}')
C6=$(card_json u6 9 "Approve merge question" "$Q6" "$(jq -nc --argjson l "$(linear_link ENG-700)" '[$l]')")
put_page1 "$(page_json qtest-bot "[$C6]")"
put_show u6 "$(show_json e6 "$(ms_ago 4)")"
run_sf "$FX"
ok "approval plus card exits 0" "[ $RC = 0 ]"
okj "approval plus card keeps the approve-merge ownerQueue row" '.ownerQueue | length == 1 and .[0].type == "approve-merge" and .[0].issue == "ENG-700"' "$T/log/out"
okj "approval plus card keeps claim status, needsOwner and ownerAction" '(.claims | length == 1) and (.claims[0].stage == "awaiting-approval") and (.claims[0].status == "needs-you-approve-merge") and (.claims[0].needsOwner == true) and ((.claims[0].ownerAction | type) == "string")' "$T/log/out"
ok "approval plus card keeps ownerQueue byte-identical to the baseline" "[ \"\$(jq -c '.ownerQueue' '$T/log/out')\" = '$BASE_QUEUE' ]"
ok "approval plus card keeps claims status, needsOwner and ownerAction identical to the baseline" "[ \"\$(jq -c '.claims | map({issue, stage, status, statusReason, needsOwner, ownerAction})' '$T/log/out')\" = '$BASE_OWNER' ]"
okj "approval plus card lists the card in questions" '.questions | length == 1 and .[0].number == 9 and .[0].issue == "ENG-700"' "$T/log/out"

echo "--- 7. failed page reads"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-720"
jq -nc --arg a "$(iso_ago 12)" --arg t "$(iso_ago 15)" '{issue:"ENG-720",repo:"acme/test-app",stage:"awaiting-approval",awaitingSince:$a,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-720/state.json"
assert_page_failure() { # LABEL
  ok "$1: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
  okj "$1: questions is null" '.questions == null' "$T/log/out"
  okj "$1: orca-questions is failed with the fixed message" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "failed" and .message == "orca questions read failed")' "$T/log/out"
  okj "$1: orca source stays ok" '(.sources | map(select(.name == "orca")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"
  okj "$1: claims keep their data" '.claims | type == "array" and length == 1 and .[0].issue == "ENG-720"' "$T/log/out"
  okj "$1: sweeps keep their data" '.sweeps | type == "array" and length == 5 and .[0].lastStatus == "ok"' "$T/log/out"
  okj "$1: ownerQueue keeps the approve-merge row" '.ownerQueue | type == "array" and length == 1 and .[0].type == "approve-merge" and .[0].issue == "ENG-720"' "$T/log/out"
}
mark_fail page1
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "failing page read"

reset_responses
put_page1 "$(page_json qtest-bot '[]' c2)"
mark_sleep cursor-c2 5
start_s=$(date +%s)
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" FACTORY_STATUS_QUESTIONS_TIMEOUT=1 run_sf "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "timed-out page read finishes under 4 seconds" "[ $elapsed -lt 4 ]"
assert_page_failure "timed-out page read"

reset_responses
put_page1 'not json'
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "malformed page read"

reset_responses
put_page1 '{"ok":false,"result":{"botId":"qtest-bot","items":[]}}'
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "non-ok page read"

reset_responses
put_page1 '{"ok":true,"result":{"botId":"bad id!","items":[]}}'
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "unusable botId page read"

reset_responses
put_page1 '{"ok":true,"result":{"botId":"qtest-bot","items":[],"nextCursor":"bad cursor!"}}'
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "invalid cursor page read"

reset_responses
put_page1 "$(page_json qtest-bot '[]' c2)"
mark_fail cursor-c2
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" run_sf "$FX"
assert_page_failure "failing second page read"

echo "--- 8. more than one page"
new_fx
Q8=$(jq -nc '{eventId:"e8", gist:"Paged question"}')
for spec in p1:1:30 p2:2:20 p3:3:10; do
  IFS=: read -r uid _ ago <<< "$spec"
  put_show "$uid" "$(show_json e8 "$(ms_ago "$ago")")"
done
C8P1=$(card_json p1 1 "Page one card" "$Q8" "[$(linear_link ENG-801)]")
C8P2=$(card_json p2 2 "Page two card" "$Q8" "[$(linear_link ENG-802)]")
put_page1 "$(page_json qtest-bot "[$C8P1]" c2)"
put_cursor c2 "$(page_json qtest-bot "[$C8P2]")"
run_sf "$FX"
okj "two pages: both pages merge in order" '.questions | map(.number) == [1,2] and map(.issue) == ["ENG-801","ENG-802"]' "$T/log/out"
okj "two pages: orca-questions stays ok" '.sources | map(select(.name == "orca-questions")) | .[0].state == "ok"' "$T/log/out"
ok "two pages: cursor page is read with --cursor" "grep -q '^orca bot item list --bot Factory Lead --status needs-you --limit 50 --json --cursor c2$' '$STUB_LOG'"

new_fx
for spec in t1:1:30 t2:2:20 t3:3:10; do
  IFS=: read -r uid _ ago <<< "$spec"
  put_show "$uid" "$(show_json e8 "$(ms_ago "$ago")")"
done
C8T1=$(card_json t1 1 "Turn one" "$Q8" "[$(linear_link ENG-811)]")
C8T2=$(card_json t2 2 "Turn two" "$Q8" "[$(linear_link ENG-812)]")
C8T3=$(card_json t3 3 "Turn three" "$Q8" "[$(linear_link ENG-813)]")
put_page1 "$(page_json qtest-bot "[$C8T1]" c2)"
put_cursor c2 "$(page_json qtest-bot "[$C8T2]" c3)"
put_cursor c3 "$(page_json qtest-bot "[$C8T3]")"
run_sf "$FX"
okj "three pages: all three pages merge oldest first" '.questions | map(.number) == [1,2,3] and map(.issue) == ["ENG-811","ENG-812","ENG-813"]' "$T/log/out"
ok "three pages: both cursor pages are read once" "[ \$(grep -c '^orca bot item list ' '$STUB_LOG') = 3 ] && grep -q -- '--cursor c3\$' '$STUB_LOG'"

new_fx
put_show t1 "$(show_json e8 "$(ms_ago 10)")"
put_page1 "$(page_json qtest-bot "[$C8T1]" c2)"
put_cursor c2 "$(page_json qtest-bot "[$C8T2]" c3)"
put_cursor c3 "$(page_json qtest-bot "[$C8T3]")"
STUB_ORCA_AUTOMATIONS="$AUTOS_Q" STUB_ORCA_RUNS_MAP="$RUNS_Q" FACTORY_STATUS_MAX_QUESTION_PAGES=2 run_sf "$FX"
okj "page cap: a cursor left after the cap gives questions null" '.questions == null' "$T/log/out"
okj "page cap: orca-questions is failed with the fixed message" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "failed" and .message == "orca questions read failed")' "$T/log/out"
ok "page cap: only the page cap number of list calls is made" "[ \$(grep -c '^orca bot item list ' '$STUB_LOG') = 2 ]"
ok "page cap: exit code is still 0" "[ $RC = 0 ]"

new_fx
put_show s1 "$(show_json e8 "$(ms_ago 20)")"
put_show s2 "$(show_json e8 "$(ms_ago 10)")"
C8S1=$(card_json s1 1 "Repeat one" "$Q8" "[$(linear_link ENG-821)]")
C8S2=$(card_json s2 2 "Repeat two" "$Q8" "[$(linear_link ENG-822)]")
put_page1 "$(page_json qtest-bot "[$C8S1]" c2)"
put_cursor c2 "$(page_json qtest-bot "[$C8S2]" c2)"
run_sf "$FX"
okj "repeated cursor: questions is null" '.questions == null' "$T/log/out"
okj "repeated cursor: orca-questions is failed with the fixed message" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "failed" and .message == "orca questions read failed")' "$T/log/out"
ok "repeated cursor: the repeated page is not read again" "[ \$(grep -c '^orca bot item list ' '$STUB_LOG') = 2 ]"
ok "repeated cursor: exit code is still 0" "[ $RC = 0 ]"

new_fx
put_show s1 "$(show_json e8 "$(ms_ago 20)")"
PAGE8IGNORE=$(page_json qtest-bot "[$C8S1]" c2)
put_page1 "$PAGE8IGNORE"
put_cursor c2 "$PAGE8IGNORE"
run_sf "$FX"
okj "ignored cursor: page 1 repeated as page 2 gives questions null" '.questions == null' "$T/log/out"
okj "ignored cursor: orca-questions is failed with the fixed message" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "failed" and .message == "orca questions read failed")' "$T/log/out"
ok "ignored cursor: the page is not read a third time" "[ \$(grep -c '^orca bot item list ' '$STUB_LOG') = 2 ]"
ok "ignored cursor: exit code is still 0" "[ $RC = 0 ]"

echo "--- 9. matching order and fallbacks"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-810" "$FX/state/claims/test-app/ENG-811"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-810",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:10,dispatchId:"ctx_aaa"}' > "$FX/state/claims/test-app/ENG-810/state.json"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-811",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:11,dispatchId:"ctx_bbb"}' > "$FX/state/claims/test-app/ENG-811/state.json"
Q9=$(jq -nc '{eventId:"e9", gist:"Match order"}')
L9A=$(jq -nc '[{kind:"pr",ref:"acme/test-app#10"},{kind:"dispatch",ref:"ctx_bbb"}]')
C9A=$(card_json m9a 1 "PR wins" "$Q9" "$L9A")
L9B=$(jq -nc '[{kind:"dispatch",ref:"ctx_bbb"}]')
C9B=$(card_json m9b 2 "Dispatch fallback" "$Q9" "$L9B")
L9C=$(jq -nc '[{kind:"pr",ref:"https://github.com/Acme/Test-App/pull/11"}]')
C9C=$(card_json m9c 3 "PR URL case insensitive" "$Q9" "$L9C")
L9D=$(jq -nc '[{kind:"pr",ref:"acme/test-app#999"},{kind:"dispatch",ref:"ctx_aaa"}]')
C9D=$(card_json m9d 4 "Unresolved PR falls back to dispatch" "$Q9" "$L9D")
put_page1 "$(page_json qtest-bot "[$C9A,$C9B,$C9C,$C9D]")"
for uid in m9a m9b m9c m9d; do put_show "$uid" "$(show_json e9 "$(ms_ago 15)")"; done
run_sf "$FX"
okj "matching order: PR link wins over a dispatch link" '.questions | map(select(.number == 1))[0].issue == "ENG-810"' "$T/log/out"
okj "matching order: dispatch link resolves when no PR link matches" '.questions | map(select(.number == 2))[0].issue == "ENG-811"' "$T/log/out"
okj "matching order: GitHub PR URL matches the repository slug case-insensitively" '.questions | map(select(.number == 3))[0].issue == "ENG-811"' "$T/log/out"
okj "matching order: an unresolved PR link falls through to the dispatch link" '.questions | map(select(.number == 4))[0].issue == "ENG-810"' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-820" "$FX/state/claims/test-app/ENG-821"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-820",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:20}' > "$FX/state/claims/test-app/ENG-820/state.json"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-821",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,dispatchId:"ctx_ccc"}' > "$FX/state/claims/test-app/ENG-821/state.json"
L9E=$(jq -nc '[{kind:"url",ref:"https://linear.app/acme/issue/ENG-820"}]')
C9E=$(card_json m9e 1 "Linear link without claims" "$Q9" "$L9E")
L9F=$(jq -nc '[{"kind":"pr","ref":"acme/test-app#20"}]')
C9F=$(card_json m9f 2 "PR link needs claims" "$Q9" "$L9F")
L9G=$(jq -nc '[{kind:"dispatch",ref:"ctx_ccc"}]')
C9G=$(card_json m9g 3 "Dispatch link needs claims" "$Q9" "$L9G")
put_page1 "$(page_json qtest-bot "[$C9E,$C9F,$C9G]")"
for uid in m9e m9f m9g; do put_show "$uid" "$(show_json e9 "$(ms_ago 15)")"; done
chmod 000 "$FX/state/claims"
run_sf "$FX"
chmod 755 "$FX/state/claims"
ok "claims failed: exits 0" "[ $RC = 0 ]"
okj "claims failed: questions is still an array of three rows" '.questions | length == 3' "$T/log/out"
okj "claims failed: a Linear link still resolves" '.questions | map(select(.number == 1))[0].issue == "ENG-820"' "$T/log/out"
okj "claims failed: a PR link needing claims gives null" '.questions | map(select(.number == 2))[0].issue == null' "$T/log/out"
okj "claims failed: a dispatch link needing claims gives null" '.questions | map(select(.number == 3))[0].issue == null' "$T/log/out"
okj "claims failed: the factory-files source is failed" '.sources | map(select(.name == "factory-files")) | .[0].state == "failed"' "$T/log/out"

echo "--- 9b. pull request owner and custom policy slug"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-840"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-840",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:10,dispatchId:"ctx_owner"}' > "$FX/state/claims/test-app/ENG-840/state.json"
Q9B=$(jq -nc '{eventId:"e9b", gist:"Owner match"}')
C9H=$(card_json m9h 1 "Other owner ref" "$Q9B" '[{"kind":"pr","ref":"otherorg/test-app#10"}]')
C9I=$(card_json m9i 2 "Other owner URL" "$Q9B" '[{"kind":"pr","ref":"https://github.com/otherorg/test-app/pull/10"}]')
C9J=$(card_json m9j 3 "Same owner ref" "$Q9B" '[{"kind":"pr","ref":"acme/test-app#10"}]')
C9K=$(card_json m9k 4 "Same owner URL" "$Q9B" '[{"kind":"pr","ref":"https://github.com/Acme/Test-App/pull/10"}]')
put_page1 "$(page_json qtest-bot "[$C9H,$C9I,$C9J,$C9K]")"
for uid in m9h m9i m9j m9k; do put_show "$uid" "$(show_json e9b "$(ms_ago 15)")"; done
run_sf "$FX"
okj "PR owner: another owner with the same repository name gets a null issue by ref" '.questions | map(select(.number == 1))[0].issue == null' "$T/log/out"
okj "PR owner: another owner with the same repository name gets a null issue by URL" '.questions | map(select(.number == 2))[0].issue == null' "$T/log/out"
okj "PR owner: the claim's own owner and repository matches by ref" '.questions | map(select(.number == 3))[0].issue == "ENG-840"' "$T/log/out"
okj "PR owner: the claim's own owner and repository matches by URL case-insensitively" '.questions | map(select(.number == 4))[0].issue == "ENG-840"' "$T/log/out"

new_fx
jq '.repositories["Test App"].slug = "app"' "$FX/intake-policy.json" > "$FX/pol.tmp" && mv "$FX/pol.tmp" "$FX/intake-policy.json"
mkdir -p "$FX/state/claims/app/ENG-850" "$FX/state/claims/app/ENG-851"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-850",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:20}' > "$FX/state/claims/app/ENG-850/state.json"
jq -nc --arg t "$(iso_ago 10)" '{issue:"ENG-851",stage:"dev",stageStartedAt:$t,prNumber:21}' > "$FX/state/claims/app/ENG-851/state.json"
C9L=$(card_json m9l 1 "Custom slug ref" "$Q9B" '[{"kind":"pr","ref":"acme/test-app#20"}]')
C9M=$(card_json m9m 2 "Custom slug URL" "$Q9B" '[{"kind":"pr","ref":"https://github.com/acme/test-app/pull/20"}]')
C9N=$(card_json m9n 3 "Custom slug fallback ref" "$Q9B" '[{"kind":"pr","ref":"acme/test-app#21"}]')
C9O=$(card_json m9o 4 "Custom slug other owner" "$Q9B" '[{"kind":"pr","ref":"otherorg/test-app#20"}]')
put_page1 "$(page_json qtest-bot "[$C9L,$C9M,$C9N,$C9O]")"
for uid in m9l m9m m9n m9o; do put_show "$uid" "$(show_json e9b "$(ms_ago 15)")"; done
run_sf "$FX"
ok "custom slug: claim repository is the policy slug app" "jq -e '.claims | map(select(.issue == \"ENG-850\"))[0].repository == \"app\"' '$T/log/out' >/dev/null"
okj "custom slug: own PR ref matches although the policy slug differs" '.questions | map(select(.number == 1))[0].issue == "ENG-850"' "$T/log/out"
okj "custom slug: own PR URL matches although the policy slug differs" '.questions | map(select(.number == 2))[0].issue == "ENG-850"' "$T/log/out"
okj "custom slug: own repository fallback without state repo still matches" '.questions | map(select(.number == 3))[0].issue == "ENG-851"' "$T/log/out"
okj "custom slug: another owner still gives a null issue" '.questions | map(select(.number == 4))[0].issue == null' "$T/log/out"

echo "--- 10. askCount, gist and null text"
new_fx
Q10A=$(jq -nc '{eventId:"e10a", gist:"ignored gist", decisions:[{question:"First decision question?"},{question:"Second?"},{question:"Third?"}]}')
Q10B=$(jq -nc '{eventId:"e10b", gist:"From the gist", decisions:[]}')
Q10C=$(jq -nc '{eventId:"e10c"}')
Q10D=$(jq -nc '{gist:""}')
C10A=$(card_json a10a 1 "Several decisions" "$Q10A" '[]')
C10B=$(card_json a10b 2 "Gist fallback" "$Q10B" '[]')
C10C=$(card_json a10c 3 "No question" "$Q10C" '[]')
C10D=$(card_json a10d 4 "Empty gist" "$Q10D" '[]')
put_page1 "$(page_json qtest-bot "[$C10A,$C10B,$C10C,$C10D]")"
put_show a10a "$(show_json e10a "$(ms_ago 40)")"
put_show a10b "$(show_json e10b "$(ms_ago 30)")"
put_show a10c "$(show_json e10c "$(ms_ago 20)")"
run_sf "$FX"
okj "askCount counts non-empty decisions and text uses the first decision" '.questions | map(select(.number == 1))[0] | .askCount == 3 and .text == "First decision question?"' "$T/log/out"
okj "empty decisions fall back to gist with askCount 1" '.questions | map(select(.number == 2))[0] | .askCount == 1 and .text == "From the gist"' "$T/log/out"
okj "a card with no question has text null and askCount 1" '.questions | map(select(.number == 3))[0] | .askCount == 1 and .text == null' "$T/log/out"
okj "an empty gist has text null and askCount 1" '.questions | map(select(.number == 4))[0] | .askCount == 1 and .text == null' "$T/log/out"

echo "--- 11. cleaning and truncation"
new_fx
LONG_TITLE=$(printf 'T%.0s' $(seq 1 260))
LONG_TEXT=$(printf 'Q%.0s' $(seq 1 620))
TITLE11=$(printf 'Line\tOne\nTwo /Users/alice/private/file %s/secret/part Tail' "$HOME")
TEXT11=$(printf 'Text\tone\nTwo /Users/bob/private/file %s/secret/text Tail' "$HOME")
Q11A=$(jq -nc --arg t "$TEXT11" '{eventId:"e11a", decisions:[{question:$t}]}')
C11A=$(jq -nc --arg title "$TITLE11" --argjson q "$Q11A" '{uid:"c11a", number:1, title:$title, question:$q, links:[{kind:"url",ref:"https://linear.app/acme/issue/ENG-901"}]}')
Q11B=$(jq -nc --arg t "$LONG_TEXT" '{eventId:"e11b", decisions:[{question:$t}]}')
C11B=$(jq -nc --arg title "$LONG_TITLE" --argjson q "$Q11B" '{uid:"c11b", number:2, title:$title, question:$q, links:[]}')
Q11C=$(jq -nc '{eventId:"e11c", decisions:[{question:"/Users/carol/private/file"}], gist:"ok"}')
C11C=$(jq -nc --argjson q "$Q11C" '{uid:"c11c", number:3, title:"/Users/carol/private/file", question:$q, links:[]}')
Q11D=$(jq -nc '{eventId:"e11d", decisions:[{question:"/home/alice/key"}], gist:"ok"}')
C11D=$(jq -nc --argjson q "$Q11D" '{uid:"c11d", number:4, title:"/var/folders/x/repo", question:$q, links:[]}')
Q11E=$(jq -nc '{eventId:"e11e", decisions:[{question:"Ask /var/folders/x/repo and /home/alice/key now"}], gist:"ok"}')
C11E=$(jq -nc --argjson q "$Q11E" '{uid:"c11e", number:5, title:"/Users/alice/My Project/secret.txt", question:$q, links:[]}')
put_page1 "$(page_json qtest-bot "[$C11A,$C11B,$C11C,$C11D,$C11E]")"
put_show c11a "$(show_json e11a "$(ms_ago 50)")"
put_show c11b "$(show_json e11b "$(ms_ago 40)")"
put_show c11c "$(show_json e11c "$(ms_ago 30)")"
put_show c11d "$(show_json e11d "$(ms_ago 20)")"
put_show c11e "$(show_json e11e "$(ms_ago 10)")"
run_sf "$FX"
okj "cleaning: control characters become spaces and paths are stripped" '.questions | map(select(.number == 1))[0] | (.title | startswith("Line One Two")) and (.title | contains("Tail")) and (.title | test("[[:cntrl:]]") | not) and (.title | contains("/Users/") | not) and (.text | startswith("Text one Two")) and (.text | test("[[:cntrl:]]") | not)' "$T/log/out"
okj "cleaning: long title caps at 200 and long text caps at 500" '.questions | map(select(.number == 2))[0] | (.title | length == 200) and (.text | length == 500)' "$T/log/out"
okj "cleaning: a path-only title becomes an empty string and a path-only text becomes null" '.questions | map(select(.number == 3))[0] | .title == "" and .text == null' "$T/log/out"
okj "cleaning: var, home and spaced Users paths are removed" '.questions | map(select(.number == 4))[0] | .title == "" and .text == null' "$T/log/out"
okj "cleaning: var and home paths inside text are removed" '.questions | map(select(.number == 5))[0] | .title == "" and (.text | contains("/var/") | not) and (.text | contains("/home/") | not) and (.text | contains("Project") | not) and (.text | contains("now"))' "$T/log/out"
ok "cleaning: no /Users/, /home/, /var/folders/ or HOME path appears anywhere in the output" "! grep -Fq '/Users/' '$T/log/out' && ! grep -Fq '/home/' '$T/log/out' && ! grep -Fq '/var/folders/' '$T/log/out' && ! grep -Fq 'Project/secret' '$T/log/out' && ! grep -Fq '$HOME' '$T/log/out'"
ok "cleaning: no control character escape appears in the title or text" "! grep -Eq '\\\\[tnr]' '$T/log/out'"

echo "--- 11b. path cleaning keeps prose, links and slash words"
# One table of input|full expected output, checked against both title and text.
# An empty expected value means the title is "" and the text is null.
run_path_table() { # LABEL HOME_VALUE TABLE_FILE
  local label=$1 home=$2 table=$3 items="" idx=0 input expected card row
  new_fx
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    idx=$((idx+1))
    input=${row%%|*}
    card=$(jq -nc --arg uid "tp-$idx" --argjson num "$idx" --arg in "$input" --arg e "ep-$idx" '{uid:$uid, number:$num, title:$in, question:{eventId:$e, decisions:[{question:$in}]}, links:[]}')
    if [ -n "$items" ]; then items="$items,$card"; else items="$card"; fi
  done < "$table"
  put_page1 "$(page_json qtest-bot "[$items]")"
  HOME="$home" FACTORY_STATUS_MAX_QUESTION_LOOKUPS=1 run_sf "$FX"
  idx=0
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    idx=$((idx+1))
    input=${row%%|*}
    expected=${row#*|}
    if jq -e --arg exp "$expected" --argjson num "$idx" '.questions | map(select(.number == $num))[0] | if ($exp | length) == 0 then (.title == "" and .text == null) else (.title == $exp and .text == $exp) end' "$T/log/out" >/dev/null 2>&1; then
      echo "PASS  $label row $idx: $input"; pass=$((pass+1))
    else
      echo "FAIL  $label row $idx: $input"; fail=$((fail+1))
    fi
  done < "$table"
}

# Home folder under a standard root.
cat > "$T/paths-standard.txt" <<'TABLE'
Should /etc/hosts be edited, or should we use A/B testing?|Should  be edited, or should we use A/B testing?
Delete /tmp/cache, then keep the old API and/or add v2?|Delete , then keep the old API and/or add v2?
Open file:///Users/alice/secret/key.pem now?|Open  now?
See log:/home/alice/run.log|See log:
/Users/alice/My Project/secret.txt|
Ask about /Users/alice/My Project/secret.txt now?|Ask about  now?
Run /tmp/a; then /home/b? Stored at /var/c. Done.|Run ; then ? Stored at . Done.
Ask /etc/hosts?|Ask ?
Stored at /tmp/cache.|Stored at .
key=/home/alice/key.pem|key=
Open (/tmp/cache) now|Open () now
Run '/tmp/cache' now|Run '' now
Run "/tmp/cache" now|Run "" now
Run `/tmp/cache` now|Run `` now
See https://github.com/acme/app/pull/1 now|See https://github.com/acme/app/pull/1 now
See https://github.com/acme/app/tmp/secret now|See https://github.com/acme/app/tmp/secret now
See https://github.com/acme/app/home/alice now|See https://github.com/acme/app/home/alice now
Use and/or and A/B and 24/7 now|Use and/or and A/B and 24/7 now
Check /tmp/a then use 24/7 with A/B and/or|Check  then use 24/7 with A/B and/or
Ask /etc/hosts and/or A/B 24/7 still|Ask  and/or A/B 24/7 still
Open file:///home/alice/run.log, ok|Open , ok
/Users/alice/.ssh/id_rsa|
Edit /Users/alice/.orca/software-factory/policy.json now?|Edit  now?
/Users/alice/Code/repo/.env|
file:///Users/alice/.aws/credentials|
/tmp/../etc/passwd|
/Users/alice/foo(1)/secret.txt|
The key is in /Users/alice/.ssh/id_rsa.|The key is in .
Open (/Users/alice/.ssh/config) now|Open () now
Is it (see /tmp/foo(1)/a.txt)?|Is it (see )?
Copy /tmp/a.txt to /home/bob/.cache/b.txt today|Copy  to  today
Delete /tmp/cache.d, then keep docs/guide.md and/or drop it?|Delete , then keep docs/guide.md and/or drop it?
/Users/alice/My Project/.env|
Read /Users/alice/My Project/.git/config now|Read  now
Read /Users/alice/Büro/ünïcode.txt now|Read  now
/home/алиса/файл.txt|
Save in /tmp/a,b/c.txt please|Save in  please
See https://example.com/home/alice/.ssh/x and https://example.com/tmp/a.b now|See https://example.com/home/alice/.ssh/x and https://example.com/tmp/a.b now
Docs at https://example.com/Users/bob/file.txt, ok?|Docs at https://example.com/Users/bob/file.txt, ok?
Open file://localhost/Users/alice/.env now|Open  now
Use [the log](/tmp/run.log) or [/tmp/b]|Use [the log]() or []
Read /tmp/My\ Dir/a\ b.txt, ok|Read , ok
See _/tmp/it_ and **/tmp/bold**|See _ and **
Keep my_dir/tmp/x and a.b/c(d)/e and ../tmp/y|Keep my_dir/tmp/x and a.b/c(d)/e and ../tmp/y
Reply by 12/31, or 1/2?|Reply by 12/31, or 1/2?
Use /tmp/A. Then B/C testing|Use . Then B/C testing
Check /tmp/Cache, Then A/B testing|Check , Then A/B testing
Check /tmp/Cache; Then A/B testing|Check ; Then A/B testing
Check /tmp/Cache: Then A/B testing|Check : Then A/B testing
Check (/tmp/Cache) Then A/B testing|Check () Then A/B testing
Is /tmp/x?! Or /tmp/y...|Is ?! Or ...
PATH=/usr/bin:/bin:/opt/homebrew/bin done|PATH= done
See http://localhost:3000/tmp/x and s3://bucket/home/alice/key|See http://localhost:3000/tmp/x and s3://bucket/home/alice/key
TABLE
run_path_table "path cleaning table" /Users/alice "$T/paths-standard.txt"
ok "path cleaning table: no path piece is left anywhere in the output" "! grep -Eq 'id_rsa|policy\\.json|credentials|passwd|\\.env|key\\.pem|run\\.log|secret\\.txt' '$T/log/out'"

# Home folder outside the standard roots: removed through \$HOME, with the rest of the path.
cat > "$T/paths-home.txt" <<'TABLE'
/data/alice/.ssh/id_rsa|
Edit /data/alice/My Project/.env, then stop|Edit , then stop
Kept in /data/alice now|Kept in  now
Open file:///data/alice/notes(1).txt.|Open .
Other /data/alicia/file stays|Other /data/alicia/file stays
Read /srv/x.txt and /data/alice/Büro/ü.txt, ok?|Read  and , ok?
TABLE
run_path_table "path cleaning table (other home)" /data/alice "$T/paths-home.txt"
ok "path cleaning table (other home): no home path piece is left in the output" "! grep -Eq '/data/alice/|id_rsa|notes|\\.env' '$T/log/out'"

echo "--- 12. failed, timed-out and capped show lookups"
new_fx
Q12=$(jq -nc '{eventId:"e12", gist:"Show lookup"}')
C12A=$(card_json s12a 1 "Show ok" "$Q12" '[]')
C12B=$(card_json s12b 2 "Show fail" "$Q12" '[]')
C12C=$(card_json s12c 3 "Show malformed" "$Q12" '[]')
C12D=$(card_json s12d 4 "Show ok too" "$Q12" '[]')
put_page1 "$(page_json qtest-bot "[$C12A,$C12B,$C12C,$C12D]")"
put_show s12a "$(show_json e12 "$(ms_ago 30)")"
mark_fail show-s12b
put_show s12c 'not json'
put_show s12d "$(show_json e12 "$(ms_ago 10)")"
run_sf "$FX"
ok "failed shows: exits 0" "[ $RC = 0 ]"
okj "failed shows: only the failed and malformed cards have null since" '.questions | length == 4 and (map(select(.number == 1))[0].since != null) and (map(select(.number == 2))[0].since == null) and (map(select(.number == 3))[0].since == null) and (map(select(.number == 4))[0].since != null)' "$T/log/out"
okj "failed shows: null since rows are ordered last by number" '.questions | map(.number) == [1,4,2,3]' "$T/log/out"
okj "failed shows: orca-questions stays ok" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"

new_fx
put_show s12a "$(show_json e12 "$(ms_ago 30)")"
mark_sleep show-s12a 1
mark_sleep show-s12b 20
put_page1 "$(page_json qtest-bot "[$C12A,$C12B]")"
start_s=$(date +%s)
FACTORY_STATUS_QUESTIONS_TIMEOUT=4 run_sf "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "timed-out show: returns before the slow lookup ends and exits 0" "[ $RC = 0 ] && [ $elapsed -lt 12 ]"
okj "timed-out show: only the timed-out card has null since and the source stays ok" '.questions as $q | ($q | length == 2) and (($q | map(select(.number == 1))[0].since) != null) and (($q | map(select(.number == 2))[0].since) == null) and ((.sources | map(select(.name == "orca-questions")) | .[0].state) == "ok")' "$T/log/out"

new_fx
put_show c12a "$(show_json e12 "$(ms_ago 30)")"
put_show c12b "$(show_json e12 "$(ms_ago 20)")"
put_show c12c "$(show_json e12 "$(ms_ago 10)")"
C12E=$(card_json c12a 1 "Cap one" "$Q12" '[]')
C12F=$(card_json c12b 2 "Cap two" "$Q12" '[]')
C12G=$(card_json c12c 3 "Cap three" "$Q12" '[]')
put_page1 "$(page_json qtest-bot "[$C12E,$C12F,$C12G]")"
: > "$STUB_LOG"
FACTORY_STATUS_MAX_QUESTION_LOOKUPS=2 run_sf "$FX"
ok "capped lookups: exits 0 and makes two show calls" "[ $RC = 0 ] && [ \$(grep -c '^orca bot item show ' '$STUB_LOG') = 2 ]"
okj "capped lookups: only the cards past the cap have null since" '.questions | length == 3 and (map(select(.number == 1))[0].since != null) and (map(select(.number == 2))[0].since != null) and (map(select(.number == 3))[0].since == null)' "$T/log/out"
okj "capped lookups: orca-questions stays ok" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"

new_fx
ITEMS27=""
for n in $(seq 1 27); do
  card27=$(card_json "c27-$n" "$n" "Cap card $n" "$Q12" '[]' | jq -c --argjson created "$(( (NOW_EPOCH - n * 60) * 1000 ))" '. + {createdAt: $created}')
  if [ -n "$ITEMS27" ]; then ITEMS27="$ITEMS27,$card27"; else ITEMS27="$card27"; fi
done
put_page1 "$(page_json qtest-bot "[$ITEMS27]")"
for n in $(seq 1 27); do put_show "c27-$n" "$(show_json e12 "$(ms_ago "$n")")"; done
: > "$STUB_LOG"
run_sf "$FX"
ok "default lookup cap: exits 0 and makes 25 show calls for 27 cards" "[ $RC = 0 ] && [ \$(grep -c '^orca bot item show ' '$STUB_LOG') = 25 ]"
okj "default lookup cap: oldest cards are looked up first and the newest two keep null since" '.questions | length == 27 and .[0].number == 27 and .[0].since == "'"$(iso_ago 27)"'" and (map(select(.number == 1))[0].since == null) and (map(select(.number == 2))[0].since == null) and .[-1].number == 2 and .[-2].number == 1' "$T/log/out"
ok "default lookup cap: newest cards c27-1 and c27-2 are not looked up" "! grep -Eq '^orca bot item show c27-(1|2) --json$' '$STUB_LOG' && grep -q '^orca bot item show c27-27 --json$' '$STUB_LOG'"

echo "--- 13. only read-only Orca calls"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-830"
jq -nc --arg t "$(iso_ago 5)" '{issue:"ENG-830",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,dispatchId:"disp-q-830"}' > "$FX/state/claims/test-app/ENG-830/state.json"
put_page1 "$(page_json qtest-bot "[$(card_json ro1 1 "Read only card" "$Q12" "[$(linear_link ENG-830)]")]")"
put_show ro1 "$(show_json e12 "$(ms_ago 5)")"
run_sf "$FX"
ok "read-only fixture exits 0" "[ $RC = 0 ]"
ok "read-only fixture makes list and show calls" "grep -q '^orca bot item list --bot Factory Lead --status needs-you --limit 50 --json$' '$STUB_LOG' && grep -q '^orca bot item show ro1 --json$' '$STUB_LOG'"
ok "only allowed read-only Orca calls appear in the log" "! grep -Ev '^orca (automations list --json|automations runs --id [A-Za-z0-9_.:-]+ --limit 1 --json|orchestration worker-show --dispatch [A-Za-z0-9_.:-]+ --json --full|bot item list --bot Factory Lead --status needs-you --limit 50 --json( --cursor [A-Za-z0-9:_.-]+)?|bot item show [A-Za-z0-9_.:-]+ --json)$' '$STUB_LOG' | grep -q ."
ok "no write-side orca bot item command appears" "! grep -Eq '^orca bot item (add|set|link|remove|delete|archive)' '$STUB_LOG'"

echo "--- 14. card reads overlap the other Orca reads"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-940"
jq -nc --arg t "$(iso_ago 5)" '{issue:"ENG-940", repo:"acme/test-app", stage:"dev", stageStartedAt:$t, dispatchId:"disp-940"}' > "$FX/state/claims/test-app/ENG-940/state.json"
AUTOS_F2=$(jq -nc --argjson ms "$(( (NOW_EPOCH - 120) * 1000 ))" '{ok:true,result:{automations:[{id:"q-intake",name:"Factory intake sweep",enabled:true,lastRunAt:$ms}]}}')
Q14=$(jq -nc '{eventId:"e14", gist:"Overlap question"}')
C14=$(card_json ov1 1 "Overlap card" "$Q14" '[]')
put_page1 "$(page_json qtest-bot "[$C14]" c2)"
put_cursor c2 "$(page_json qtest-bot '[]')"
mark_sleep cursor-c2 1
mark_fail show-ov1
start_s=$(date +%s)
STUB_Q_LIST_PAIR=worker STUB_Q_WORKER_PAIR=page1 STUB_Q_SHOW_PAIR=runs STUB_Q_RUNS_PAIR=show-ov1 STUB_ORCA_AUTOMATIONS="$AUTOS_F2" FACTORY_STATUS_ORCA_TIMEOUT=30 FACTORY_STATUS_QUESTIONS_TIMEOUT=30 run_sf "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "overlap: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "overlap: worker-show, cursor page, show and automations runs were all called" "grep -q '^orca orchestration worker-show --dispatch disp-940 --json --full$' '$STUB_LOG' && grep -q '^orca bot item list --bot Factory Lead --status needs-you --limit 50 --json --cursor c2$' '$STUB_LOG' && grep -q '^orca bot item show ov1 --json$' '$STUB_LOG' && grep -q '^orca automations runs --id q-intake --limit 1 --json$' '$STUB_LOG'"
ok "overlap: the card page read and the per-claim worker read each recorded the other in flight" "paired page1 worker && no_wait_out page1 worker"
ok "overlap: the card show read and the automations runs read each recorded the other in flight" "paired show-ov1 runs && no_wait_out show-ov1 runs"
ok "overlap: the command finishes under the 45 second hang guard" "[ $elapsed -lt 45 ]"
okj "overlap: the card is kept with null since because its show failed" '.questions | length == 1 and .[0].number == 1 and .[0].since == null' "$T/log/out"
okj "overlap: orca-questions stays ok after a failed show" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"

echo "--- 15. card reads overlap the --remote Linear round"
new_fx
jq '.linear.teams = ["Test Team"]' "$FX/intake-policy.json" > "$FX/policy.tmp" && mv "$FX/policy.tmp" "$FX/intake-policy.json"
Q15=$(jq -nc '{eventId:"e15", gist:"Remote overlap question"}')
C15=$(card_json ov2 1 "Remote overlap card" "$Q15" '[]')
put_page1 "$(page_json qtest-bot "[$C15]")"
mark_fail show-ov2
: > "$STUB_LOG"
start_s=$(date +%s)
STUB_Q_SHOW_PAIR=needs STUB_Q_NEEDS_PAIR=show-ov2 FACTORY_STATUS_QUESTIONS_TIMEOUT=30 FACTORY_STATUS_REMOTE_TIMEOUT=30 run_sf "$FX" --remote
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "remote overlap: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "remote overlap: Linear list-issues and card show were both called" "grep -q '^orca linear list-issues --team Test Team --label needs-human --state open --limit 50 --json$' '$STUB_LOG' && grep -q '^orca bot item show ov2 --json$' '$STUB_LOG'"
ok "remote overlap: the remote Linear read and the card show each recorded the other in flight" "paired needs show-ov2 && no_wait_out needs show-ov2"
ok "remote overlap: the command finishes under the 45 second hang guard" "[ $elapsed -lt 45 ]"
okj "remote overlap: the card is kept with null since and orca-questions stays ok" '(.questions | length == 1 and .[0].number == 1 and .[0].since == null) and ((.sources | map(select(.name == "orca-questions")) | .[0].state) == "ok")' "$T/log/out"

echo "--- 16. asks: one question with choices"
new_fx
Q16=$(jq -nc '{eventId:"e16", gist:"g", text:"plain", decisions:[{question:"Which color?", replies:[{label:"Red", detail:"Warm", recommended:true},{label:"Blue", detail:null, recommended:false},{label:"Green"}], multi:false}]}')
C16=$(card_json c16 1 "Color card" "$Q16" '[]')
put_page1 "$(page_json qtest-bot "[$C16]")"
put_show c16 "$(show_json e16 "$(ms_ago 10)")"
run_sf "$FX"
ok "one question asks: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "one question asks: text, choices in order, details, one recommended, multiple false, freeText true and id 32 hex" '
  .questions[0].asks | length == 1 and
  (.[0].id | type == "string" and test("^[0-9a-f]{32}$")) and
  .[0].text == "Which color?" and .[0].shortened == false and
  (.[0].choices | map(.label) == ["Red","Blue","Green"]) and
  .[0].choices[0].detail == "Warm" and .[0].choices[1].detail == null and .[0].choices[2].detail == null and
  .[0].choices[0].recommended == true and .[0].choices[1].recommended == false and .[0].choices[2].recommended == false and
  ([.[0].choices[] | select(.recommended == true)] | length) == 1 and
  .[0].multiple == false and .[0].freeText == true
' "$T/log/out"
okj "one question asks: row text and askCount are unchanged" '.questions[0] | .text == "Which color?" and .askCount == 1' "$T/log/out"

echo "--- 17. asks: several questions"
new_fx
Q17=$(jq -nc '{eventId:"e17", gist:"g", decisions:[
  {question:"First question?", replies:[{label:"A"},{label:"B", recommended:true}]},
  {question:"Second question?", replies:[{label:"C"}], multi:true},
  {question:"Third question?", replies:[]}
]}')
C17=$(card_json c17 3 "Several questions" "$Q17" '[]')
put_page1 "$(page_json qtest-bot "[$C17]")"
put_show c17 "$(show_json e17 "$(ms_ago 10)")"
run_sf "$FX"
okj "several questions asks: all present in order with their own choices" '.questions[0].asks | map(.text) == ["First question?","Second question?","Third question?"] and map(.choices | map(.label)) == [["A","B"],["C"],[]]' "$T/log/out"
okj "several questions asks: one multi is true and the others are false" '.questions[0].asks | map(.multiple) == [false,true,false]' "$T/log/out"
okj "several questions asks: all ids are different 32 hex values" '.questions[0].asks as $a | ($a | length) == 3 and all($a[]; (.id | type) == "string" and (.id | test("^[0-9a-f]{32}$"))) and (($a | map(.id) | unique | length) == 3)' "$T/log/out"
okj "several questions asks: row text and askCount are as today" '.questions[0] | .text == "First question?" and .askCount == 3' "$T/log/out"

echo "--- 18. asks: questions without choices"
new_fx
Q18A=$(jq -nc '{eventId:"e18a", gist:"Gist only question?"}')
Q18B=$(jq -nc '{eventId:"e18b", gist:"ignored", decisions:[{question:"Decision without choices?", replies:[]}]}')
Q18C=$(jq -nc '{eventId:"e18c", text:"Fallback text question?"}')
C18A=$(card_json c18a 1 "Gist only" "$Q18A" '[]')
C18B=$(card_json c18b 2 "Empty replies" "$Q18B" '[]')
C18C=$(card_json c18c 3 "Text fallback" "$Q18C" '[]')
put_page1 "$(page_json qtest-bot "[$C18A,$C18B,$C18C]")"
put_show c18a "$(show_json e18a "$(ms_ago 30)")"
put_show c18b "$(show_json e18b "$(ms_ago 20)")"
put_show c18c "$(show_json e18c "$(ms_ago 10)")"
run_sf "$FX"
okj "no choices asks: gist only card gives one ask with empty choices" '.questions | map(select(.number == 1))[0].asks | length == 1 and .[0].text == "Gist only question?" and .[0].choices == [] and .[0].multiple == false and .[0].freeText == true' "$T/log/out"
okj "no choices asks: decision with replies [] gives one ask with empty choices" '.questions | map(select(.number == 2))[0].asks | length == 1 and .[0].text == "Decision without choices?" and .[0].choices == [] and .[0].freeText == true' "$T/log/out"
okj "no choices asks: plain text fallback gives one ask with empty choices" '.questions | map(select(.number == 3))[0].asks | length == 1 and .[0].text == "Fallback text question?" and .[0].choices == []' "$T/log/out"

echo "--- 19. asks: stable ids and id changes"
id_status_for() { # QUESTION_JSON [PRE_CARD_JSON]
  local q=$1 pre=${2:-} items card
  new_fx
  card=$(card_json idcard 1 "ID card" "$q" '[]')
  if [ -n "$pre" ]; then items="[$pre,$card]"; else items="[$card]"; fi
  put_page1 "$(page_json qtest-bot "$items")"
  run_sf "$FX"
  jq -r '.questions | map(select(.number == 1))[0].asks[0].id // ""' "$T/log/out" 2>/dev/null
}
check_id_diff() { # NAME QUESTION_JSON
  local name=$1 q=$2 got
  got=$(id_status_for "$q")
  if [ -n "$got" ] && [ -n "$BASE_ID" ] && [ "$got" != "$BASE_ID" ]; then
    echo "PASS  ids: changing $name changes the id"; pass=$((pass+1))
  else
    echo "FAIL  ids: changing $name changes the id"; fail=$((fail+1))
  fi
}
ID_BASE_Q=$(jq -nc --arg q "Which option?" '{eventId:"eid-1", decisions:[{question:$q, replies:[{label:"Alpha", detail:"first detail", recommended:true},{label:"Beta", detail:"second detail", recommended:false}], multi:false}]}')
BASE_ID=$(id_status_for "$ID_BASE_Q")
SAME_ID=$(id_status_for "$ID_BASE_Q")
ok "ids: the same card twice gives the same 32 hex id" "[ -n '$BASE_ID' ] && [ \$(printf '%s' '$BASE_ID' | grep -Ec '^[0-9a-f]{32}\$') = 1 ] && [ '$SAME_ID' = '$BASE_ID' ]"
OTHER_Q=$(jq -nc '{eventId:"eother", gist:"Another card"}')
PRE_CARD=$(card_json othercard 2 "Other card" "$OTHER_Q" '[]')
PRE_ID=$(id_status_for "$ID_BASE_Q" "$PRE_CARD")
ok "ids: another card listed before it keeps the same id" "[ -n '$PRE_ID' ] && [ '$PRE_ID' = '$BASE_ID' ]"
check_id_diff "question text" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].question = "Which other option?"')"
check_id_diff "a choice label" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].replies[0].label = "Alpha changed"')"
check_id_diff "a choice detail" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].replies[0].detail = "first detail changed"')"
check_id_diff "choice order" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].replies = [.decisions[0].replies[1], .decisions[0].replies[0]]')"
check_id_diff "the recommended choice" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].replies[0].recommended = false | .decisions[0].replies[1].recommended = true')"
check_id_diff "multiple" "$(printf '%s' "$ID_BASE_Q" | jq -c '.decisions[0].multi = true')"
check_id_diff "the event id" "$(printf '%s' "$ID_BASE_Q" | jq -c '.eventId = "eid-2"')"
QCAP_BASE=$(printf 'C%.0s' $(seq 1 500))
QCAP_OVER="${QCAP_BASE}D"
CAP_Q=$(jq -nc --arg q "$QCAP_BASE" '{eventId:"ecap", decisions:[{question:$q, replies:[{label:"Yes"}]}]}')
CAP_OVER_Q=$(jq -nc --arg q "$QCAP_OVER" '{eventId:"ecap", decisions:[{question:$q, replies:[{label:"Yes"}]}]}')
CAP_ID=$(id_status_for "$CAP_Q")
CAP_OVER_ID=$(id_status_for "$CAP_OVER_Q")
ok "ids: a change past the 500 character cap changes the id" "[ -n '$CAP_ID' ] && [ -n '$CAP_OVER_ID' ] && [ '$CAP_ID' != '$CAP_OVER_ID' ]"

echo "--- 20. asks: untrusted plain text, caps and shortening"
new_fx
TEXT20=$(printf 'Question\twith\ncontrol /Users/alice/secret/file still here')
LABEL20=$(printf 'Choice\rlabel /tmp/cache keeps going')
DETAIL20=$(printf 'Detail\tvalue /Users/bob/private/key ends')
Q20A=$(jq -nc --arg t "$TEXT20" --arg l "$LABEL20" --arg d "$DETAIL20" '{eventId:"e20a", decisions:[{question:$t, replies:[{label:$l, detail:$d}]}]}')
S500=$(printf 'A%.0s' $(seq 1 500)); S501="${S500}B"
L200=$(printf 'L%.0s' $(seq 1 200)); L201="${L200}M"
D500=$(printf 'D%.0s' $(seq 1 500)); D501="${D500}E"
Q20B=$(jq -nc --arg t "$S500" --arg l "$L200" --arg d "$D500" '{eventId:"e20b", decisions:[{question:$t, replies:[{label:$l, detail:$d}]}]}')
Q20C=$(jq -nc --arg t "$S501" --arg l "$L201" --arg d "$D501" '{eventId:"e20c", decisions:[{question:$t, replies:[{label:$l, detail:$d}]}]}')
LONGPATH='/Users/alice/very/long/secret/path/that/is/definitely/over/ninety/characters/long/file.txt'
RAWPATH=$(printf 'P%.0s' $(seq 1 350))" $LONGPATH "$(printf 'Q%.0s' $(seq 1 100))
RAWPATH_LABEL=$(printf 'L%.0s' $(seq 1 100))" $LONGPATH "$(printf 'M%.0s' $(seq 1 50))
Q20D=$(jq -nc --arg t "$RAWPATH" --arg l "$RAWPATH_LABEL" '{eventId:"e20d", decisions:[{question:$t, replies:[{label:$l}]}]}')
C20A=$(card_json c20a 1 "Untrusted" "$Q20A" '[]')
C20B=$(card_json c20b 2 "At cap" "$Q20B" '[]')
C20C=$(card_json c20c 3 "Over cap" "$Q20C" '[]')
C20D=$(card_json c20d 4 "Path over cap" "$Q20D" '[]')
put_page1 "$(page_json qtest-bot "[$C20A,$C20B,$C20C,$C20D]")"
for spec in c20a:e20a c20b:e20b c20c:e20c c20d:e20d; do uid=${spec%%:*}; eid=${spec#*:}; put_show "$uid" "$(show_json "$eid" "$(ms_ago 20)")"; done
run_sf "$FX"
okj "untrusted asks text: control characters and paths are removed from text, label and detail" '
  .questions | map(select(.number == 1))[0].asks[0] as $a |
  ($a.text | test("[[:cntrl:]]") | not) and ($a.text | contains("/Users/") | not) and ($a.text | contains("Question")) and ($a.text | contains("still here")) and
  ($a.choices[0].label | test("[[:cntrl:]]") | not) and ($a.choices[0].label | contains("/tmp/") | not) and ($a.choices[0].label | contains("Choice")) and ($a.choices[0].label | contains("keeps going")) and
  ($a.choices[0].detail | test("[[:cntrl:]]") | not) and ($a.choices[0].detail | contains("/Users/") | not) and ($a.choices[0].detail | contains("Detail")) and ($a.choices[0].detail | contains("ends"))
' "$T/log/out"
okj "untrusted asks shortening: path removal does not mark shortened" '.questions | map(select(.number == 1))[0].asks[0] | .shortened == false and .choices[0].shortened == false' "$T/log/out"
if jq -e --arg s500 "$S500" --arg l200 "$L200" --arg d500 "$D500" '
  .questions | map(select(.number == 2))[0].asks[0] as $a |
  ($a.text | length) == 500 and ($a.text == $s500) and $a.shortened == false and
  ($a.choices[0].label | length) == 200 and ($a.choices[0].label == $l200) and
  ($a.choices[0].detail | length) == 500 and ($a.choices[0].detail == $d500) and
  $a.choices[0].shortened == false
' "$T/log/out" >/dev/null 2>&1; then
  echo "PASS  untrusted asks caps: values exactly at 500, 200 and 500 are kept and not shortened"; pass=$((pass+1))
else
  echo "FAIL  untrusted asks caps: values exactly at 500, 200 and 500 are kept and not shortened"; fail=$((fail+1))
fi
okj "untrusted asks caps: values one character over are cut and marked shortened" '
  .questions | map(select(.number == 3))[0].asks[0] as $a |
  ($a.text | length) == 500 and $a.shortened == true and
  ($a.choices[0].label | length) == 200 and
  ($a.choices[0].detail | length) == 500 and
  $a.choices[0].shortened == true
' "$T/log/out"
okj "untrusted asks shortening: a removed path does not count as shortened even when the raw value was over the cap" '
  .questions | map(select(.number == 4))[0].asks[0] as $a |
  ($a.text | length) < 500 and ($a.text | contains("/Users/") | not) and $a.shortened == false and $a.choices[0].shortened == false
' "$T/log/out"
rm -f "$PWD/dev810_marker"
new_fx
SHELL_TEXT='Ask $(touch dev810_marker) and <b>bold</b>'
SHELL_LABEL='<i>Pick</i>'
SHELL_DETAIL='Run $(touch dev810_marker) now'
Q20S=$(jq -nc --arg t "$SHELL_TEXT" --arg l "$SHELL_LABEL" --arg d "$SHELL_DETAIL" '{eventId:"e20s", decisions:[{question:$t, replies:[{label:$l, detail:$d}]}]}')
C20S=$(card_json c20s 1 "Shell and HTML" "$Q20S" '[]')
put_page1 "$(page_json qtest-bot "[$C20S]")"
run_sf "$FX"
if jq -e --arg t "$SHELL_TEXT" --arg l "$SHELL_LABEL" --arg d "$SHELL_DETAIL" '.questions[0].asks[0] | .text == $t and .choices[0].label == $l and .choices[0].detail == $d' "$T/log/out" >/dev/null 2>&1; then
  echo "PASS  untrusted asks: shell and HTML text comes out as plain text"; pass=$((pass+1))
else
  echo "FAIL  untrusted asks: shell and HTML text comes out as plain text"; fail=$((fail+1))
fi
ok "untrusted asks: shell text in question, label and detail runs nothing" "[ ! -e '$PWD/dev810_marker' ]"

echo "--- 21. asks: unreadable cards, null question and failed id step"
new_fx
BAD1=$(card_json bad1 1 "Missing question key" null '[]' | jq -c 'del(.question)')
BAD2=$(card_json bad2 2 "Missing replies" "$(jq -nc '{eventId:"be2", decisions:[{question:"Missing replies question"}]}')" '[]')
BAD3=$(card_json bad3 3 "Non-string label" "$(jq -nc '{eventId:"be3", decisions:[{question:"Bad label question", replies:[{label:42}]}]}')" '[]')
BAD4=$(card_json bad4 4 "Non-boolean multi" "$(jq -nc '{eventId:"be4", decisions:[{question:"Bad multi question", replies:[{label:"A"}], multi:"yes"}]}')" '[]')
BAD5=$(card_json bad5 5 "Two recommended" "$(jq -nc '{eventId:"be5", decisions:[{question:"Two recommended question", replies:[{label:"A", recommended:true},{label:"B", recommended:true}]}]}')" '[]')
BAD6=$(card_json bad6 6 "Missing event id" "$(jq -nc '{gist:"No event id question"}')" '[]')
BAD7=$(card_json bad7 7 "Partly answered" "$(jq -nc '{eventId:"be7", gist:"Partly answered question", partiallyAnswered:true}')" '[]')
BAD8=$(card_json bad8 8 "Different waiting ask" "$(jq -nc '{eventId:"be8", gist:"Waiting on another ask"}')" '[]' | jq -c '. + {waitingAsk:"other-event"}')
GOOD9=$(card_json good9 9 "Good card" "$(jq -nc '{eventId:"be9", gist:"ignored", decisions:[{question:"Good question?", replies:[{label:"Yes", recommended:true}]}]}')" '[]')
ITEMS21="$BAD1"
for c in "$BAD2" "$BAD3" "$BAD4" "$BAD5" "$BAD6" "$BAD7" "$BAD8" "$GOOD9"; do ITEMS21="$ITEMS21,$c"; done
put_page1 "$(page_json qtest-bot "[$ITEMS21]")"
run_sf "$FX"
ok "unreadable cards: exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
for spec in "1:missing question key" "2:missing replies" "3:non-string label" "4:non-boolean multi" "5:two recommended replies" "6:missing eventId" "7:partiallyAnswered" "8:different waitingAsk"; do
  num=${spec%%:*}; label=${spec#*:}
  okj "unreadable card: $label gives asks null and never []" ".questions | map(select(.number == $num))[0] | (.asks == null)" "$T/log/out"
done
okj "unreadable card: the other card in the same report keeps its asks" '.questions | map(select(.number == 9))[0].asks | type == "array" and length == 1 and .[0].text == "Good question?" and (.[0].choices | map(.label) == ["Yes"])' "$T/log/out"
okj "unreadable card: orca-questions stays ok" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"

new_fx
C21N=$(card_json c21n 1 "Null question" null '[]')
put_page1 "$(page_json qtest-bot "[$C21N]")"
run_sf "$FX"
okj "question null gives asks []" '.questions[0].asks == []' "$T/log/out"

export STUB_SHASUM_FAIL=1
new_fx
QSH=$(jq -nc '{eventId:"esh", gist:"Shasum fail question"}')
CSH=$(card_json sh1 1 "Shasum fail card" "$QSH" '[]')
put_page1 "$(page_json qtest-bot "[$CSH]")"
run_sf "$FX"
unset STUB_SHASUM_FAIL
ok "failing shasum: exits 0 with empty stderr and prints no raw text" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "failing shasum: asks is null and never []" '.questions[0] | .asks == null' "$T/log/out"
okj "failing shasum: orca-questions stays ok" '(.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "ok" and .message == null)' "$T/log/out"

new_fx
mark_fail page1
run_sf "$FX"
okj "failed card list: questions stays null and orca-questions stays failed" '.questions == null and ((.sources | map(select(.name == "orca-questions")) | .[0]) | (.state == "failed" and .message == "orca questions read failed"))' "$T/log/out"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
