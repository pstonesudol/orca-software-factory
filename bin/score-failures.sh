#!/bin/bash
# score-failures.sh [--dry] [--pending]
# Reports merged pull requests whose scoring failed, one line per pull request, once per new failure.
# Reads logs/factory.jsonl (written by bin/score-pr.sh and bin/finish.sh) and the state file that records
# what has already been reported. Standalone and read only against the forge: no lib.sh, no gh, glab, orca or network call.
# --dry prints the report and writes nothing. --pending prints nothing and is the precheck gate:
# exit 0 when at least one new failure exists, 1 when none, 2 when the log or state file cannot be read.
# Any other argument exits 2.
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
STATE="${FACTORY_SCORE_FAILURES_STATE:-$SF/state/score-failures-reported.json}"
DRY=0; PENDING=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry) DRY=1;;
    --pending) PENDING=1;;
    *) echo "score-failures: unknown argument: $1" >&2; exit 2;;
  esac
  shift
done
if [ "$DRY" = 1 ] && [ "$PENDING" = 1 ]; then
  echo "score-failures: --dry and --pending cannot be combined" >&2
  exit 2
fi
fail() { echo "score-failures: $*" >&2; exit 2; }

STATE_JSON='{}'
if [ -e "$STATE" ]; then
  [ -f "$STATE" ] && [ -r "$STATE" ] || fail "cannot read state file: $STATE"
  STATE_JSON=$(jq -c 'if type == "object" then . else error("not an object") end' "$STATE" 2>/dev/null) \
    || fail "cannot read state file: $STATE"
fi

LOG_OK=1
if [ -e "$LOG" ]; then
  [ -f "$LOG" ] && [ -r "$LOG" ] || fail "cannot read log: $LOG"
else
  LOG_OK=0
fi

DATA='[]'
if [ "$LOG_OK" = 1 ]; then
  DATA=$(jq -Rn --argjson st "$STATE_JSON" '
    (reduce (inputs | (fromjson? // empty) | select(type == "object" and .event == "score_failed")) as $e
      ({}; (($e.project // "") + "#" + (($e.pr // "") | tostring)) as $k | .[$k] = ((.[$k] // []) + [$e])
    ))
    | to_entries
    | map(
        .key as $k
        | .value as $evs
        | ($st[$k] // null) as $old
        | (if $old == null then 0
           elif ($old.count | type) == "number" then ($old.count | floor)
           else
             # Legacy state tracked only the last reported timestamp: consume events at or before it.
             ([$evs[] | select((((.time // .ts // "") | tostring)) <= (($old.ts // "") | tostring))] | length)
           end) as $consumed
        | $evs[$consumed:] as $new
        | select(($new | length) > 0)
        | {
            project: ($evs[0].project // ""),
            pr: (($evs[0].pr // "") | tostring),
            total: ($evs | length),
            ts: ($new | map((.time // .ts // "") | tostring) | max),
            scorers: ($new | map((.scorer // "unknown") | tostring) | unique | join(", ")),
            reason: ($new | map((.reason // "") | tostring) | unique | join("; "))
          }
      )
    | sort_by([.project, (.pr | tonumber? // 0)])
  ' "$LOG" 2>/dev/null) || fail "cannot read log: $LOG"
fi

COUNT=$(printf '%s\n' "$DATA" | jq 'length' 2>/dev/null) || fail "cannot count scoring failures"
case "$COUNT" in ''|*[!0-9]*) fail "cannot count scoring failures";; esac

if [ "$PENDING" = 1 ]; then
  [ "$COUNT" -gt 0 ] && exit 0
  exit 1
fi

if [ "$COUNT" -eq 0 ]; then
  echo "no new scoring failures"
  exit 0
fi

printf '%s\n' "$DATA" | jq -r '.[] | "project \(.project): PR #\(.pr) scoring failed for \(.scorers): \(.reason)"'

if [ "$DRY" = 1 ]; then
  exit 0
fi

UPD=$(printf '%s\n' "$DATA" | jq -c --argjson st "$STATE_JSON" '
  reduce .[] as $g ($st; .[$g.project + "#" + $g.pr] = {ts: $g.ts, reason: $g.reason, count: $g.total})
' 2>/dev/null) || fail "cannot build the state file"
STATE_DIR=$(dirname "$STATE")
mkdir -p "$STATE_DIR" 2>/dev/null || fail "cannot create state directory: $STATE_DIR"
TMP="$STATE.tmp.$$"
if ! printf '%s\n' "$UPD" | jq . > "$TMP" 2>/dev/null || ! mv "$TMP" "$STATE"; then
  rm -f "$TMP"
  fail "cannot write state file: $STATE"
fi

while IFS= read -r g; do
  proj=$(printf '%s\n' "$g" | jq -r '.project')
  pr=$(printf '%s\n' "$g" | jq -r '.pr')
  jq -nc --arg t "$(date -u +%FT%TZ)" --arg p "$proj" --argjson pr "$pr" --arg r "score failure reported for PR $pr" \
    '{time:$t,project:$p,issue:null,stage:"score",result:$r,event:"score_failure_reported",pr:$pr}' >> "$LOG"
done < <(printf '%s\n' "$DATA" | jq -c '.[]')
exit 0
