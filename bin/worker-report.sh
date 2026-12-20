#!/bin/bash
# worker-report.sh [--days N] [--json]
# Reads logs/factory.jsonl and prints workers per merged pull request for the last N days (default 7).
# Counts event "worker_start" lines per ticket and joins tickets that have an event "merged" line in the window.
# Cost is summed only over lines that carry a cost field; with none it prints "cost: not reported".
# Read-only: no files written, no network calls. FACTORY_LOG overrides the log path.
set -uo pipefail
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
DAYS=7
JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --days)
      [ $# -ge 2 ] || { echo "worker-report: --days needs a number" >&2; exit 2; }
      DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#--days=}"; shift;;
    --json) JSON=1; shift;;
    -h|--help) echo "usage: worker-report.sh [--days N] [--json]"; exit 0;;
    *) echo "worker-report: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*|0) echo "worker-report: --days must be a positive integer" >&2; exit 2;;
esac
CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)

DATA=$( { if [ -f "$LOG" ]; then cat "$LOG"; fi; } | jq -Rn --arg cutoff "$CUTOFF" --argjson days "$DAYS" '
  [inputs | (fromjson? // empty) | select(type == "object")
   | select((.time | type) == "string" and .time >= $cutoff)] as $all
  | ($all | map(select(.event == "worker_start" and .issue != null))) as $w
  | ($all | map(select(.event == "merged" and .issue != null))) as $m
  | ($m | map(.issue) | unique) as $merged
  | ($w | map(select(.cost != null))) as $c
  | ($merged | map(. as $k | {issue:$k, workers:($w | map(select(.issue == $k)) | length),
       prs:($m | map(select(.issue == $k) | .pr) | unique)})) as $per
  | ($per | map(.workers) | add // 0) as $mw
  | ($per | map(.prs | length) | add // 0) as $mp
  | {days:$days, cutoff:$cutoff, workers_total:($w | length),
     merged_prs:$mp,
     merged_tickets:($merged | length), workers_on_merged:$mw,
     workers_per_merged: (if $mp == 0 then null else (($mw / $mp) * 100 | round) / 100 end),
     tickets:$per,
     unmerged_workers:(($w | length) - $mw),
     by_stage:($w | group_by(.stage) | map({stage:.[0].stage, workers:length})),
     cost:{reported_lines:($c | length), total:(if ($c | length) == 0 then null else ($c | map(.cost) | add) end)}}') || { echo "worker-report: jq failed" >&2; exit 2; }

if [ "$JSON" = 1 ]; then echo "$DATA"; exit 0; fi
echo "$DATA" | jq -r '
  "Worker report, last \(.days) days",
  "workers started: \(.workers_total)",
  "merged tickets: \(.merged_tickets) (pull requests: \(.merged_prs))",
  (if .workers_per_merged == null then "workers per merged pull request: n/a (no merged changes)"
   else "workers per merged pull request: \(.workers_per_merged)" end),
  "workers on unmerged tickets: \(.unmerged_workers)",
  (if (.tickets | length) > 0 then "per ticket:" else empty end),
  (.tickets[] | "  \(.issue): \(.workers) workers, PR \(.prs | map(tostring) | join(","))"),
  (if (.by_stage | length) > 0 then "by stage:" else empty end),
  (.by_stage[] | "  \(.stage): \(.workers)"),
  (if .cost.total == null then "cost: not reported" else "cost: \(.cost.total) over \(.cost.reported_lines) lines" end)' || { echo "worker-report: jq failed" >&2; exit 2; }
