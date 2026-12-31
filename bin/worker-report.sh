#!/bin/bash
# worker-report.sh [--days N] [--json] [--no-usage]
# Reads logs/factory.jsonl and prints workers per merged pull request for the last N days (default 7).
# Counts event "worker_start" lines per ticket and joins tickets that have an event "merged" line in the window.
# Cost is summed only over lines that carry a cost field; with none it prints "cost: not reported".
# Also reads token usage through usage.sh unless --no-usage is given, adding it as .usage in --json.
# Temporary files are used for the usage document. FACTORY_LOG overrides the log path.
# Read-only for the log and token records: no network calls and no other files written.
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
DAYS=7
JSON=0
NO_USAGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --days)
      [ $# -ge 2 ] || { echo "worker-report: --days needs a number" >&2; exit 2; }
      DAYS="$2"; shift 2;;
    --days=*) DAYS="${1#--days=}"; shift;;
    --json) JSON=1; shift;;
    --no-usage) NO_USAGE=1; shift;;
    -h|--help) echo "usage: worker-report.sh [--days N] [--json] [--no-usage]"; exit 0;;
    *) echo "worker-report: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*|0) echo "worker-report: --days must be a positive integer" >&2; exit 2;;
esac
NOW=$(date -u +%FT%TZ)
CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)
POLICY="${FACTORY_POLICY:-$SF/intake-policy.json}"
POLICY_JSON=null
POLICY_READ=false
if [ -f "$POLICY" ] && [ -r "$POLICY" ]; then
  p=$(jq -s -c 'if length == 1 and (.[0] | type) == "object" then .[0] else empty end' "$POLICY" 2>/dev/null) || p=""
  if [ -n "$p" ]; then
    POLICY_JSON=$p
    POLICY_READ=true
  fi
fi

USAGE_STATUS=skipped
if [ "$NO_USAGE" = 0 ]; then
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/ofs-worker-report.XXXXXX") || { echo "worker-report: mktemp failed" >&2; exit 2; }
  trap 'rm -rf "$TMP"' EXIT
  USAGE_FILE="$TMP/usage.json"
  if [ -t 2 ]; then echo "reading token records, this can take a minute or two" >&2; fi
  usage_out=$("$DIR/usage.sh" --days "$DAYS" 2>/dev/null)
  usage_rc=$?
  if [ "$usage_rc" = 0 ] && printf '%s\n' "$usage_out" | jq -e 'type == "object"' >/dev/null 2>&1; then
    printf '%s\n' "$usage_out" > "$USAGE_FILE"
    USAGE_STATUS=ok
  else
    printf 'null\n' > "$USAGE_FILE"
    USAGE_STATUS=failed
  fi
else
  USAGE_FILE=/dev/null
fi

DATA=$( { if [ -f "$LOG" ]; then cat "$LOG"; fi; } | jq -Rn --arg cutoff "$CUTOFF" --arg now "$NOW" --argjson days "$DAYS" --argjson policy "$POLICY_JSON" --argjson policy_read "$POLICY_READ" --slurpfile usagefile "$USAGE_FILE" '
  def norm_cause: if . == "failed_check" or . == "review_finding" or . == "conflict" or . == "restart" or . == "unknown" then . else "unknown" end;
  def disp_key: (.dispatch // "") | if type == "string" then . else "" end;
  def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
  def valid_ts: if (type == "string") and test(TS) then . else null end;
  def ts_ok: ((type == "string") and test(TS)) and ((try (fromdateiso8601 | todateiso8601) catch null) != null);
  def day_of: try (fromdateiso8601 | strftime("%Y-%m-%d")) catch null;
  def proj_name: if (type == "string") and length > 0 then . else null end;
  def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
  def repo_slug($v):
    ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
      | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
    | if (type == "string") and length > 0 and test(SLUG) then . else null end;
  def policy_repo($p):
    if ($p != null) and (($policy.repositories // {}) | type) == "object" and (($policy.repositories // {}) | has($p))
    then (($policy.repositories[$p]) | if type == "object" then . else {} end | repo_slug(.))
    else null end;
  [inputs | (fromjson? // empty) | select(type == "object")] as $objs
  | ([ $objs[] | .time | valid_ts | select(. != null) ] | unique
     | first(.[] | select((try (fromdateiso8601 | todateiso8601) catch null) != null)) // null) as $log_first
  | ($objs | map(select((.time | type) == "string" and .time >= $cutoff))) as $all
  | ($objs | map(select((.time | ts_ok) and .time >= $cutoff))) as $valid
  | ($all | map(select(.event == "worker_start" and .issue != null))) as $w
  | ($all | map(select(.event == "merged" and .issue != null))) as $m
  | ($m | map(.issue) | unique) as $merged
  | ($w | map(select(.cost != null))) as $c
  | ($all | map(select(.event == "fix_round"))) as $fr_raw
  | (reduce $fr_raw[] as $r ({seen:{}, list:[]};
       ($r | disp_key) as $d
       | if $d != "" and (.seen[$d] // false) then .
         else .seen[$d] = true | .list += [$r] end)) as $fr_state
  | ($fr_state.list) as $fr
  | ($fr | map(disp_key) | unique) as $fr_dispatch
  | ($fr | map((.cause // "unknown") | norm_cause) | group_by(.) | map({key:.[0], value:length}) | from_entries) as $bc_raw
  | ({failed_check:0, review_finding:0, conflict:0, restart:0, unknown:0} + $bc_raw) as $by_cause
  | ($w | map(select(.stage == "fix"))) as $wf
  | ($wf | map(select((disp_key as $d | ($fr_dispatch | index($d)) == null)) | disp_key) | unique | length) as $not_recorded
  | ($w | group_by(.issue) | map({key:(.[0].issue | tojson), value:length}) | from_entries) as $w_by_issue
  | ($m | group_by(.issue) | map({key:(.[0].issue | tojson), value:(map(.pr) | unique)}) | from_entries) as $mprs_by_issue
  | ($merged | map(. as $k | {issue:$k, workers:($w_by_issue[($k | tojson)] // 0),
       prs:($mprs_by_issue[($k | tojson)] // [])})) as $per
  | ($per | map(.workers) | add // 0) as $mw
  | ($per | map(.prs | length) | add // 0) as $mp
  | (reduce $m[] as $e ({seen:{}, list:[]};
       ([$e.issue, $e.pr] | @json) as $k
       | if .seen[$k] then . else .seen[$k] = true | .list += [$e] end) | .list) as $mpairs
  | ($mpairs | map(.time) | unique | map({key: ., value: day_of}) | from_entries) as $time_days
  | ($mpairs | map(.time as $t | $time_days[$t])) as $pair_days
  | (if $days > 366 then null else
       (($cutoff | fromdateiso8601) - (($cutoff | fromdateiso8601) % 86400)) as $base
       | (if ($log_first | type) == "string" then ($log_first | day_of) else null end) as $first_day
       | ([ range(0; $days + 1) as $i
            | ($base + $i * 86400) as $e
            | ($e | strftime("%Y-%m-%d")) as $d
            | { day: $d,
                merged: (if $first_day == null or $d < $first_day then null
                         else ([ $pair_days[] | select(. == $d) ] | length) end),
                partial: (($i == 0) or ($i == $days) or ($d == $first_day))
              } ]) as $day_rows
       | ($day_rows | map(.day)) as $day_names
       | ([ $pair_days[] as $pd | select($pd == null or ($day_names | index($pd)) == null) ] | length) as $extra_day
       | ($day_rows + (if $extra_day > 0 then [{day:null, merged:$extra_day, partial:false}] else [] end))
     end) as $merged_by_day
  | ([ $mpairs[] | {project: (.project | proj_name)} ]) as $pair_projects
  | ($pair_projects
     | map(.project as $p | {project: $p, repository: (if $policy_read then policy_repo($p) else null end)})
     | group_by(.project)
     | map({project: .[0].project, repository: .[0].repository, merged: length})) as $merged_by_repository
  | {days:$days, cutoff:$cutoff, workers_total:($w | length),
     merged_prs:$mp,
     merged_tickets:($merged | length), workers_on_merged:$mw,
     workers_per_merged: (if $mp == 0 then null else (($mw / $mp) * 100 | round) / 100 end),
     tickets:$per,
     unmerged_workers:(($w | length) - $mw),
     by_stage:($w | group_by(.stage) | map({stage:.[0].stage, workers:length})),
     fix_rounds:{total:($fr | length), by_cause:$by_cause, not_recorded:$not_recorded},
     cost:{reported_lines:($c | length), total:(if ($c | length) == 0 then null else ($c | map(.cost) | add) end)},
     usage:($usagefile[0] // null),
     log_first_time:$log_first,
     log_lines:($valid | length),
     merged_by_day:$merged_by_day,
     merged_by_repository:$merged_by_repository,
     policy_read:$policy_read}') || { echo "worker-report: jq failed" >&2; exit 2; }
if [ "$JSON" = 1 ]; then echo "$DATA"; exit 0; fi
echo "$DATA" | jq -r --arg usage_status "$USAGE_STATUS" '
  def tok: "\(.fresh_input) fresh input, \(.cache_write) cache write, \(.cache_read) cache read, \(.output) output, \(.total) total";
  def per($n): {
    fresh_input: (((.fresh_input / $n) * 100 | round) / 100),
    cache_write: (((.cache_write / $n) * 100 | round) / 100),
    cache_read: (((.cache_read / $n) * 100 | round) / 100),
    output: (((.output / $n) * 100 | round) / 100),
    total: (((.total / $n) * 100 | round) / 100)
  };
  def sources_not_ok($u):
    $u.sources[]? | select(.status != "ok")
    | "token source \(.name): \(.status)\(if .message != null then " - " + .message else "" end)";
  def usage_lines($u):
    if $u == null or $u.totals == null then
      (sources_not_ok($u)), "tokens: not reported"
    else
      (sources_not_ok($u)),
      (if $u.complete then empty else "token totals: incomplete" end),
      (if $u.per_merged_pr == null then
         "tokens per merged pull request: n/a (no merged changes)",
         "tokens per merged pull request by stage and model: n/a (no merged changes)",
         "tokens per merged pull request not merged: n/a (no merged changes)",
         "tokens per merged pull request Factory Lead: n/a (no merged changes)",
         "tokens per merged pull request unmatched: n/a (no merged changes)"
       else
         "tokens per merged pull request: \($u.per_merged_pr.all | tok)",
         "tokens per merged pull request by stage and model:",
         ($u.rows[] | select(.group == "merged") | "  \(.stage) \(.model): \(per($u.merged_prs) | tok)"),
         "tokens per merged pull request not merged: \($u.per_merged_pr.not_merged | tok)",
         "tokens per merged pull request Factory Lead: \($u.per_merged_pr.coordination | tok)",
         "tokens per merged pull request unmatched: \($u.per_merged_pr.unmatched | tok)"
       end),
      (if ($u.unmatched | length) > 0 then "unmatched usage:" else empty end),
      ($u.unmatched[]? | "  \(.reason) \(.place): \(.total) tokens")
    end;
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
  "fix rounds: \(.fix_rounds.total)",
  "  failed check: \(.fix_rounds.by_cause.failed_check)",
  "  review finding: \(.fix_rounds.by_cause.review_finding)",
  "  conflict: \(.fix_rounds.by_cause.conflict)",
  "  restart: \(.fix_rounds.by_cause.restart)",
  "  unknown: \(.fix_rounds.by_cause.unknown)",
  (if .fix_rounds.not_recorded > 0 then "  not recorded: \(.fix_rounds.not_recorded)" else empty end),
  (if .cost.total == null then "cost: not reported" else "cost: \(.cost.total) over \(.cost.reported_lines) lines" end),
  (if $usage_status == "failed" then "tokens: not reported (usage.sh failed)"
   elif $usage_status == "skipped" then empty
   else usage_lines(.usage) end)' || { echo "worker-report: jq failed" >&2; exit 2; }
