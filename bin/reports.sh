#!/bin/bash
# reports.sh show --json --days 7|30
# Read-only versioned JSON reports for the dashboard. Calls worker-report.sh with --no-usage and
# score-summary.sh, maps their answers into the three reports and cleans free text. Writes nothing
# and starts no network, forge, Orca or version control call. See docs/REPORTS-JSON.md.
set -uo pipefail
if [ "${FACTORY_REPORTS_EXTRA_PATH+set}" = "set" ]; then
  [ -z "$FACTORY_REPORTS_EXTRA_PATH" ] || export PATH="$PATH:$FACTORY_REPORTS_EXTRA_PATH"
else
  export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin"
fi

usage_error() { echo "reports.sh: $*" >&2; exit 2; }

[ $# -gt 0 ] || usage_error "usage: reports.sh show --json --days 7|30"
[ "$1" = "show" ] || usage_error "first argument must be show"
shift
JSON=0
DAYS=""
DAYS_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --json)
      [ "$JSON" = 0 ] || usage_error "--json may be given only once"
      JSON=1
      shift;;
    --days)
      [ "$DAYS_SET" = 0 ] || usage_error "--days may be given only once"
      [ $# -ge 2 ] || usage_error "--days needs a value"
      DAYS="$2"
      DAYS_SET=1
      shift 2;;
    *) usage_error "unknown argument: $1";;
  esac
done
[ "$JSON" = 1 ] || usage_error "--json is required"
[ "$DAYS_SET" = 1 ] || usage_error "--days is required"
case "$DAYS" in
  7|30) ;;
  *) usage_error "--days must be 7 or 30";;
esac

command -v jq >/dev/null 2>&1 || { echo "reports.sh: jq is not installed" >&2; exit 1; }

DIR=${0%/*}
[ "$DIR" != "$0" ] || DIR=.
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
LOG="${FACTORY_LOG:-$SF/logs/factory.jsonl}"
SCORES="${FACTORY_SCORES:-$SF/logs/scores.jsonl}"
FALLBACK_CUTOFF=$(date -u -v-"${DAYS}"d +%FT%TZ 2>/dev/null || date -u -d "$DAYS days ago" +%FT%TZ)

TIMEOUT_PERL='
use strict;
use warnings;
use POSIX qw(:sys_wait_h);
use Time::HiRes qw(time sleep);
my $timeout = shift @ARGV;
my $pid = fork();
exit 125 unless defined $pid;
if ($pid == 0) {
  POSIX::setpgid(0, 0);
  open(STDERR, ">", "/dev/null");
  exec @ARGV;
  exit 127;
}
POSIX::setpgid($pid, $pid);
my $deadline = time() + $timeout;
my $status = -1;
while (1) {
  my $r = waitpid($pid, WNOHANG);
  if ($r == $pid) { $status = $?; last; }
  if ($r == -1) { exit 125; }
  if (time() >= $deadline) {
    kill("TERM", -$pid);
    my $grace = time() + 0.1;
    while (time() < $grace) {
      my $r2 = waitpid($pid, WNOHANG);
      if ($r2 == $pid) { last; }
      sleep 0.02;
    }
    kill("KILL", -$pid);
    waitpid($pid, 0);
    exit 124;
  }
  sleep 0.02;
}
if ($status == -1) { exit 125; }
if (($status & 127) != 0) { exit(128 + ($status & 127)); }
exit($status >> 8);
'

run_limited() { # TIMEOUT SECONDS CMD...
  local timeout=$1
  shift
  LIMIT_OUT=$(perl -e "$TIMEOUT_PERL" "$timeout" "$@" 2>/dev/null)
  LIMIT_RC=$?
}

TOTAL_MS=9000
WORKER_MAX_MS=6500
SCORE_MAX_MS=4000
START_SECS=$(date +%s 2>/dev/null)
case "${START_SECS:-}" in ''|*[!0-9]*) START_SECS=0;; esac
left_ms() {
  local now r
  now=$(date +%s 2>/dev/null)
  case "${now:-}" in ''|*[!0-9]*) now="$START_SECS";; esac
  r=$(( TOTAL_MS - (now - START_SECS) * 1000 ))
  [ "$r" -ge 0 ] || r=0
  printf '%s' "$r"
}
budget_ms() { # MAX RESERVE
  local max=$1 reserve=${2:-0} r
  r=$(( $(left_ms) - reserve ))
  [ "$r" -ge 0 ] || r=0
  [ "$r" -le "$max" ] || r=$max
  printf '%s' "$r"
}
ms_secs() { printf '%d.%03d' "$(( $1 / 1000 ))" "$(( $1 % 1000 ))"; }

source_issue() { # FILE -> missing, unreadable, empty or nothing
  local f=$1 d
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then
    d=${f%/*}
    [ "$d" != "$f" ] || d="."
    [ -n "$d" ] || d="/"
    while [ "$d" != "/" ] && [ "$d" != "." ]; do
      if [ -d "$d" ]; then
        if [ ! -x "$d" ]; then printf 'unreadable'; return 0; fi
        break
      fi
      if [ "${d%/*}" = "$d" ]; then break; fi
      d=${d%/*}
      [ -n "$d" ] || d="/"
    done
    if [ "$d" = "." ] && [ ! -x "." ]; then printf 'unreadable'; return 0; fi
    printf 'missing'; return 0
  fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then printf 'unreadable'; return 0; fi
  if [ ! -s "$f" ]; then printf 'empty'; return 0; fi
}

has_json_object() { # FILE
  local ms
  ms=$(budget_ms 2000 1000)
  [ "$ms" -gt 0 ] || return 1
  run_limited "$(ms_secs "$ms")" jq -Rn 'first(inputs | (fromjson? // empty) | select(type == "object")) // empty' "$1"
  [ "$LIMIT_RC" = 0 ] && [ -n "$LIMIT_OUT" ]
}

data_size() { # JSON
  printf '%s' "$1" | wc -c | tr -d ' '
}

emit_report() { # STATE CALC_AT FROM DATA_JSON
  local state=$1 calc=$2 from=$3 data=$4 msg=""
  case "$state" in
    ok) msg="";;
    no-data) msg="no data";;
    not-installed) msg="report script not installed";;
    *) msg="report unavailable";;
  esac
  jq -c -n --arg state "$state" --arg message "$msg" --arg calc "$calc" --arg from "$from" \
    --argjson days "$DAYS" --slurpfile d <(printf '%s' "$data") '
    {state:$state, message:(if $message == "" then null else $message end),
     calculatedAt:$calc, period:{days:$days, from:$from, to:$calc}, data:$d[0]}'
}

JQ_DEFS='
def q_regex_escape: gsub("(?<c>[\\\\.^$|?*+(){}\\[\\]])"; "\\" + .c);
def q_path_giveback:
  def closes_unopened($open; $close):
    endswith($close) and ((split($close) | length) > (split($open) | length));
  def walk_back($acc):
    ((capture("(?<t>[.,;:!?]+)$") | .t) // null) as $t
    | if $t != null then .[:-($t | length)] | walk_back($t + $acc)
      elif closes_unopened("("; ")") or closes_unopened("["; "]") or closes_unopened("{"; "}")
      then .[-1:] as $c | .[:-1] | walk_back($c + $acc)
      else $acc end;
  walk_back("");
def strip_question_paths($home):
  "(?:\\\\[ ]|[^\\s\"\u0027`<>/])" as $ch
  | "[\\p{Lu}0-9]\($ch)*(?<![.,;:!?)\\]}])" as $word
  | "(?:\($ch)*/|\($word)(?:[ ]\($word)){1,2}/)*\($ch)*" as $rest
  | "(?:Users|home|var|private|tmp|opt|etc|root|Volumes|Applications|usr|mnt|srv|Library|workspace)" as $roots
  | (if ($home | test("^/[^\\s/]")) then "|" + ($home | sub("/+$"; "") | q_regex_escape) else "" end) as $home_root
  | gsub("(?<p>(?:file://(?:localhost)?|(?<![A-Za-z0-9./])(?<![A-Za-z0-9./]_))(?:/\($roots)\($home_root))/\($rest))"; .p | q_path_giveback)
  | (if ($home | length) > 0 then split($home) | join("") else . end);
def strip_prefixed_paths($home):
  "(?:\\\\[ ]|[^\\s\"\u0027`<>/])" as $ch
  | "[\\p{Lu}0-9]\($ch)*(?<![.,;:!?)\\]}])" as $word
  | "(?:\($ch)*/|\($word)(?:[ ]\($word)){1,2}/)*\($ch)*" as $rest
  | "(?:Users|home|var|private|tmp|opt|etc|root|Volumes|Applications|usr|mnt|srv|Library|workspace)" as $roots
  | (if ($home | test("^/[^\\s/]")) then "|" + ($home | sub("/+$"; "") | q_regex_escape) else "" end) as $home_root
  | gsub("(?<p>(?:\\./|//)(?:\($roots)\($home_root))/\($rest))"; .p | q_path_giveback)
  | (if ($home | length) > 0 then split($home) | join("") else . end);
def is_int: (type == "number") and (. == floor) and (. >= 0);
def TS_RE: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
def DAY_RE: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$";
def is_ts: (type == "string") and test(TS_RE);
def is_day: (type == "string") and test(DAY_RE);
def secret_value:
  "(?!\\[removed\\])(?:"
  + "\"\"\"(?:\\\\.|[^\\\\])*?\"\"\""
  + "|\u0027\u0027\u0027(?:\\\\.|[^\\\\])*?\u0027\u0027\u0027"
  + "|\"\"\"(?:\\\\.|[^\\\\])*"
  + "|\u0027\u0027\u0027(?:\\\\.|[^\\\\])*"
  + "|\\\\+\"(?:[^\"\\\\]|\\\\.)*\\\\+\""
  + "|\"(?:[^\"\\\\]|\\\\.)*+(?:\"|\\z)"
  + "|\u0027(?:[^\u0027\\\\]|\\\\.)*+(?:\u0027|\\z)"
  + "|\\{[^{}]*\\}"
  + "|\\[[^\\[\\]]*\\]"
  + "|[^\\s]+"
  + ")";
def secret_word:
  "(?:passwd|password|token|secret|authorization|api[-_]?key)";
def keyed_re:
  "(?i)(?<![A-Za-z0-9_.-])(?<pre>"
  + "[A-Za-z0-9_.-]*?" + secret_word + "[A-Za-z0-9_.-]{0,32}"
  + "[^=:,(\"\u0027`|><~!\\n]{0,60}?[=:,(\"\u0027`|><~!][=:>~*`|!<-]{0,3}\\s?)[\\s\\S]*";
def strip_secrets:
  gsub("-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|$)"; "[removed]")
  | gsub("(?<![A-Za-z0-9])(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|lin_(?:api|oauth)_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|eyJ[A-Za-z0-9_-]{15,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{5,})"; "[removed]")
  | gsub("[Bb]earer [A-Za-z0-9._~+/=-]{16,}"; "[removed]")
  | gsub("(?i)(?<k>\\\\*[\"\u0027]?\\bAuthorization\\\\*[\"\u0027]?\\s*:\\s*\\\\*[\"\u0027]?\\s*(?:Basic|Bearer|Token|Api-?Key))\\\\*[\"\u0027]?\\s+(?<v>" + secret_value + ")"; .k + " [removed]")
  | gsub("(?i)(?<k>--(?:token|password|secret|api[-_]?key)[A-Za-z0-9_.-]*)(?:\\s*[=:]\\s*|\\s+)(?<v>" + secret_value + ")"; .k + " [removed]")
  | gsub("(?<=://)[^/\\s:@]*:[^/\\s]*@"; "[removed]@")
  | gsub(keyed_re; .pre + "[removed]");
def clean_text($home; $max):
  if type == "string" then
    (.[0:4096]
     | gsub("[[:cntrl:]]+"; " ")
     | strip_secrets
     | gsub("\\\\+/"; "/")
     | strip_question_paths($home)
     | strip_prefixed_paths($home)
     | gsub("(?<p>(?<![A-Za-z0-9./])/data/[^\\s\"\u0027`<>)]*)"; .p | q_path_giveback)
     | gsub("(?<p>(?<![A-Za-z0-9])[A-Za-z]:\\\\[^\\s\"\u0027)]*)"; .p | q_path_giveback)
     | gsub("(?<p>(?:\\.\\./)+[^\\s\"\u0027)]*)"; .p | q_path_giveback)
     | gsub("(?<p>~/[^\\s]*)"; .p | q_path_giveback)
     | gsub("(?<p>(?:\\$HOME|\\$\\{HOME\\})/[^\\s]*)"; .p | q_path_giveback)
     | gsub("\\s+"; " ")
     | gsub("^ +| +$"; "")) as $c
    | {value: (if ($c | length) == 0 then null else $c[0:$max] end),
       shortened: (($c | length) > $max)}
  else {value: null, shortened: false}
  end;
def clean_name($home): (clean_text($home; 100)).value;
def clean_reason($home): clean_text($home; 200);
'

WORKER_SCRIPT="$DIR/worker-report.sh"
SCORE_SCRIPT="$DIR/score-summary.sh"

WORKER_EARLY=""
if [ ! -f "$WORKER_SCRIPT" ]; then
  WORKER_EARLY=not-installed
else
  wi=$(source_issue "$LOG")
  case "$wi" in
    missing|empty) WORKER_EARLY=no-data;;
    unreadable) WORKER_EARLY=unavailable;;
  esac
  if [ -z "$WORKER_EARLY" ] && ! has_json_object "$LOG"; then
    WORKER_EARLY=unavailable
  fi
fi
WORKER_OUT=""
WORKER_RC=1
WORKER_DONE_AT=""
if [ -z "$WORKER_EARLY" ]; then
  WORKER_DONE_AT=$(date -u +%FT%TZ)
  W_MS=$(budget_ms "$WORKER_MAX_MS" 1000)
  if [ "$W_MS" -gt 0 ]; then
    run_limited "$(ms_secs "$W_MS")" bash "$WORKER_SCRIPT" --json --no-usage --days "$DAYS"
    WORKER_OUT=$LIMIT_OUT
    WORKER_RC=$LIMIT_RC
    WORKER_DONE_AT=$(date -u +%FT%TZ)
  fi
fi
WORKER_CHECKED_AT=${WORKER_DONE_AT:-$(date -u +%FT%TZ)}

WORKERS_REPORT=""
MERGED_REPORT=""
if [ -n "$WORKER_EARLY" ]; then
  WORKERS_REPORT=$(emit_report "$WORKER_EARLY" "$WORKER_CHECKED_AT" "$FALLBACK_CUTOFF" "null")
  MERGED_REPORT=$(emit_report "$WORKER_EARLY" "$WORKER_CHECKED_AT" "$FALLBACK_CUTOFF" "null")
elif [ "$WORKER_RC" != 0 ]; then
  WORKERS_REPORT=$(emit_report unavailable "$WORKER_DONE_AT" "$FALLBACK_CUTOFF" "null")
  MERGED_REPORT=$(emit_report unavailable "$WORKER_DONE_AT" "$FALLBACK_CUTOFF" "null")
else
  B_MS=$(budget_ms 4000 1000)
  WORKERS_BUILD=""
  W_BUILD_OK=0
  if [ "$B_MS" -gt 0 ]; then
    run_limited "$(ms_secs "$B_MS")" jq -c -n --arg home "$HOME" --argjson days "$DAYS" --slurpfile src <(printf '%s' "$WORKER_OUT") "$JQ_DEFS"'
      ($src | if length == 1 and (.[0] | type) == "object" then .[0] else error("shape") end) as $w
      | if ($w.cutoff | is_ts)
           and ($w.log_lines | is_int)
           and ($w.workers_total | is_int)
           and ($w.workers_on_merged | is_int)
           and ($w.merged_prs | is_int)
           and ($w.merged_tickets | is_int)
           and (($w.workers_per_merged == null) or (($w.workers_per_merged | type) == "number"))
           and (($w.by_stage | type) == "array")
           and (([$w.by_stage[] | (type == "object") and ((.stage == null) or ((.stage | type) == "string")) and ((.workers | is_int))] | all))
        then
          if $w.log_lines == 0 then {state:"no-data", cutoff:$w.cutoff, data:null}
          else {state:"ok", cutoff:$w.cutoff, data:{
            workersStarted:$w.workers_total,
            workersOnMerged:$w.workers_on_merged,
            mergedPullRequests:$w.merged_prs,
            mergedTickets:$w.merged_tickets,
            workersPerMergedPullRequest:$w.workers_per_merged,
            byStage:[$w.by_stage[] | {stage:(.stage | clean_name($home)), workers:.workers}]
          }} end
        else error("shape") end
    '
    WORKERS_BUILD=$LIMIT_OUT
    [ "$LIMIT_RC" = 0 ] && W_BUILD_OK=1 || W_BUILD_OK=0
  fi
  if [ "$W_BUILD_OK" = 1 ]; then
    W_STATE=$(printf '%s' "$WORKERS_BUILD" | jq -r '.state')
    W_CUTOFF=$(printf '%s' "$WORKERS_BUILD" | jq -r '.cutoff')
    W_DATA=$(printf '%s' "$WORKERS_BUILD" | jq -c '.data')
  else
    W_STATE=unavailable
    W_CUTOFF=""
    W_DATA="null"
  fi
  if [ "$W_STATE" = ok ]; then
    if [ "$(data_size "$W_DATA")" -gt 300000 ]; then
      W_STATE=unavailable
      W_DATA="null"
    fi
  elif [ "$W_STATE" = no-data ]; then
    W_DATA="null"
  else
    W_STATE=unavailable
    W_DATA="null"
  fi
  W_FROM=${W_CUTOFF:-$FALLBACK_CUTOFF}
  WORKERS_REPORT=$(emit_report "$W_STATE" "$WORKER_DONE_AT" "$W_FROM" "$W_DATA")

  B_MS=$(budget_ms 4000 1000)
  MERGED_BUILD=""
  M_BUILD_OK=0
  if [ "$B_MS" -gt 0 ]; then
    run_limited "$(ms_secs "$B_MS")" jq -c -n --arg home "$HOME" --argjson days "$DAYS" --slurpfile src <(printf '%s' "$WORKER_OUT") "$JQ_DEFS"'
      ($src | if length == 1 and (.[0] | type) == "object" then .[0] else error("shape") end) as $w
      | if ($w.cutoff | is_ts)
           and ($w.log_lines | is_int)
           and ($w.merged_prs | is_int)
           and (($w.log_first_time == null) or ($w.log_first_time | is_ts))
           and (($w.policy_read | type) == "boolean")
           and (($w.merged_by_day | type) == "array")
           and (([$w.merged_by_day[] | (type == "object") and ((.day == null) or (.day | is_day)) and ((.merged == null) or ((.merged | is_int))) and ((.partial | type) == "boolean")] | all))
           and (($w.merged_by_repository | type) == "array")
           and (([$w.merged_by_repository[] | (type == "object") and ((.project == null) or ((.project | type) == "string")) and ((.repository == null) or ((.repository | type) == "string")) and ((.merged | is_int))] | all))
        then
          if $w.log_lines == 0 then {state:"no-data", cutoff:$w.cutoff, data:null}
          else {state:"ok", cutoff:$w.cutoff, data:{
            total:$w.merged_prs,
            logStartedAt:$w.log_first_time,
            policyRead:$w.policy_read,
            byDay:[$w.merged_by_day[] | {day:.day, merged:.merged, partial:.partial}],
            byRepository:[$w.merged_by_repository[] | {project:(.project | clean_name($home)), repository:(.repository | clean_name($home)), merged:.merged}]
          }} end
        else error("shape") end
    '
    MERGED_BUILD=$LIMIT_OUT
    [ "$LIMIT_RC" = 0 ] && M_BUILD_OK=1 || M_BUILD_OK=0
  fi
  if [ "$M_BUILD_OK" = 1 ]; then
    M_STATE=$(printf '%s' "$MERGED_BUILD" | jq -r '.state')
    M_CUTOFF=$(printf '%s' "$MERGED_BUILD" | jq -r '.cutoff')
    M_DATA=$(printf '%s' "$MERGED_BUILD" | jq -c '.data')
  else
    M_STATE=unavailable
    M_CUTOFF=""
    M_DATA="null"
  fi
  if [ "$M_STATE" = ok ]; then
    if [ "$(data_size "$M_DATA")" -gt 300000 ]; then
      M_STATE=unavailable
      M_DATA="null"
    fi
  elif [ "$M_STATE" = no-data ]; then
    M_DATA="null"
  else
    M_STATE=unavailable
    M_DATA="null"
  fi
  M_FROM=${M_CUTOFF:-$FALLBACK_CUTOFF}
  MERGED_REPORT=$(emit_report "$M_STATE" "$WORKER_DONE_AT" "$M_FROM" "$M_DATA")
fi

SCORE_EARLY=""
if [ ! -f "$SCORE_SCRIPT" ]; then
  SCORE_EARLY=not-installed
else
  si=$(source_issue "$SCORES")
  case "$si" in
    missing|empty) SCORE_EARLY=no-data;;
    unreadable) SCORE_EARLY=unavailable;;
  esac
  if [ -z "$SCORE_EARLY" ] && ! has_json_object "$SCORES"; then
    SCORE_EARLY=unavailable
  fi
fi
SCORE_OUT=""
SCORE_RC=1
SCORE_DONE_AT=""
if [ -z "$SCORE_EARLY" ]; then
  SCORE_DONE_AT=$(date -u +%FT%TZ)
  S_MS=$(budget_ms "$SCORE_MAX_MS" 1000)
  if [ "$S_MS" -gt 0 ]; then
    run_limited "$(ms_secs "$S_MS")" bash "$SCORE_SCRIPT" --json --days "$DAYS"
    SCORE_OUT=$LIMIT_OUT
    SCORE_RC=$LIMIT_RC
    SCORE_DONE_AT=$(date -u +%FT%TZ)
  fi
fi
SCORE_CHECKED_AT=${SCORE_DONE_AT:-$(date -u +%FT%TZ)}

if [ -n "$SCORE_EARLY" ]; then
  SCORES_REPORT=$(emit_report "$SCORE_EARLY" "$SCORE_CHECKED_AT" "$FALLBACK_CUTOFF" "null")
elif [ "$SCORE_RC" != 0 ]; then
  SCORES_REPORT=$(emit_report unavailable "$SCORE_DONE_AT" "$FALLBACK_CUTOFF" "null")
else
  B_MS=$(budget_ms 4000 1000)
  SCORES_BUILD=""
  S_BUILD_OK=0
  if [ "$B_MS" -gt 0 ]; then
    run_limited "$(ms_secs "$B_MS")" jq -c -n --arg home "$HOME" --argjson days "$DAYS" --slurpfile src <(printf '%s' "$SCORE_OUT") "$JQ_DEFS"'
      ($src | if length == 1 and (.[0] | type) == "object" then .[0] else error("shape") end) as $s
      | if ($s.cutoff | is_ts)
           and ($s.total_entries | is_int)
           and ($s.valid_total | is_int)
           and (($s.data_quality | type) == "object")
           and ($s.data_quality.failed | is_int)
           and ($s.data_quality.no_review | is_int)
           and (($s.judges | type) == "array")
           and (([$s.judges[] | (type == "object") and ((.judge_model == null) or ((.judge_model | type) == "string")) and ((.scorer == null) or ((.scorer | type) == "string")) and ((.total | is_int)) and ((.excellent | is_int)) and ((.good | is_int)) and ((.weak | is_int)) and ((.fail | is_int)) and ((.low | is_int)) and ((.low_share | type) == "number")] | all))
           and (($s.developer_models | type) == "array")
           and (([$s.developer_models[] | (type == "object") and ((.builder_model == null) or ((.builder_model | type) == "string")) and ((.total | is_int)) and ((.excellent | is_int)) and ((.good | is_int)) and ((.weak | is_int)) and ((.fail | is_int)) and ((.low | is_int)) and ((.low_share | type) == "number")] | all))
           and (($s.common_reasons | type) == "array")
           and (([$s.common_reasons[] | (type == "object") and ((.reason == null) or ((.reason | type) == "string")) and ((.count | is_int))] | all))
        then
          if $s.total_entries == 0 then {state:"no-data", cutoff:$s.cutoff, data:null}
          else {state:"ok", cutoff:$s.cutoff, data:{
            totalEntries:$s.total_entries,
            validTotal:$s.valid_total,
            failed:$s.data_quality.failed,
            noReview:$s.data_quality.no_review,
            judges:[$s.judges[] | {judgeModel:(.judge_model | clean_name($home)), scorer:(.scorer | clean_name($home)), total:.total, excellent:.excellent, good:.good, weak:.weak, fail:.fail, low:.low, lowShare:.low_share}],
            developerModels:[$s.developer_models[] | {model:(.builder_model | clean_name($home)), total:.total, excellent:.excellent, good:.good, weak:.weak, fail:.fail, low:.low, lowShare:.low_share}],
            lowScoreReasons:[$s.common_reasons[] | (.reason | clean_reason($home)) as $r | {reason:$r.value, count:.count, shortened:$r.shortened}]
          }} end
        else error("shape") end
    '
    SCORES_BUILD=$LIMIT_OUT
    [ "$LIMIT_RC" = 0 ] && S_BUILD_OK=1 || S_BUILD_OK=0
  fi
  if [ "$S_BUILD_OK" = 1 ]; then
    S_STATE=$(printf '%s' "$SCORES_BUILD" | jq -r '.state')
    S_CUTOFF=$(printf '%s' "$SCORES_BUILD" | jq -r '.cutoff')
    S_DATA=$(printf '%s' "$SCORES_BUILD" | jq -c '.data')
  else
    S_STATE=unavailable
    S_CUTOFF=""
    S_DATA="null"
  fi
  if [ "$S_STATE" = ok ]; then
    if [ "$(data_size "$S_DATA")" -gt 300000 ]; then
      S_STATE=unavailable
      S_DATA="null"
    fi
  elif [ "$S_STATE" = no-data ]; then
    S_DATA="null"
  else
    S_STATE=unavailable
    S_DATA="null"
  fi
  S_FROM=${S_CUTOFF:-$FALLBACK_CUTOFF}
  SCORES_REPORT=$(emit_report "$S_STATE" "$SCORE_DONE_AT" "$S_FROM" "$S_DATA")
fi

GENERATED_AT=$(date -u +%FT%TZ)
A_MS=$(budget_ms 2000 0)
ANSWER=""
A_RC=125
if [ "$A_MS" -gt 0 ]; then
  if command -v perl >/dev/null 2>&1; then
    run_limited "$(ms_secs "$A_MS")" jq -c -n --arg generatedAt "$GENERATED_AT" --argjson days "$DAYS" \
      --slurpfile w <(printf '%s' "$WORKERS_REPORT") \
      --slurpfile m <(printf '%s' "$MERGED_REPORT") \
      --slurpfile s <(printf '%s' "$SCORES_REPORT") '
      if ($w | length) == 1 and ($m | length) == 1 and ($s | length) == 1
         and ($w[0] | type) == "object" and ($m[0] | type) == "object" and ($s[0] | type) == "object"
      then {schemaVersion:1, generatedAt:$generatedAt, days:$days,
            reports:{workers:$w[0], mergedPullRequests:$m[0], scores:$s[0]}}
      else error("shape") end
    '
    ANSWER=$LIMIT_OUT
    A_RC=$LIMIT_RC
  else
    ANSWER=$(jq -c -n --arg generatedAt "$GENERATED_AT" --argjson days "$DAYS" \
      --slurpfile w <(printf '%s' "$WORKERS_REPORT") \
      --slurpfile m <(printf '%s' "$MERGED_REPORT") \
      --slurpfile s <(printf '%s' "$SCORES_REPORT") '
      if ($w | length) == 1 and ($m | length) == 1 and ($s | length) == 1
         and ($w[0] | type) == "object" and ($m[0] | type) == "object" and ($s[0] | type) == "object"
      then {schemaVersion:1, generatedAt:$generatedAt, days:$days,
            reports:{workers:$w[0], mergedPullRequests:$m[0], scores:$s[0]}}
      else error("shape") end
    ' 2>/dev/null)
    A_RC=$?
  fi
fi
[ "$A_RC" = 0 ] || { echo "reports.sh: cannot build answer" >&2; exit 1; }
printf '%s\n' "$ANSWER"
