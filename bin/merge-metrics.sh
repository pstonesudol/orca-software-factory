#!/bin/bash
# merge-metrics.sh [--project KEY] [--days N] [--limit N] [--json]
# Reports how long merges take for one repository over one period, in plain text or JSON.
# Read-only: FACTORY_READONLY=1 and FORGE_READONLY=1 are set before sourcing lib.sh, this script writes nothing,
# reads nothing from Linear and never calls orca. Every forge read goes through the cr_* wrappers in bin/forge.sh.
ROOT=$(cd "$(dirname "$0")" && pwd)
FACTORY_READONLY=1
FORGE_READONLY=1
export FACTORY_READONLY FORGE_READONLY
# shellcheck disable=SC2034 # read by bin/lib.sh when it is sourced below
FACTORY_DEFER_PROJECT=1
. "$ROOT/lib.sh"

DAYS=7
LIMIT=100
JSON=0
PROJECT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --project)
      [ $# -ge 2 ] || { echo "merge-metrics: --project needs a key" >&2; exit 2; }
      PROJECT=$2; shift 2;;
    --project=*) PROJECT=${1#--project=}; shift;;
    --days)
      [ $# -ge 2 ] || { echo "merge-metrics: --days needs a number" >&2; exit 2; }
      DAYS=$2; shift 2;;
    --days=*) DAYS=${1#--days=}; shift;;
    --limit)
      [ $# -ge 2 ] || { echo "merge-metrics: --limit needs a number" >&2; exit 2; }
      LIMIT=$2; shift 2;;
    --limit=*) LIMIT=${1#--limit=}; shift;;
    --json) JSON=1; shift;;
    -h|--help) echo "usage: merge-metrics.sh [--project KEY] [--days N] [--limit N] [--json]"; exit 0;;
    *) echo "merge-metrics: unknown argument: $1" >&2; exit 2;;
  esac
done
case "$DAYS" in
  ''|*[!0-9]*|0) echo "merge-metrics: --days must be a positive integer" >&2; exit 2;;
esac
case "$LIMIT" in
  ''|*[!0-9]*|0) echo "merge-metrics: --limit must be a positive integer" >&2; exit 2;;
esac
if [ -n "$PROJECT" ]; then
  FACTORY_PROJECT=$PROJECT
  export FACTORY_PROJECT
fi
sf_load_project || exit 2

fail() { echo "merge-metrics: $*" >&2; exit 1; }

epoch_of() { # ISO-8601 timestamp -> epoch seconds on stdout, or null when it cannot be parsed
  local ts=$1 e
  ts=$(printf '%s' "$ts" | sed -E 's/\.[0-9]+Z$/Z/')
  e=$(iso_to_epoch "$ts" 2>/dev/null) || { printf 'null'; return 0; }
  case "$e" in ''|*[!0-9]*) printf 'null';; *) printf '%s' "$e";; esac
}

CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)
CUTOFF_EPOCH=$(epoch_of "$CUTOFF")
[ "$CUTOFF_EPOCH" != null ] || fail "could not compute the window cutoff"

APPROVED_LABEL=$(approval_label)
APPROVAL_COMMAND=$(approval_cmd)
# Approval command comments count only from the factory account, as bin/approval.sh requires.
ME=$(cr_whoami "$REPO_GH") || fail "could not read the signed-in account for $REPO_GH"
[ -n "$ME" ] || fail "the signed-in account for $REPO_GH is empty"

LISTERR=$(mktemp "${TMPDIR:-/tmp}/merge-metrics-list.XXXXXX") || fail "could not create a temporary file"
LIST=$(cr_list "$REPO_GH" number,createdAt,mergedAt,headBranch --state merged --limit "$LIMIT" 2>"$LISTERR") || {
  rc=$?
  err=$(cat "$LISTERR" 2>/dev/null); rm -f "$LISTERR"
  [ -n "$err" ] || err="cr_list exited $rc"
  fail "could not list merged pull requests for $REPO_GH: $err"
}
rm -f "$LISTERR"
printf '%s' "$LIST" | jq -e 'type == "array"' >/dev/null 2>&1 || fail "could not parse the merged pull request list for $REPO_GH"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/merge-metrics.XXXXXX") || fail "could not create a temporary directory"
ERRFILE="$WORK/stderr"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# Resolve the period as a JSON array of pull requests whose mergedAt is inside the window.
: > "$WORK/prs.jsonl"
FETCHED=$(printf '%s' "$LIST" | jq 'length')
ROWS=$(printf '%s' "$LIST" | jq -r '.[] | [(.number // "" | tostring), (.createdAt // ""), (.mergedAt // ""), (.headBranch // "")] | join("~")')
while IFS= read -r row; do
  [ -n "$row" ] || continue
  IFS='~' read -r num created merged _branch <<< "$row"
  [ -n "$merged" ] || continue
  m_epoch=$(epoch_of "$merged")
  [ "$m_epoch" != null ] || continue
  [ "$m_epoch" -ge "$CUTOFF_EPOCH" ] || continue
  case "$num" in ''|*[!0-9]*) fail "merged pull request list entry has no number";; esac
  c_epoch=$(epoch_of "$created")

  run_read() { # COMMAND...
    : > "$ERRFILE"
    if READ_OUT=$("$@" 2>"$ERRFILE"); then READ_RC=0; else READ_RC=$?; fi
    READ_ERR=$(cat "$ERRFILE" 2>/dev/null)
  }

  # Pull request commits: GitLab has no equivalent and reports FG_UNSUPPORTED.
  run_read cr_pr_commits "$REPO_GH" "$num"
  if [ "$READ_RC" -eq 0 ]; then
    COMMITS=$READ_OUT
    printf '%s' "$COMMITS" | jq -e 'type == "array"' >/dev/null 2>&1 || fail "could not parse the commits of pull request $num"
    COMMITS_SUPPORTED=true
  elif [ "$READ_RC" -eq "${FG_UNSUPPORTED:-5}" ]; then
    COMMITS="[]"; COMMITS_SUPPORTED=false
  else
    fail "could not read commits for pull request $num: $READ_ERR"
  fi
  printf '%s' "$COMMITS" > "$WORK/commits.json"

  # CI runs for the head branch. Only GitLab's dedicated CI-disabled refusal code is treated as missing data; any
  # other nonzero exit (a GitHub 403 rate limit, connection refused, a 5xx) is a failed read and exits 1.
  run_read cr_ci_runs "$REPO_GH" "$num"
  RUNS="[]"; RUNS_EMPTY=false; RUNS_REFUSED=false; RUNS_REASON=""
  if [ "$READ_RC" -eq 0 ]; then
    RUNS=$READ_OUT
    printf '%s' "$RUNS" | jq -e 'type == "array"' >/dev/null 2>&1 || fail "could not parse the CI runs of pull request $num"
    if [ "$(printf '%s' "$RUNS" | jq 'length')" = 0 ]; then RUNS_EMPTY=true; fi
  elif [ "$READ_RC" -eq "${FG_CI_REFUSED:-6}" ]; then
    RUNS_REFUSED=true
    RUNS_REASON=$(printf '%s' "$READ_ERR" | tr '\n' ' ' | sed -e 's/[[:space:]]\{1,\}/ /g' -e 's/^ //' -e 's/ $//')
    [ -n "$RUNS_REASON" ] || RUNS_REASON="the forge refused the CI runs read (403 on pipelines when CI is switched off)"
  elif [ "$READ_RC" -eq "${FG_UNSUPPORTED:-5}" ]; then
    RUNS_REFUSED=true; RUNS_REASON="the forge has no equivalent for CI runs"
  else
    fail "could not read CI runs for pull request $num: $READ_ERR"
  fi
  printf '%s' "$RUNS" > "$WORK/runs.json"

  # Label events for the approval label.
  run_read cr_label_events "$REPO_GH" "$num" "$APPROVED_LABEL"
  [ "$READ_RC" -eq 0 ] || fail "could not read label events for pull request $num: $READ_ERR"
  LABELS=$READ_OUT
  printf '%s' "$LABELS" | jq -e 'type == "array"' >/dev/null 2>&1 || fail "could not parse the label events of pull request $num"
  printf '%s' "$LABELS" > "$WORK/labels.json"

  # Comments are read for every pull request so a newer approval command comment can outrank an older label event.
  run_read cr_list_comments "$REPO_GH" "$num"
  [ "$READ_RC" -eq 0 ] || fail "could not read comments for pull request $num: $READ_ERR"
  COMMENTS=$READ_OUT
  printf '%s' "$COMMENTS" | jq -e 'type == "array"' >/dev/null 2>&1 || fail "could not parse the comments of pull request $num"
  printf '%s' "$COMMENTS" > "$WORK/comments.json"

  jq -c -n \
    --argjson number "$num" \
    --arg createdAt "$created" --arg mergedAt "$merged" \
    --argjson createdEpoch "$c_epoch" --argjson mergedEpoch "$m_epoch" \
    --argjson commitsSupported "$COMMITS_SUPPORTED" \
    --argjson runsRefused "$RUNS_REFUSED" --arg runsReason "$RUNS_REASON" --argjson runsEmpty "$RUNS_EMPTY" \
    --slurpfile commits "$WORK/commits.json" \
    --slurpfile runs "$WORK/runs.json" \
    --slurpfile labelEvents "$WORK/labels.json" \
    --slurpfile comments "$WORK/comments.json" \
    '{number:$number, createdAt:$createdAt, mergedAt:$mergedAt, createdEpoch:$createdEpoch, mergedEpoch:$mergedEpoch,
      commitsSupported:$commitsSupported, commits:$commits[0],
      runsRefused:$runsRefused, runsReason:$runsReason, runsEmpty:$runsEmpty, runs:$runs[0],
      labelEvents:$labelEvents[0], comments:$comments[0]}' >> "$WORK/prs.jsonl" || fail "could not assemble the data for pull request $num"
done <<< "$ROWS"

# gh pr list returns pull requests by creation date, not merge date, so a full page may leave out an older pull
# request merged inside the window even when every fetched entry merged before the cutoff. Flag any full page.
TRUNCATED=false
if [ "$FETCHED" -ge "$LIMIT" ]; then
  TRUNCATED=true
fi

# Approvals kept and cancelled: logs/factory.jsonl, attributed by the project field and counted in the window.
LOGS="$SF/logs/factory.jsonl"
LOG_STATUS=ok
LOG_REASON=""
LOG_KEPT=0
LOG_CANCELLED=0
LOG_N=0
LOG_SKIPPED=0
if [ ! -f "$LOGS" ] || [ ! -r "$LOGS" ]; then
  LOG_STATUS=missing
  LOG_REASON="logs/factory.jsonl is absent or unreadable"
else
  NONBLANK=$(awk 'NF { n++ } END { print n + 0 }' "$LOGS" 2>/dev/null) || NONBLANK=""
  if [ -z "$NONBLANK" ]; then
    LOG_STATUS=unreadable
    LOG_REASON="logs/factory.jsonl is absent or unreadable"
  else
    # Skip lines that do not parse as a JSON object (pretty-printed multi-line entries from older health sweeps
    # included), count approvals from the parseable ones and report how many nonblank lines were skipped. A kept
    # approval is counted once per ticket until a cancelled line resets it, so a merge.sh retry after a kept approval
    # does not count it twice.
    LOGJSON=$(jq -Rn --arg project "$FACTORY_PROJECT" --arg cutoff "$CUTOFF" --argjson nonblank "$NONBLANK" '
      [inputs | (fromjson? // empty) | select(type == "object")] as $all
      | ($all | length) as $total
      | ($all | map(select((.project // "") == $project)) | map(select((.time | type) == "string" and .time >= $cutoff)) | sort_by(.time)) as $win
      | (reduce $win[] as $e ({kept:0, cancelled:0, last:{}};
          ($e.result // "") as $r
          | ($e.issue // "") as $i
          | if ($r | startswith("approval kept: only base moved")) then
              (if .last[$i] == "kept" then . else .last[$i] = "kept" | .kept += 1 end)
            elif (($r | startswith("approval voided: PR diff changed")) or ($r | startswith("approval cleared: PR diff changed"))) then
              .last[$i] = "cancelled" | .cancelled += 1
            else . end)) as $counts
      | {total_parsed:$total, skipped:($nonblank - $total), n:($win | length),
         kept:$counts.kept, cancelled:$counts.cancelled}
    ' < "$LOGS" 2>/dev/null)
    if [ $? -ne 0 ] || [ -z "$LOGJSON" ]; then
      LOG_STATUS=unreadable
      LOG_REASON="logs/factory.jsonl is absent or unreadable"
    else
      PARSED=$(printf '%s' "$LOGJSON" | jq '.total_parsed')
      LOG_SKIPPED=$(printf '%s' "$LOGJSON" | jq '.skipped')
      if [ -z "$PARSED" ] || [ "$PARSED" = 0 ]; then
        LOG_STATUS=unreadable
        if [ "${LOG_SKIPPED:-0}" -gt 0 ] 2>/dev/null; then
          LOG_REASON="logs/factory.jsonl has no parseable JSON lines ($LOG_SKIPPED line(s) skipped)"
        else
          LOG_REASON="logs/factory.jsonl has no parseable JSON lines"
        fi
      else
        LOG_KEPT=$(printf '%s' "$LOGJSON" | jq '.kept')
        LOG_CANCELLED=$(printf '%s' "$LOGJSON" | jq '.cancelled')
        LOG_N=$(printf '%s' "$LOGJSON" | jq '.n')
      fi
    fi
  fi
fi

DATA=$(jq -s \
  --arg project "$FACTORY_PROJECT" \
  --arg repo "$REPO_GH" \
  --arg forge "$FORGE" \
  --argjson days "$DAYS" \
  --argjson limit "$LIMIT" \
  --arg cutoff "$CUTOFF" \
  --arg approvalLabel "$APPROVED_LABEL" \
  --arg approvalCommand "$APPROVAL_COMMAND" \
  --arg me "$ME" \
  --argjson truncated "$TRUNCATED" \
  --arg logStatus "$LOG_STATUS" \
  --arg logReason "$LOG_REASON" \
  --argjson logKept "$LOG_KEPT" \
  --argjson logCancelled "$LOG_CANCELLED" \
  --argjson logN "$LOG_N" \
  --argjson logSkipped "$LOG_SKIPPED" '
  def ep_or_null: try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null;
  def round2: (. * 100 | round) / 100;
  def pct($p; $items):
    ($items | length) as $n
    | if $n == 0 then null
      else ($items | sort) as $s
      | (($p * $n) | ceil) as $rank
      | $s[if $rank < 1 then 0 else $rank - 1 end]
      end;
  def missing_metric($reason; $extra): ({value:null, n:0, missing:true, reason:$reason} + $extra);
  def present_metric($value; $n; $extra): ({value:$value, n:$n, missing:false, reason:null} + $extra);

  . as $prs
  | ($prs | length) as $merged
  | ($prs | map(select(.runsRefused == true)) | length) as $refused_n
  | ($prs | map(select((.commitsSupported == true) and (.commits | type) == "array"))) as $commit_prs
  | ($commit_prs | map([.commits[] | select((.parents | type) == "array" and (.parents | length) >= 2)] | length)) as $update_counts
  | ($update_counts | length) as $un
  | ($update_counts | add // 0) as $update_total
  | ($prs | map(select((.runsRefused != true) and (.runs | type) == "array"))) as $run_prs
  | ($run_prs | map(. as $pr | [.runs[] | select((.createdAt | type) == "string")
      | select((.createdAt | ep_or_null) as $e | $e != null and $pr.createdEpoch != null and $pr.mergedEpoch != null and $e >= $pr.createdEpoch and $e <= $pr.mergedEpoch)] | length)) as $ci_counts
  | ($ci_counts | length) as $cin
  | ($ci_counts | add // 0) as $ci_total
  # Skipped jobs never wait for a runner (GitHub records created_at equal to started_at), so leave them out of the wait
  # samples rather than counting their zero wait and pulling the average down. A re-run rewrites a job created_at to
  # the re-run time while started_at can still hold the earlier attempt time, giving a negative wait; that is not a
  # queue wait, so leave it out too instead of dragging the average below zero.
  | ([$run_prs[] | . as $pr | .runs[] | select((.createdAt | type) == "string")
      | (.createdAt | ep_or_null) as $rc
      | select($rc != null and $pr.createdEpoch != null and $pr.mergedEpoch != null and $rc >= $pr.createdEpoch and $rc <= $pr.mergedEpoch)
      | .jobs[]? | select((.conclusion // "") != "skipped")
      | select((.createdAt | type) == "string" and (.startedAt | type) == "string")
      | ((.createdAt | ep_or_null) as $c | (.startedAt | ep_or_null) as $s | if $c != null and $s != null then ($s - $c) else null end)
      | select(. != null and . >= 0)]) as $waits
  | ($waits | length) as $wn
  | ([$prs[] | select(.createdEpoch != null and .mergedEpoch != null) | .mergedEpoch - .createdEpoch]) as $open_diffs
  | ([$prs[] | select(.mergedEpoch != null) | . as $pr
      | ([.labelEvents[]? | select((.action // "labeled") == "labeled" and (.label // "") == $approvalLabel and (.at | type) == "string")
          | (.at | ep_or_null) | select(. != null and . <= $pr.mergedEpoch)] | max) as $label_at
      | ([.comments[]? | select((.author // "") == $me) | select((((.body // "") | gsub("^\\s+|\\s+$"; "")) == $approvalCommand) and (.createdAt | type) == "string")
          | (.createdAt | ep_or_null) | select(. != null and . <= $pr.mergedEpoch)] | max) as $comment_at
      | ([$label_at, $comment_at] | map(select(. != null)) | max) as $signal
      | {merged: $pr.mergedEpoch, signal: $signal}]) as $approval_pairs
  | ([$approval_pairs[] | select(.signal != null) | .merged - .signal]) as $approval_diffs
  | ($approval_pairs | map(select(.signal == null)) | length) as $missing_approval
  | ([$prs[] | select(.runsRefused == true) | .runsReason] | unique | join("; ")) as $refused_reason
  | (if $refused_n > 0 then "the CI runs read was refused for \($refused_n) merged pull request(s)" + (if $refused_reason != "" then ": " + $refused_reason else "" end) else null end) as $refused_msg
  | (if $merged == 0 then "no merged pull requests in the period" else null end) as $empty_reason
  | (if $un == 0 then
       (if $merged > 0 and $commit_prs == [] and ([$prs[] | select(.commitsSupported == false)] | length) == $merged
        then "the forge has no equivalent: GitLab updates a branch by rebasing, leaving no merge commit to count"
        else "no pull request commits were available in the period" end)
     else null end) as $updates_reason
  | (if $cin == 0 then
       (if $refused_msg != null then $refused_msg
        else "no CI runs were available in the period" end)
     else null end) as $ci_reason
  | (if $wn == 0 then
       (if $refused_msg != null then $refused_msg
        elif $forge == "gitlab" then "the forge has no equivalent: GitLab merge request pipelines do not report when a runner started"
        elif ([$run_prs[] | .runs[]? | .jobs[]? | select((.startedAt // null) == null)] | length) > 0 then "no CI job reported a runner start time"
        else "no CI runs were available in the period" end)
     else null end) as $wait_reason
  | (if ($open_diffs | length) == 0 then "no pull request had both a creation and a merge time in the period" else null end) as $open_reason
  | (if ($approval_diffs | length) == 0 then
       (if $missing_approval > 0 then "no approval signal in reach for " + ($missing_approval | tostring) + " merged pull request(s)"
        else "no approval signal in the period" end)
     else null end) as $approval_reason
  | {
      project:$project, repo:$repo, forge:$forge, days:$days, limit:$limit, cutoff:$cutoff,
      merged:$merged,
      empty:($merged == 0),
      message:(if $merged == 0 then "No merged pull requests in the last \($days) days." else null end),
      truncated:$truncated,
      truncation_reason:(if $truncated then "the period may be truncated: the full page of --limit \($limit) fetched pull requests is ordered by creation date, so an older pull request merged inside the window may be missing" else null end),
      missing:{approval:(if $merged == 0 then 0 else $missing_approval end), truncated:$truncated},
      updates_from_main:(if $merged == 0 then missing_metric($empty_reason; {total:null, max:null})
        elif $un == 0 then missing_metric($updates_reason; {total:null, max:null})
        else present_metric((($update_total / $un) | round2); $un; {total:$update_total, max:($update_counts | max)}) end),
      ci_runs:(if $merged == 0 then missing_metric($empty_reason; {total:null, omitted:$refused_n})
        elif $cin == 0 then missing_metric($ci_reason; {total:null, omitted:$refused_n})
        else present_metric((($ci_total / $cin) | round2); $cin; {total:$ci_total, omitted:$refused_n}) end),
      runner_queue_wait_seconds:(if $merged == 0 then missing_metric($empty_reason; {mean:null, median:null, p90:null, omitted:$refused_n})
        elif $wn == 0 then missing_metric($wait_reason; {mean:null, median:null, p90:null, omitted:$refused_n})
        else present_metric((($waits | add) / $wn | round2); $wn; {mean:(($waits | add) / $wn | round2), median:pct(0.5; $waits), p90:pct(0.9; $waits), omitted:$refused_n}) end),
      approvals:(if $merged == 0 then missing_metric($empty_reason; {kept:null, cancelled:null, skipped:null})
        elif $logStatus != "ok" then missing_metric($logReason; {kept:null, cancelled:null, skipped:null})
        elif $logN == 0 then missing_metric("no log lines for this project in the period"; {kept:null, cancelled:null, skipped:$logSkipped})
        else present_metric({kept:$logKept, cancelled:$logCancelled}; $logN; {kept:$logKept, cancelled:$logCancelled, skipped:$logSkipped}) end),
      open_to_merge_seconds:(if $merged == 0 then missing_metric($empty_reason; {median:null, p90:null})
        elif ($open_diffs | length) == 0 then missing_metric($open_reason; {median:null, p90:null})
        else present_metric(pct(0.5; $open_diffs); ($open_diffs | length); {median:pct(0.5; $open_diffs), p90:pct(0.9; $open_diffs)}) end),
      approval_to_merge_seconds:(if $merged == 0 then missing_metric($empty_reason; {median:null, p90:null})
        elif ($approval_diffs | length) == 0 then missing_metric($approval_reason; {median:null, p90:null})
        else present_metric(pct(0.5; $approval_diffs); ($approval_diffs | length); {median:pct(0.5; $approval_diffs), p90:pct(0.9; $approval_diffs)}) end)
    }
' "$WORK/prs.jsonl") || fail "could not aggregate the merge metrics"
[ -n "$DATA" ] || fail "could not aggregate the merge metrics"

if [ "$JSON" = 1 ]; then
  printf '%s\n' "$DATA"
  exit 0
fi

printf '%s' "$DATA" | jq -r '
  "Merge speed report for \(.project) (\(.forge), \(.repo)), last \(.days) days (merged since \(.cutoff))",
  (if .empty then .message else "Merged pull requests in the window: \(.merged)" end),
  (if .truncated then "WARNING: \(.truncation_reason)" else empty end),
  (if (.ci_runs.omitted // 0) > 0 then "WARNING: the CI runs read was refused for \(.ci_runs.omitted) merged pull request(s); they are left out of CI runs and wait for a free test machine" else empty end),
  "",
  "Updates from main per merged pull request: " + (if .updates_from_main.missing then "no data (\(.updates_from_main.reason))"
    else "mean \(.updates_from_main.value), total \(.updates_from_main.total), max \(.updates_from_main.max) (n=\(.updates_from_main.n))" end),
  "CI runs per merged pull request: " + (if .ci_runs.missing then "no data (\(.ci_runs.reason))"
    else "mean \(.ci_runs.value), total \(.ci_runs.total) (n=\(.ci_runs.n))" end),
  "Wait for a free test machine (seconds): " + (if .runner_queue_wait_seconds.missing then "no data (\(.runner_queue_wait_seconds.reason))"
    else "mean \(.runner_queue_wait_seconds.mean), median \(.runner_queue_wait_seconds.median), slowest tenth \(.runner_queue_wait_seconds.p90) (n=\(.runner_queue_wait_seconds.n))" end),
  "Approvals kept and cancelled: " + (if .approvals.missing then "no data (\(.approvals.reason))"
    else "kept \(.approvals.kept), cancelled \(.approvals.cancelled) (n=\(.approvals.n))"
      + (if (.approvals.skipped // 0) > 0 then ", skipped \(.approvals.skipped) unparseable log line(s)" else "" end) end),
  "Opening to merge (seconds): " + (if .open_to_merge_seconds.missing then "no data (\(.open_to_merge_seconds.reason))"
    else "median \(.open_to_merge_seconds.median), slowest tenth \(.open_to_merge_seconds.p90) (n=\(.open_to_merge_seconds.n))" end),
  "Last approval to merge (seconds): " + (if .approval_to_merge_seconds.missing then "no data (\(.approval_to_merge_seconds.reason))"
    else "median \(.approval_to_merge_seconds.median), slowest tenth \(.approval_to_merge_seconds.p90) (n=\(.approval_to_merge_seconds.n))" end),
  (if .missing.approval > 0 then "Pull requests with no approval signal: \(.missing.approval)" else empty end)
'
