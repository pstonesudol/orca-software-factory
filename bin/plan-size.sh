#!/bin/bash
# plan-size.sh KEY   read-only check of the Size section in a ticket's FACTORY_PLAN.md.
# Reads ${FACTORY_PLAN_PATH:-<worktree>/FACTORY_PLAN.md}, writes nothing, and prints one JSON line:
#   {estimate, limit, over, decision, reason, split: [lines], problems: [text]}
# Split checklist items are collected after trimming surrounding whitespace, so an indented item is
# still validated and posted instead of being dropped silently.
# Exit 0: build (at or under the limit, or over it with one change and a reason)
# Exit 3: over the limit with a valid split
# Exit 4: plan missing, or its Size section missing or malformed (problems says what)
# Exit 1: no worktree for the ticket, or a read error
# shellcheck disable=SC2034 # read by bin/lib.sh when it is sourced below
FACTORY_READONLY=1
. "$(dirname "$0")/lib.sh"
K=${1:-}
LIMIT=$(plan_split_lines 2>/dev/null) || LIMIT=800
case "$LIMIT" in ''|*[!0-9]*) LIMIT=800;; esac

SPLIT=()
PROBLEMS=()
json_list() {
  local out="" a first=1
  for a in "$@"; do
    if [ "$first" = 1 ]; then first=0; else out="$out,"; fi
    out="$out$(printf '%s' "$a" | jq -Rs .)"
  done
  printf '[%s]' "$out"
}
emit_result() { # EST_JSON OVER DECISION REASON EXIT_CODE
  local split_json problems_json
  split_json=$(json_list "${SPLIT[@]}")
  problems_json=$(json_list "${PROBLEMS[@]}")
  jq -nc --argjson estimate "$1" --argjson limit "$LIMIT" --argjson over "$2" \
    --arg decision "$3" --arg reason "$4" --argjson split "$split_json" --argjson problems "$problems_json" \
    '{estimate:$estimate,limit:$limit,over:$over,decision:$decision,reason:$reason,split:$split,problems:$problems}'
  exit "$5"
}
add_problem() { PROBLEMS[${#PROBLEMS[@]}]="$1"; }
trim_sp() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

W=$(worktree_of "$K")
if [ -z "$W" ]; then
  add_problem "no worktree for $K"
  emit_result null false "" "" 1
fi
PLAN="${FACTORY_PLAN_PATH:-$W/FACTORY_PLAN.md}"
if [ -e "$PLAN" ] && { [ ! -f "$PLAN" ] || [ ! -r "$PLAN" ]; }; then
  add_problem "cannot read plan: $PLAN"
  emit_result null false "" "" 1
fi
if [ ! -f "$PLAN" ]; then
  add_problem "plan missing: $PLAN"
  emit_result null false "" "" 4
fi

fence_run() { # STR CHAR
  local s=$1 c=$2 n=0
  while [ "${s:0:1}" = "$c" ]; do
    s=${s:1}
    n=$((n + 1))
  done
  printf '%s' "$n"
}

SIZE_LINES=()
size_count=0
in_size=0
in_fence=0
fence_char=""
fence_len=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  trim=${line#"${line%%[![:space:]]*}"}
  if [ "$in_fence" = 1 ]; then
    if [ "${trim:0:1}" = "$fence_char" ]; then
      run=$(fence_run "$trim" "$fence_char")
      if [ "$run" -ge "$fence_len" ]; then
        rest=${trim:run}
        case "$rest" in *[![:space:]]*) ;; *) in_fence=0;; esac
      fi
    fi
    continue
  fi
  case "$trim" in
    '```'*|'~~~'*)
      fence_char=${trim:0:1}
      fence_len=$(fence_run "$trim" "$fence_char")
      in_fence=1
      continue;;
  esac
  tline=${line%"${line##*[![:space:]]}"}
  case "$tline" in
    '## Size')
      size_count=$((size_count + 1))
      if [ "$size_count" -eq 1 ]; then in_size=1; else in_size=0; fi
      continue;;
    '## '*)
      in_size=0
      continue;;
  esac
  if [ "$in_size" = 1 ]; then
    SIZE_LINES[${#SIZE_LINES[@]}]="$line"
  fi
done < "$PLAN"

if [ "$size_count" -eq 0 ]; then
  add_problem "missing Size section"
  emit_result null false "" "" 4
fi
if [ "$size_count" -gt 1 ]; then
  add_problem "two Size sections found"
fi

est_count=0; est_val=""; dec_count=0; dec_val=""; reason_count=0; reason_val=""
split_head_count=0
i=0
while [ "$i" -lt "${#SIZE_LINES[@]}" ]; do
  line=${SIZE_LINES[$i]}
  trim=${line#"${line%%[![:space:]]*}"}
  trim=${trim%"${trim##*[![:space:]]}"}
  case "$trim" in
    '### Proposed split')
      split_head_count=$((split_head_count + 1));;
    'Estimated changed lines:'*)
      est_count=$((est_count + 1))
      if [ "$est_count" -eq 1 ]; then est_val=${trim#Estimated changed lines:}; fi;;
    'Decision:'*)
      dec_count=$((dec_count + 1))
      if [ "$dec_count" -eq 1 ]; then dec_val=${trim#Decision:}; fi;;
    'Reason:'*)
      reason_count=$((reason_count + 1))
      if [ "$reason_count" -eq 1 ]; then reason_val=${trim#Reason:}; fi;;
  esac
  case "$trim" in
    '- ['*) SPLIT[${#SPLIT[@]}]="$trim";;
  esac
  i=$((i + 1))
done

if [ "$est_count" -eq 0 ]; then add_problem "missing Estimated changed lines"
elif [ "$est_count" -gt 1 ]; then add_problem "repeated Estimated changed lines field"; fi
if [ "$dec_count" -eq 0 ]; then add_problem "missing Decision"
elif [ "$dec_count" -gt 1 ]; then add_problem "repeated Decision field"; fi
if [ "$reason_count" -gt 1 ]; then add_problem "repeated Reason field"; fi

est_json=null
est_num=""
if [ "$est_count" -ge 1 ]; then
  ev=$(trim_sp "$est_val")
  case "$ev" in
    ''|*[!0-9]*)
      add_problem "Estimated changed lines is not a whole number: $ev";;
    *)
      if [ "${#ev}" -gt 9 ]; then
        add_problem "Estimated changed lines has more than 9 digits";
      else
        nz=$ev
        while [ "${nz#0}" != "$nz" ]; do nz=${nz#0}; done
        [ -n "$nz" ] || nz=0
        est_num=$nz
        est_json=$est_num
      fi;;
  esac
fi

dec=""
if [ "$dec_count" -ge 1 ]; then
  dec=$(trim_sp "$dec_val")
  case "$dec" in
    'one change'|'split') ;;
    '') add_problem "Decision is blank";;
    *) add_problem "unknown Decision: $dec";;
  esac
fi
reason=$(trim_sp "$reason_val")

over=false
if [ -n "$est_num" ] && [ "$est_num" -gt "$LIMIT" ]; then over=true; fi

if [ "${#PROBLEMS[@]}" -gt 0 ]; then
  emit_result "$est_json" "$over" "${dec:-}" "$reason" 4
fi

if [ "$over" != true ]; then
  SPLIT=()
  emit_result "$est_json" false "one change" "$reason" 0
fi

if [ "$dec" = 'one change' ]; then
  if [ -z "$reason" ]; then
    add_problem "Reason is required when the estimate is over the limit and the decision is one change"
  else
    case "$reason" in
      '<'*'>') add_problem "Reason is still in <...> form";;
    esac
  fi
  if [ "${#PROBLEMS[@]}" -gt 0 ]; then
    emit_result "$est_json" true "one change" "$reason" 4
  fi
  emit_result "$est_json" true "one change" "$reason" 0
fi

if [ "$split_head_count" -eq 0 ]; then
  add_problem "missing ### Proposed split heading"
elif [ "$split_head_count" -gt 1 ]; then
  add_problem "repeated ### Proposed split heading"
fi
if [ "${#SPLIT[@]}" -lt 2 ]; then
  add_problem "split list needs at least two lines"
fi
TITLES=()
i=0
while [ "$i" -lt "${#SPLIT[@]}" ]; do
  line=${SPLIT[$i]}
  if ! idea_checklist_line_valid "$line"; then
    add_problem "invalid split line: $line"
  else
    title=$(printf '%s\n' "$line" | sed -E 's/^- \[ \] (.*) \(size: (XS|S|M|L)\) :: .*/\1/')
    title=$(trim_sp "$title")
    j=0
    while [ "$j" -lt "$i" ]; do
      if [ "${TITLES[$j]:-}" = "$title" ]; then
        add_problem "duplicate split title: $title"
        break
      fi
      j=$((j + 1))
    done
    TITLES[$i]="$title"
  fi
  i=$((i + 1))
done
if [ "${#PROBLEMS[@]}" -gt 0 ]; then
  emit_result "$est_json" true "split" "$reason" 4
fi
emit_result "$est_json" true "split" "$reason" 3
