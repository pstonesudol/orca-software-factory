#!/bin/bash
# held-answer.sh KEY [QUESTIONS_FILE]
# Read only. Print one JSON object saying what the Factory Lead should do with a held
# ticket's open questions: ask the Architect (exit 0) or escalate to the owner (exit 3).
# Exit 1 when the claim has no open questions (nextStep none), exit 2 on a usage error,
# an invalid issue key, a missing or invalid claim, an unreadable policy or input file.
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: held-answer.sh KEY [QUESTIONS_FILE]" >&2
  exit 2
fi
K=$1
if ! [[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]]; then
  echo "held-answer: invalid issue key: $K" >&2
  exit 2
fi
. "$(dirname "$0")/lib.sh"

D=$(claim_dir "$K")
if [ ! -d "$D" ]; then
  echo "held-answer: no claim for $K" >&2
  exit 2
fi
F="$D/state.json"
if [ ! -r "$F" ] || ! jq -e 'type=="object"' "$F" >/dev/null 2>&1; then
  echo "held-answer: cannot read claim $F" >&2
  exit 2
fi

if ! TOPICS_JSON=$(jq -c '
  if ((.heldAnswers // {}) | type) != "object" then error("bad heldAnswers")
  elif (.heldAnswers | has("ownerOnlyTopics") | not) then
    ["merge","approval","secret","security","delete","cost","money","model","limit","production","priority","priorities","choice","choices","alternative","alternatives"]
  else .heldAnswers.ownerOnlyTopics end
' "$POL" 2>/dev/null); then
  echo "held-answer: cannot read heldAnswers.ownerOnlyTopics from $POL" >&2
  exit 2
fi
if ! printf '%s\n' "$TOPICS_JSON" | jq -e 'type=="array" and length>0 and all(.[]; type=="string" and test("^[a-z][a-z-]*$"))' >/dev/null 2>&1; then
  echo "held-answer: heldAnswers.ownerOnlyTopics must be a non-empty list of plain lowercase words" >&2
  exit 2
fi

if [ -n "${2:-}" ]; then
  QFILE=$2
  if [ ! -f "$QFILE" ] || [ ! -r "$QFILE" ]; then
    echo "held-answer: cannot read questions file $QFILE" >&2
    exit 2
  fi
  if ! QUESTIONS_JSON=$(jq -Rsc '
    split("\n") | map(sub("\r$";"")) | map(sub("^\\s+|\\s+$";"")) | map(select(length>0))
  ' "$QFILE" 2>/dev/null); then
    echo "held-answer: cannot read questions file $QFILE" >&2
    exit 2
  fi
else
  if ! QUESTIONS_JSON=$(jq -c '
    if (has("heldQuestions")|not) or .heldQuestions==null then []
    elif ((.heldQuestions|type)=="array" and all(.heldQuestions[]; type=="string")) then .heldQuestions
    else error("bad heldQuestions") end
  ' "$F" 2>/dev/null); then
    echo "held-answer: heldQuestions in $F is not a list of strings" >&2
    exit 2
  fi
fi

if ! HELD_ROUND=$(jq -r '
  if (has("heldRound")|not) or .heldRound==null then 0
  elif (.heldRound|type)=="number" and .heldRound>=0 and .heldRound==(.heldRound|floor) then .heldRound
  else error("bad heldRound") end
' "$F" 2>/dev/null); then
  echo "held-answer: heldRound in $F is not a whole number" >&2
  exit 2
fi
ROUND=$((HELD_ROUND + 1))
[ "$ROUND" -le 2 ] || ROUND=2

if ! PREV_ANSWER=$(jq -c 'if has("heldAnswer") and .heldAnswer!=null then (if (.heldAnswer|type)=="string" then .heldAnswer else error("bad heldAnswer") end) else null end' "$F" 2>/dev/null); then
  echo "held-answer: heldAnswer in $F is not a string" >&2
  exit 2
fi
if ! PREV_BY=$(jq -c 'if has("heldAnsweredBy") and .heldAnsweredBy!=null then (if (.heldAnsweredBy|type)=="string" then .heldAnsweredBy else error("bad heldAnsweredBy") end) else null end' "$F" 2>/dev/null); then
  echo "held-answer: heldAnsweredBy in $F is not a string" >&2
  exit 2
fi

if ! RESULT=$(jq -n --arg issue "$K" \
  --argjson round "$ROUND" \
  --argjson topics "$TOPICS_JSON" \
  --argjson qs "$QUESTIONS_JSON" \
  --argjson prevAnswer "$PREV_ANSWER" \
  --argjson prevBy "$PREV_BY" '
  [$qs[] as $q |
    {text:$q,
     ownerOnly:[$topics[] as $t | select($q | test("\\b" + $t + "\\b"; "i")) | $t],
     ownerMarked: ($q | contains("(owner)"))}
  ] as $items |
  ([$items[] | .ownerOnly[]] | unique) as $matched |
  ([$items[] | select((.ownerOnly|length)>0 or .ownerMarked)] | length > 0) as $hasOwner |
  (if ($qs|length)==0 then "none"
   elif ($round >= 2) or $hasOwner then "escalate"
   else "ask-architect" end) as $next |
  (if $next=="none" then "no open questions"
   elif $next=="ask-architect" then "round 1 and no owner-only topic matched"
   else
     ([ (if $round >= 2 then "second hold (round 2)" else empty end),
        (if ($matched|length)>0 then "owner-only topic matched: " + ($matched|join(", "))
         elif $hasOwner then "question marked as an owner decision"
         else empty end) ] | join("; "))
   end) as $reason |
  {issue:$issue, round:$round, nextStep:$next, reason:$reason,
   ownerOnlyTopics:$topics, questions:$items,
   previousAnswer:$prevAnswer, previousAnsweredBy:$prevBy}
' 2>/dev/null); then
  echo "held-answer: failed to build the result JSON" >&2
  exit 2
fi

printf '%s\n' "$RESULT"
case "$(printf '%s\n' "$RESULT" | jq -r .nextStep)" in
  ask-architect) exit 0;;
  escalate) exit 3;;
  none) exit 1;;
  *) exit 2;;
esac
