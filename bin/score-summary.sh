#!/bin/bash
# score-summary.sh [--days N] [--json]
# Reads logs/scores.jsonl (written by bin/score-pr.sh) and prints a short score report for the last N days
# (default 7). Read-only: it writes no files, makes no network calls and never touches gh, orca or Linear.
# Each pull request counts once per judge (latest line per repo, pr and scorer); the per-judge table also
# breaks rows down by the judge_model that produced them; failed entries
# (invalid label or null score) and no-review entries are excluded from label and low counts and reported separately.
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
SCORES="${FACTORY_SCORES:-$SF/logs/scores.jsonl}"
DAYS=7
JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --days)
      [ $# -ge 2 ] || { echo "score-summary: --days needs a number" >&2; exit 2; }
      DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#--days=}"; shift;;
    --json) JSON=1; shift;;
    -h|--help) echo "usage: score-summary.sh [--days N] [--json]"; exit 0;;
    *) echo "score-summary: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*|0) echo "score-summary: --days must be a positive integer" >&2; exit 2;;
esac
CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)

no_scores() {
  if [ "$JSON" = 1 ]; then
    jq -n --argjson days "$DAYS" --arg cutoff "$CUTOFF" --arg message "No new scores in the last $DAYS days." \
      '{days:$days,cutoff:$cutoff,message:$message,total_entries:0,valid_total:0,
        data_quality:{failed:0,no_review:0},judges:[],developer_models:[],common_reasons:[]}'
  else
    printf 'No new scores in the last %s days.\n' "$DAYS"
  fi
  exit 0
}

if [ ! -s "$SCORES" ]; then no_scores; fi

DATA=$(jq -Rn --arg cutoff "$CUTOFF" --argjson days "$DAYS" '
  def stats($items):
    ($items | length) as $n
    | ($items | map(select(.label == "excellent")) | length) as $ex
    | ($items | map(select(.label == "good")) | length) as $gd
    | ($items | map(select(.label == "weak")) | length) as $wk
    | ($items | map(select(.label == "fail")) | length) as $fl
    | ($wk + $fl) as $low
    | {total:$n, excellent:$ex, good:$gd, weak:$wk, fail:$fl, low:$low,
       low_share:(if $n == 0 then 0 else (($low / $n) * 1000 | round) / 1000 end)};
  [inputs | (fromjson? // empty) | select(type == "object")]
  | to_entries
  | map(.value + {_i:.key})
  | map(select((.ts | type) == "string" and .ts >= $cutoff))
  | map(. + {_judge:((.judge_model // "") | tostring | if . == "" then "unknown" else . end)})
  | group_by([.repo, (.pr | tostring), .scorer])
  | map(max_by([.ts, ._i]))
  | if length == 0 then {empty:true}
    else
      map(. + {_failed:((.label == "invalid") or (.score == null))})
      | map(. + {_noreview:((._failed | not) and (.no_review == true))})
      | map(. + {_valid:((._failed | not) and (._noreview | not))})
      | . as $all
      | ($all | map(select(._valid))) as $valid
      | ($valid | group_by([._judge, .scorer])
         | map({judge_model:.[0]._judge, scorer:(.[0].scorer // "unknown")} + stats(.))) as $judges
      | ($valid
         | map(select(.scorer == "scope-adherence" or .scorer == "test-and-migration-quality"))
         | map(. + {_model:((.builder_model // "") | if . == "" then "unknown" else . end)})
         | group_by(._model)
         | map({builder_model:.[0]._model} + stats(.))) as $models
      | ($valid
         | map(select(.label == "weak" or .label == "fail"))
         | map((.evidence // "") | gsub("^\\s+|\\s+$"; ""))
         | map(select(length > 0))
         | group_by(.)
         | map({reason:.[0], count:length})
         | sort_by([-.count, .reason])
         | .[0:10]) as $reasons
      | {days:$days, cutoff:$cutoff,
         total_entries:($all | length), valid_total:($valid | length),
         data_quality:{failed:($all | map(select(._failed)) | length),
                       no_review:($all | map(select(._noreview)) | length)},
         judges:$judges, developer_models:$models, common_reasons:$reasons}
    end
' "$SCORES") || exit 1

if printf '%s' "$DATA" | jq -e '.empty == true' >/dev/null 2>&1; then no_scores; fi

if [ "$JSON" = 1 ]; then
  printf '%s\n' "$DATA"
else
  printf '%s' "$DATA" | jq -r '
    "Score summary, last \(.days) days (since \(.cutoff))",
    "Entries: \(.total_entries) (valid \(.valid_total), failed \(.data_quality.failed), no-review \(.data_quality.no_review))",
    "",
    "Per judge:",
    (if (.judges | length) == 0 then "  (no valid scores)"
     else (.judges[] | "  \(.scorer) (judge \(.judge_model)): total \(.total), excellent \(.excellent), good \(.good), weak \(.weak), fail \(.fail), low \(.low) (\((.low_share * 100) | round)%)") end),
    "",
    "Per developer model (scope-adherence and test-and-migration-quality only):",
    (if (.developer_models | length) == 0 then "  (no valid scores)"
     else (.developer_models[] | "  \(.builder_model): total \(.total), excellent \(.excellent), good \(.good), weak \(.weak), fail \(.fail), low \(.low) (\((.low_share * 100) | round)%)") end),
    "",
    "Most common reasons for low scores:",
    (if (.common_reasons | length) == 0 then "  (none)"
     else (.common_reasons | to_entries[] | "  \(.key + 1). \(.value.reason) (\(.value.count))") end)
  '
fi
