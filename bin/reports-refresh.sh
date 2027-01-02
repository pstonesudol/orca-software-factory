#!/bin/bash
# reports-refresh.sh refresh --json [--daily]
# Starts a detached background refresh of the slow dashboard reports (tokens, conversation size and
# merge times) at low priority. `reports-refresh.sh run` is internal and only works when the launcher
# starts it with the lock held. See docs/REPORTS-JSON.md.
set -uo pipefail

DIR=${0%/*}
[ "$DIR" != "$0" ] || DIR=.
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
POL="${FACTORY_POLICY:-$SF/intake-policy.json}"
STATE="$SF/state/reports"
STATE_FILE="$STATE/state.json"
HISTORY_FILE="$STATE/history.json"
LOCK_FILE="$STATE/refresh.lock"

usage_error() { echo "reports-refresh.sh: $*" >&2; exit 2; }

now_iso() { date -u +%FT%TZ; }
iso_from_epoch() { # EPOCH -> UTC timestamp
  date -u -r "$1" +%FT%TZ 2>/dev/null || date -u -d "@$1" +%FT%TZ
}
iso_epoch() { # ISO -> epoch seconds
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || date -u -d "$1" +%s
}
history_cutoff() { # DAY -> UTC day 399 days before DAY
  local day_epoch
  day_epoch=$(date -u -j -f "%Y-%m-%d" "$1" +%s 2>/dev/null || date -u -d "$1" +%s) || { printf '%s' "$1"; return; }
  case "$day_epoch" in ''|*[!0-9]*) printf '%s' "$1"; return;; esac
  iso_from_epoch "$((day_epoch - 399 * 86400))" | cut -c1-10
}

DUE_JQ='
def old($t; $secs; $now):
  if ($t|type) != "string" then true
  else (try ($t | fromdateiso8601) catch null) as $e
    | if $e == null then true else (($e > $now) or (($now - $e) >= $secs)) end
  end;
'

SLUGS_JQ='
if type == "object" and (.repositories|type) == "object" then
  . as $p
  | ($p.linear.excludedProjects // []) as $ex
  | [ $p.repositories | keys_unsorted[]
      | select(. as $name | ($ex | index($name)) == null)
      | . as $name | $p.repositories[$name] as $r
      | ($r.forge // "github") as $f
      | (if ($r.slug|type) == "string" and ($r.slug|length) > 0 then $r.slug
         elif $f == "gitlab" then (($r.project // "") | split("/") | last | ascii_downcase)
         else (($r.github // "") | split("/") | last | ascii_downcase) end) ]
  | unique
else empty end
'

PROJECTS_JQ='
if type == "object" and (.repositories|type) == "object" then
  . as $p
  | ($p.linear.excludedProjects // []) as $ex
  | reduce ($p.repositories | keys_unsorted[]) as $name ({};
      if ($ex | index($name)) != null then .
      else
        $p.repositories[$name] as $r
        | ($r.forge // "github") as $f
        | (if ($r.slug|type) == "string" and ($r.slug|length) > 0 then $r.slug
           elif $f == "gitlab" then (($r.project // "") | split("/") | last | ascii_downcase)
           else (($r.github // "") | split("/") | last | ascii_downcase) end) as $slug
        | if has($slug) then . else .[$slug] = $name end
      end)
else empty end
'

# ---- request path: decide and launch, without sourcing lib.sh ----
if [ $# -gt 0 ] && [ "$1" = "decide" ]; then
  shift
  DAILY=0
  if [ $# -gt 0 ]; then
    [ $# -eq 1 ] && [ "$1" = "--daily" ] || exit 2
    DAILY=1
  fi
  command -v jq >/dev/null 2>&1 || exit 1
  TODAY_D=$(date -u +%Y-%m-%d)
  if [ "$DAILY" = 1 ]; then
    LAST=""
    if [ -f "$STATE_FILE" ] && [ -r "$STATE_FILE" ]; then
      LAST=$(jq -r '.lastDailyDay // empty' "$STATE_FILE" 2>/dev/null) || LAST=""
    fi
    if [ "$LAST" = "$TODAY_D" ]; then
      printf 'not-due\n'
    else
      printf 'started\n'
    fi
    exit 0
  fi
  STATE_PATH="/dev/null"
  if [ -f "$STATE_FILE" ] && [ -r "$STATE_FILE" ]; then STATE_PATH="$STATE_FILE"; fi
  POLICY_PATH="/dev/null"
  if [ -f "$POL" ] && [ -r "$POL" ]; then POLICY_PATH="$POL"; fi
  NOW_D=$(date -u +%s)
  DUE=$(jq -r -n --argjson now "$NOW_D" --rawfile state_raw "$STATE_PATH" --rawfile policy_raw "$POLICY_PATH" "$DUE_JQ"'
    ($state_raw | try fromjson catch null) as $s
    | ($policy_raw | try fromjson catch null) as $p
    | if ($s|type) != "object" or ($s.reports|type) != "object" then true
      else
        ($s.reports.tokens // {}) as $t
        | ($s.reports.conversationSize // {}) as $c
        | (old($t.good.calculatedAt; 600; $now) and old($t.attemptAt; 600; $now)) as $td
        | (old($c.good.calculatedAt; 600; $now) and old($c.attemptAt; 600; $now)) as $cd
        | (if ($p|type) != "object" or ($p.repositories|type) != "object" then false
           else
             ($p.linear.excludedProjects // []) as $ex
             | [ $p.repositories | keys_unsorted[]
                 | select(. as $name | ($ex | index($name)) == null)
                 | . as $name | $p.repositories[$name] as $r
                 | ($r.forge // "github") as $f
                 | (if ($r.slug|type) == "string" and ($r.slug|length) > 0 then $r.slug
                    elif $f == "gitlab" then (($r.project // "") | split("/") | last | ascii_downcase)
                    else (($r.github // "") | split("/") | last | ascii_downcase) end) ]
             | unique
             | [ .[] as $slug
                 | ([($s.reports.mergeTimes.repositories // [])[]? | select(type == "object" and .repository == $slug)] | first // null) as $row
                 | if $row == null then true else old($row.attemptAt; 3600; $now) end ]
             | any
           end) as $md
        | ($td or $cd or $md)
      end
  ' 2>/dev/null) || DUE="true"
  if [ "$DUE" = "true" ]; then printf 'started\n'; else printf 'fresh\n'; fi
  exit 0
fi

if [ $# -gt 0 ] && [ "$1" = "rate-left" ]; then
  shift
  [ $# -eq 2 ] || usage_error "rate-left takes a forge and a repository"
  RATE_FORGE=$1
  RATE_REPO=$2
  FORGE=$RATE_FORGE
  export FORGE
  # shellcheck disable=SC2034 # read by bin/lib.sh when it is sourced below
  FACTORY_READONLY=1
  FORGE_READONLY=1
  FACTORY_DEFER_PROJECT=1
  export FACTORY_READONLY FORGE_READONLY FACTORY_DEFER_PROJECT
  set +u
  . "$DIR/lib.sh" || exit 1
  . "$DIR/forge.sh" || exit 1
  set -u
  cr_rate_left "$RATE_REPO"
  exit $?
fi

if [ $# -eq 0 ]; then
  usage_error "usage: reports-refresh.sh refresh --json [--daily]"
fi
CMD=$1
shift
case "$CMD" in
  refresh) ;;
  run)
    [ $# -eq 0 ] || usage_error "run takes no arguments"
    ;;
  *) usage_error "first argument must be refresh";;
esac

if [ "$CMD" = "refresh" ]; then
  JSON=0
  DAILY=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --json)
        [ "$JSON" = 0 ] || usage_error "--json may be given only once"
        JSON=1
        shift;;
      --daily)
        [ "$DAILY" = 0 ] || usage_error "--daily may be given only once"
        DAILY=1
        shift;;
      *) usage_error "unknown argument: $1";;
    esac
  done
  [ "$JSON" = 1 ] || usage_error "--json is required"
  command -v jq >/dev/null 2>&1 || { echo "reports-refresh.sh: jq is not installed" >&2; exit 1; }
  command -v perl >/dev/null 2>&1 || { echo "reports-refresh.sh: perl is not installed" >&2; exit 1; }
  if ! mkdir -p "$STATE" 2>/dev/null || [ ! -d "$STATE" ] || [ ! -w "$STATE" ]; then
    echo "reports-refresh.sh: cannot write the reports state folder" >&2
    exit 1
  fi
  WTEST="$STATE/.write-test.$$"
  if ! ( : > "$WTEST" ) 2>/dev/null; then
    echo "reports-refresh.sh: cannot write the reports state folder" >&2
    exit 1
  fi
  rm -f "$WTEST" 2>/dev/null || true

  LAUNCH_PERL='
use strict;
use warnings;
use Fcntl qw(:flock O_RDWR O_CREAT F_GETFD F_SETFD FD_CLOEXEC);
use POSIX qw(setsid nice);
use Time::HiRes qw(sleep);
my ($lock, $script, $trigger, $daily) = @ARGV;
my $fh;
sysopen($fh, $lock, O_RDWR | O_CREAT, 0644) or do {
  print STDERR "reports-refresh.sh: cannot open the refresh lock\n";
  exit 1;
};
my $got = 0;
for my $i (0..4) {
  if (flock($fh, LOCK_EX | LOCK_NB)) { $got = 1; last; }
  sleep(0.05) if $i < 4;
}
unless ($got) { print "running\n"; exit 0; }
my @dargs = ("bash", $script, "decide");
push @dargs, "--daily" if $daily eq "1";
open(my $dp, "-|", @dargs) or do {
  print STDERR "reports-refresh.sh: cannot decide what is due\n";
  exit 1;
};
my $res = do { local $/; <$dp> };
my $dok = close($dp);
$res = "" unless defined $res;
chomp($res);
if (!$dok || $res !~ /^(started|fresh|not-due)$/) {
  print STDERR "reports-refresh.sh: cannot decide what is due\n";
  exit 1;
}
if ($res ne "started") {
  close $fh;
  print "$res\n";
  exit 0;
}
my $pid = fork();
defined $pid or do {
  print STDERR "reports-refresh.sh: cannot start the refresh\n";
  exit 1;
};
if ($pid == 0) {
  setsid();
  open(STDIN, "<", "/dev/null");
  open(STDOUT, ">", "/dev/null");
  open(STDERR, ">", "/dev/null");
  my $flags = fcntl($fh, F_GETFD, 0);
  fcntl($fh, F_SETFD, $flags & ~FD_CLOEXEC) if defined $flags;
  $ENV{FACTORY_REPORTS_RUN} = "1";
  $ENV{FACTORY_REPORTS_LOCK_FD} = fileno($fh);
  $ENV{FACTORY_REPORTS_TRIGGER} = $trigger;
  my $current = nice(0);
  $current = defined $current ? 0 + $current : 0;
  my $delta = $current < 19 ? 19 - $current : 0;
  nice($delta) if $delta > 0;
  exec("bash", $script, "run") or exit 1;
  exit 1;
}
close $fh;
print "started\n";
exit 0;
'
  TRIGGER="request"
  [ "$DAILY" = 1 ] && TRIGGER="daily"
  RESULT=$(perl -e "$LAUNCH_PERL" "$LOCK_FILE" "$DIR/reports-refresh.sh" "$TRIGGER" "$DAILY")
  LRC=$?
  [ $LRC -eq 0 ] || exit 1
  case "$RESULT" in
    started) MSG="refresh started";;
    running) MSG="a refresh is already running";;
    fresh) MSG="reports are fresh";;
    not-due) MSG="daily refresh already ran today";;
    *) echo "reports-refresh.sh: cannot start the refresh" >&2; exit 1;;
  esac
  GENERATED=$(now_iso)
  jq -c -n --arg generatedAt "$GENERATED" --arg result "$RESULT" --arg message "$MSG" \
    '{schemaVersion:1, generatedAt:$generatedAt, result:$result, message:$message}' || exit 1
  exit 0
fi

# ---- internal runner ----
[ "${FACTORY_REPORTS_RUN:-}" = 1 ] || { echo "reports-refresh.sh: run is internal; use refresh --json" >&2; exit 2; }
case "${FACTORY_REPORTS_LOCK_FD:-}" in
  ''|*[!0-9]*) echo "reports-refresh.sh: run is internal; the launcher must hold the lock" >&2; exit 2;;
esac
command -v jq >/dev/null 2>&1 || { echo "reports-refresh.sh: jq is not installed" >&2; exit 1; }

# shellcheck disable=SC2034 # read by bin/lib.sh when it is sourced below
FACTORY_READONLY=1
FORGE_READONLY=1
FACTORY_DEFER_PROJECT=1
export FACTORY_READONLY FORGE_READONLY FACTORY_DEFER_PROJECT
set +u
. "$DIR/lib.sh" || { echo "reports-refresh.sh: cannot load lib.sh" >&2; exit 1; }
. "$DIR/forge.sh" || { echo "reports-refresh.sh: cannot load forge.sh" >&2; exit 1; }
set -u

WORKDIR="$STATE/work"
state_update() {
  local tmp="$STATE/.state.json.tmp.$$"
  if jq -c "$@" "$STATE_FILE" > "$tmp" 2>/dev/null && jq -e . "$tmp" >/dev/null 2>&1; then
    mv -f "$tmp" "$STATE_FILE" || { rm -f "$tmp"; return 1; }
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}
history_update() {
  local tmp="$STATE/.history.json.tmp.$$"
  if jq -c "$@" "$HISTORY_FILE" > "$tmp" 2>/dev/null && jq -e . "$tmp" >/dev/null 2>&1; then
    mv -f "$tmp" "$HISTORY_FILE" || { rm -f "$tmp"; return 1; }
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

# Initialize state and history, renaming an unreadable file to .bad.
if [ -e "$STATE_FILE" ] || [ -L "$STATE_FILE" ]; then
  if [ ! -f "$STATE_FILE" ] || [ ! -r "$STATE_FILE" ] || ! jq -e 'type == "object" and (.reports|type) == "object"' "$STATE_FILE" >/dev/null 2>&1; then
    rm -f "$STATE_FILE.bad" 2>/dev/null || true
    mv -f "$STATE_FILE" "$STATE_FILE.bad" 2>/dev/null || rm -rf "$STATE_FILE" 2>/dev/null || true
  fi
fi
if [ ! -e "$STATE_FILE" ]; then
  printf '%s' '{"schemaVersion":1,"lastDailyDay":null,"refresh":{"startedAt":null,"finishedAt":null,"trigger":null,"outcome":null},"reports":{"tokens":{"attemptAt":null,"outcome":null,"problem":null,"good":null},"conversationSize":{"attemptAt":null,"outcome":null,"problem":null,"good":null},"mergeTimes":{"repositories":[]}}}' > "$STATE_FILE.tmp.$$" \
    && mv -f "$STATE_FILE.tmp.$$" "$STATE_FILE" || { echo "reports-refresh.sh: cannot write the reports state" >&2; exit 1; }
fi
state_update '
  .schemaVersion = 1
  | .lastDailyDay = (.lastDailyDay // null)
  | .refresh = {
      startedAt: (.refresh.startedAt // null),
      finishedAt: (.refresh.finishedAt // null),
      trigger: (.refresh.trigger // null),
      outcome: (.refresh.outcome // null)
    }
  | .reports.tokens = ((.reports.tokens // {}) + {
      attemptAt: (.reports.tokens.attemptAt // null),
      outcome: (.reports.tokens.outcome // null),
      problem: (.reports.tokens.problem // null),
      good: (.reports.tokens.good // null)
    })
  | .reports.conversationSize = ((.reports.conversationSize // {}) + {
      attemptAt: (.reports.conversationSize.attemptAt // null),
      outcome: (.reports.conversationSize.outcome // null),
      problem: (.reports.conversationSize.problem // null),
      good: (.reports.conversationSize.good // null)
    })
  | .reports.mergeTimes = {
      problem: (.reports.mergeTimes.problem // null),
      repositories: [((.reports.mergeTimes.repositories // [])[]? | select(type == "object") | {
        project: (.project // null),
        repository: (.repository // null),
        attemptAt: (.attemptAt // null),
        outcome: (.outcome // null),
        problem: (.problem // null),
        good: (.good // null)
      })]
    }
' || { echo "reports-refresh.sh: cannot write the reports state" >&2; exit 1; }

if [ -e "$HISTORY_FILE" ] || [ -L "$HISTORY_FILE" ]; then
  if [ ! -f "$HISTORY_FILE" ] || [ ! -r "$HISTORY_FILE" ] || ! jq -e 'type == "object" and (.factory|type) == "array" and (.repositories|type) == "array"' "$HISTORY_FILE" >/dev/null 2>&1; then
    rm -f "$HISTORY_FILE.bad" 2>/dev/null || true
    mv -f "$HISTORY_FILE" "$HISTORY_FILE.bad" 2>/dev/null || rm -rf "$HISTORY_FILE" 2>/dev/null || true
  fi
fi
if [ ! -e "$HISTORY_FILE" ]; then
  printf '%s' '{"schemaVersion":1,"note":"Values are the rolling window as of each UTC day, not that day'"'"'s own total.","factory":[],"repositories":[]}' > "$HISTORY_FILE.tmp.$$" \
    && mv -f "$HISTORY_FILE.tmp.$$" "$HISTORY_FILE" || { echo "reports-refresh.sh: cannot write the reports history" >&2; exit 1; }
fi
history_update '
  .schemaVersion = 1
  | .note = "Values are the rolling window as of each UTC day, not that day\u0027s own total."
  | .factory = ([.factory[]? | select(type == "object" and (.day|type) == "string")])
  | .repositories = ([.repositories[]? | select(type == "object" and (.day|type) == "string" and (.repository|type) == "string")])
' || { echo "reports-refresh.sh: cannot write the reports history" >&2; exit 1; }

# Mark anything left unfinished by a killed earlier run as stopped before a new run starts.
state_update --arg at "$(now_iso)" '
  (if (.reports.tokens.attemptAt != null and .reports.tokens.outcome == null)
   then .reports.tokens.outcome = "stopped" | .reports.tokens.problem = "refresh stopped before it finished" else . end)
  | (if (.reports.conversationSize.attemptAt != null and .reports.conversationSize.outcome == null)
     then .reports.conversationSize.outcome = "stopped" | .reports.conversationSize.problem = "refresh stopped before it finished" else . end)
  | .reports.mergeTimes.repositories |= map(if (.attemptAt != null and .outcome == null)
       then .outcome = "stopped" | .problem = "refresh stopped before it finished" else . end)
  | (if (.refresh.startedAt != null and .refresh.outcome == null)
     then .refresh.outcome = "stopped" | .refresh.finishedAt = $at else . end)
' || true

rm -rf "$WORKDIR" 2>/dev/null || true
mkdir -p "$WORKDIR" || { echo "reports-refresh.sh: cannot create the reports work folder" >&2; exit 1; }
export TMPDIR="$WORKDIR"

cleanup_work() {
  rm -rf "$WORKDIR" 2>/dev/null || true
  mkdir -p "$WORKDIR" 2>/dev/null || true
}

TRIGGER="${FACTORY_REPORTS_TRIGGER:-request}"
case "$TRIGGER" in request|daily) ;; *) TRIGGER=request;; esac

STARTED_AT=$(now_iso)
TODAY=${STARTED_AT%%T*}
if [ "$TRIGGER" = "daily" ]; then
  state_update --arg at "$STARTED_AT" --arg trigger "$TRIGGER" --arg today "$TODAY" \
    '.lastDailyDay = $today | .refresh = {startedAt:$at, finishedAt:null, trigger:$trigger, outcome:null}' \
    || { echo "reports-refresh.sh: cannot write the reports state" >&2; exit 1; }
else
  state_update --arg at "$STARTED_AT" --arg trigger "$TRIGGER" \
    '.refresh = {startedAt:$at, finishedAt:null, trigger:$trigger, outcome:null}' \
    || { echo "reports-refresh.sh: cannot write the reports state" >&2; exit 1; }
fi

# Keep 2000 GitHub calls for intake and merging, plus a 500 call budget for the coming repository read
# (about 22 calls per pull request at limit 20, plus lookups).
GITHUB_RESERVE_CALLS=2000
GITHUB_READ_BUDGET_CALLS=500
TOTAL_LIMIT=3600
case "${FACTORY_REPORTS_TOTAL_TIMEOUT:-}" in
  ''|*[!0-9]*|0) ;;
  *) TOTAL_LIMIT=$FACTORY_REPORTS_TOTAL_TIMEOUT;;
esac
STEP_OVERRIDE=""
case "${FACTORY_REPORTS_STEP_TIMEOUT:-}" in
  ''|*[!0-9]*|0) ;;
  *) STEP_OVERRIDE=$FACTORY_REPORTS_STEP_TIMEOUT;;
esac
TOTAL_START=$(date -u +%s)
TOTAL_DEADLINE=$((TOTAL_START + TOTAL_LIMIT))
time_left() {
  local n r
  n=$(date -u +%s)
  r=$((TOTAL_DEADLINE - n))
  [ "$r" -lt 0 ] && r=0
  printf '%s' "$r"
}
effective_timeout() { # OWN_LIMIT
  local own=$1 tl lim
  tl=$(time_left)
  [ "$tl" -gt 0 ] || { printf '0'; return; }
  lim=$own
  if [ -n "$STEP_OVERRIDE" ] && [ "$STEP_OVERRIDE" -lt "$lim" ]; then lim=$STEP_OVERRIDE; fi
  if [ "$tl" -lt "$lim" ]; then lim=$tl; fi
  printf '%s' "$lim"
}

ANY_SUCCESS=0
ANY_PROBLEM=0
ANY_TIMEOUT=0
STOP_SIGNAL=0
STEP_PID=""
on_signal() {
  STOP_SIGNAL=1
  if [ -n "${STEP_PID:-}" ]; then
    kill -TERM "$STEP_PID" 2>/dev/null || true
  fi
}
trap 'on_signal' TERM INT HUP

LIMIT_PERL='
use strict;
use warnings;
use POSIX qw(:sys_wait_h setpgid);
use Time::HiRes qw(time sleep);
my $timeout = shift @ARGV;
my $parent = shift @ARGV;
my $stop = 0;
my $sigexit = 143;
$SIG{TERM} = sub { $stop = 1; $sigexit = 143; };
$SIG{INT} = sub { $stop = 1; $sigexit = 130; };
$SIG{HUP} = sub { $stop = 1; $sigexit = 129; };
my $pid = fork();
exit 125 unless defined $pid;
if ($pid == 0) {
  POSIX::setpgid(0, 0);
  exec @ARGV;
  exit 127;
}
POSIX::setpgid($pid, $pid);
my $deadline = time() + $timeout;
my $status = -1;
sub kill_group {
  kill("TERM", -$pid);
  my $grace = time() + 0.2;
  my $reaped = 0;
  while (time() < $grace) {
    unless ($reaped) {
      my $r = waitpid($pid, WNOHANG);
      if ($r == $pid) { $status = $?; $reaped = 1; }
      elsif ($r == -1) { $reaped = 1; }
    }
    sleep 0.02;
  }
  kill("KILL", -$pid);
  unless ($reaped) {
    waitpid($pid, 0);
    $status = $?;
  }
}
while (1) {
  my $r = waitpid($pid, WNOHANG);
  if ($r == $pid) { $status = $?; last; }
  if ($r == -1) { exit 125; }
  if ($stop) { kill_group(); exit $sigexit; }
  if (getppid() != $parent) { kill_group(); exit 143; }
  if (time() >= $deadline) { kill_group(); exit 124; }
  sleep 0.02;
}
exit 125 if $status == -1;
if (($status & 127) != 0) { exit(128 + ($status & 127)); }
exit($status >> 8);
'

run_step() { # OUT TIMEOUT CMD...
  local out=$1 timeout=$2
  shift 2
  perl -e "$LIMIT_PERL" "$timeout" "$$" "$@" > "$out" 2>/dev/null &
  STEP_PID=$!
  wait "$STEP_PID"
  LIMIT_RC=$?
  if [ "${STOP_SIGNAL:-0}" = 1 ]; then
    wait "$STEP_PID" 2>/dev/null || true
  fi
  STEP_PID=""
}

handle_stop() {
  local at
  at=$(now_iso)
  state_update --arg at "$at" '
    (if (.reports.tokens.attemptAt != null and .reports.tokens.outcome == null)
     then .reports.tokens.outcome = "stopped" | .reports.tokens.problem = "refresh stopped before it finished" else . end)
    | (if (.reports.conversationSize.attemptAt != null and .reports.conversationSize.outcome == null)
       then .reports.conversationSize.outcome = "stopped" | .reports.conversationSize.problem = "refresh stopped before it finished" else . end)
    | .reports.mergeTimes.repositories |= map(if (.attemptAt != null and .outcome == null)
         then .outcome = "stopped" | .problem = "refresh stopped before it finished" else . end)
    | .refresh.finishedAt = $at | .refresh.outcome = "stopped"
  ' || true
  cleanup_work
  eval "exec ${FACTORY_REPORTS_LOCK_FD}>&-" 2>/dev/null || true
  exit 0
}

HISTORY_DEFS='
def fresh_ts($t; $secs; $now):
  if ($t|type) != "string" then false
  else (try ($t | fromdateiso8601) catch null) as $e
    | ($e != null) and ($e <= $now) and (($now - $e) < $secs)
  end;
def prune_base($cutoff):
  .factory = ([.factory[]? | select((.day|type) == "string" and .day >= $cutoff)] | unique_by(.day) | sort_by(.day))
  | .repositories = ([.repositories[]? | select((.day|type) == "string" and .day >= $cutoff)]
      | unique_by([.day, .repository]) | sort_by([.day, .repository, (.project // "")]));
def prune_history($cutoff):
  prune_base($cutoff)
  | .schemaVersion = 1
  | .note = "Values are the rolling window as of each UTC day, not that day\u0027s own total.";
def upsert_factory($day; $patch):
  ([.factory[]? | select(.day == $day)] | last // {day:$day}) as $old
  | .factory = (([.factory[]? | select(.day != $day)]) + [($old + $patch)]);
def upsert_repo($day; $project; $repository; $data):
  ([.repositories[]? | select(.day == $day and .repository == $repository)] | last // {day:$day, project:$project, repository:$repository}) as $old
  | .repositories = (([.repositories[]? | select((.day == $day and .repository == $repository)|not)]) + [($old + {project:$project, repository:$repository, mergeTimes:$data})]);
'

TOKENS_NORM_JQ='
def is_int: (type == "number") and (. == floor) and (. >= 0);
def is_num: type == "number";
def is_ts: (type == "string") and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
def tsum_ok: (type == "object") and (.fresh_input|is_num) and (.cache_write|is_num) and (.cache_read|is_num) and (.output|is_num) and (.total|is_num);
def tsum: {freshInput:.fresh_input, cacheWrite:.cache_write, cacheRead:.cache_read, output:.output, total:.total};
def avg_ok: tsum_ok;
def avg: tsum;
. as $u
| if ($u|type) != "object" then error("shape")
  elif ((($u.complete|type) == "boolean") | not) then error("shape")
  elif (($u.totals != null) and (($u.totals|tsum_ok)|not)) then error("shape")
  elif (($u.complete == false) and ($u.totals == null)) then error("no data")
  elif (($u.per_merged_pr != null) and (((($u.per_merged_pr|type) != "object")
        or (($u.per_merged_pr.all|avg_ok)|not)
        or (($u.per_merged_pr.merged|avg_ok)|not)
        or (($u.per_merged_pr.not_merged|avg_ok)|not)
        or (($u.per_merged_pr.coordination|avg_ok)|not)
        or (($u.per_merged_pr.unmatched|avg_ok)|not)))) then error("shape")
  elif (($u.rows|type) != "array") then error("shape")
  elif ([$u.rows[] | (type == "object")
        and ((.group|type) == "string")
        and ((.stage == null) or ((.stage|type) == "string"))
        and ((.model == null) or ((.model|type) == "string"))
        and (.fresh_input|is_num) and (.cache_write|is_num) and (.cache_read|is_num)
        and (.output|is_num) and (.total|is_num)] | all | not) then error("shape")
  else
    ($u.cost // null) as $c
    | (($c|type) == "object"
       and ($c.estimate == true)
       and (($c.prices.checked // "") | (type == "string" and length > 0))
       and (($c.totals.all|type) == "object")
       and (($c.totals.all.usd == null) or ($c.totals.all.usd|is_num))
       and ($c.totals.all.unpriced_tokens|is_int)
       and (($c.per_merged_pr == null)
            or (($c.per_merged_pr|type) == "object" and ($c.per_merged_pr.all|type) == "object"
                and (($c.per_merged_pr.all.usd == null) or ($c.per_merged_pr.all.usd|is_num))))) as $cost_ok
    | {
        calculatedAt:$calc,
        period:{days:$days, from:(if ($u.cutoff|is_ts) then $u.cutoff else $fallback_from end), to:$calc},
        data:{
          complete:$u.complete,
          totals:(if $u.totals == null then null else ($u.totals|tsum) end),
          perMergedPullRequest:(if $u.per_merged_pr == null then null else {
            all:($u.per_merged_pr.all|avg),
            merged:($u.per_merged_pr.merged|avg),
            notMerged:($u.per_merged_pr.not_merged|avg),
            coordination:($u.per_merged_pr.coordination|avg),
            unmatched:($u.per_merged_pr.unmatched|avg)
          } end),
          rows:[$u.rows[] | {group:.group, stage:.stage, model:.model,
                 freshInput:.fresh_input, cacheWrite:.cache_write, cacheRead:.cache_read,
                 output:.output, total:.total}],
          cost:(if $cost_ok then {
            state:"ok", label:"estimate at list price",
            totalUsd:($c.totals.all.usd // null),
            perMergedPullRequestUsd:(if $c.per_merged_pr == null then null else ($c.per_merged_pr.all.usd // null) end),
            unpricedTokens:($c.totals.all.unpriced_tokens // null),
            pricesCheckedAt:($c.prices.checked // null)
          } else {
            state:"unavailable", label:"not available",
            totalUsd:null, perMergedPullRequestUsd:null, unpricedTokens:null, pricesCheckedAt:null
          } end)
        }
      }
  end
'

CONV_NORM_JQ='
def is_int: (type == "number") and (. == floor) and (. >= 0);
def is_num: type == "number";
def row_ok: (type == "object")
  and ((.tokens == null) or (.tokens|is_num))
  and ((.over == null) or ((.over|type) == "boolean"))
  and ((.reason == null) or ((.reason|type) == "string"));
def source_ok: (type == "object")
  and ((.name == "opencode") or (.name == "claude"))
  and ((.status == "ok") or (.status == "missing") or (.status == "unreadable") or (.status == "partial"));
def summary($rows):
  ($rows | map(select((.reason // null) == null))) as $m
  | {
      measured: ($m | length),
      overLimit: ($m | map(select(.over == true)) | length),
      notMeasured: ($rows | map(select((.reason // null) != null)) | length),
      largest: (($m | map(.tokens) | map(select(. != null)) | max) // null)
    };
. as $c
| if ($c|type) != "object" then error("shape")
  elif (($c.complete|type) != "boolean") then error("shape")
  elif (($c.sources|type) != "array") then error("shape")
  elif ([$c.sources[] | source_ok] | all | not) then error("shape")
  elif (([$c.sources[] | select(.status == "ok" or .status == "partial")] | length) == 0)
       and (([$c.sources[] | select(.status == "unreadable")] | length) > 0) then error("no source")
  elif (((($c.limit|is_int) and ($c.limit > 0)) | not)) then error("shape")
  elif (($c.workers|type) != "array") or (($c.leads|type) != "array") then error("shape")
  elif ([$c.workers[], $c.leads[] | row_ok] | all | not) then error("shape")
  else
    {calculatedAt:$calc,
     period:{days:1, from:$fallback_from, to:$calc},
     data:{complete:$c.complete,
           sources:[$c.sources[] | {name:.name, status:.status}],
           limit:$c.limit, workers:summary($c.workers), leads:summary($c.leads)}}
  end
'

MERGE_NORM_JQ='
def is_int: (type == "number") and (. == floor) and (. >= 0);
def is_num: type == "number";
def is_ts: (type == "string") and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
def opt_num: (. == null) or (type == "number");
def opt_int: (. == null) or ((type == "number") and (. == floor) and (. >= 0));
. as $m
| if ($m|type) != "object" then error("shape")
  elif (($m.merged|is_int) | not) then error("shape")
  elif ((($m.truncated|type) == "boolean") | not) then error("shape")
  elif (([$m.updates_from_main, $m.ci_runs, $m.runner_queue_wait_seconds, $m.approvals,
          $m.open_to_merge_seconds, $m.approval_to_merge_seconds]
         | map(type == "object") | all) | not) then error("shape")
  elif (($m.updates_from_main.value|opt_num) | not) or (($m.updates_from_main.max|opt_num) | not) then error("shape")
  elif (($m.ci_runs.value|opt_num) | not) then error("shape")
  elif (($m.runner_queue_wait_seconds.mean|opt_num) | not) or (($m.runner_queue_wait_seconds.median|opt_num) | not) or (($m.runner_queue_wait_seconds.p90|opt_num) | not) then error("shape")
  elif (($m.approvals.kept|opt_int) | not) or (($m.approvals.cancelled|opt_int) | not) then error("shape")
  elif (($m.open_to_merge_seconds.median|opt_num) | not) or (($m.open_to_merge_seconds.p90|opt_num) | not) then error("shape")
  elif (($m.approval_to_merge_seconds.median|opt_num) | not) or (($m.approval_to_merge_seconds.p90|opt_num) | not) then error("shape")
  else
    {calculatedAt:$calc,
     period:{days:7, from:(if ($m.cutoff|is_ts) then $m.cutoff else $fallback_from end), to:$calc},
     data:{
       sampled:$m.merged,
       truncated:$m.truncated,
       updatesFromMain:{mean:($m.updates_from_main.value // null), max:($m.updates_from_main.max // null)},
       ciRuns:{mean:($m.ci_runs.value // null)},
       runnerQueueWaitSeconds:{mean:($m.runner_queue_wait_seconds.mean // null), median:($m.runner_queue_wait_seconds.median // null), slowestTenth:($m.runner_queue_wait_seconds.p90 // null)},
       approvals:{kept:($m.approvals.kept // null), cancelled:($m.approvals.cancelled // null)},
       openToMergeSeconds:{median:($m.open_to_merge_seconds.median // null), slowestTenth:($m.open_to_merge_seconds.p90 // null)},
       approvalToMergeSeconds:{median:($m.approval_to_merge_seconds.median // null), slowestTenth:($m.approval_to_merge_seconds.p90 // null)}
     }}
  end
'

report_due() { # KEY THRESHOLD
  local now
  now=$(date -u +%s)
  jq -r --arg key "$1" --argjson secs "$2" --argjson now "$now" "$DUE_JQ"'
    .reports[$key] as $r
    | if old($r.good.calculatedAt; $secs; $now) and old($r.attemptAt; $secs; $now) then true else false end
  ' "$STATE_FILE" 2>/dev/null
}
repo_due() { # SLUG
  local now
  now=$(date -u +%s)
  jq -r --arg slug "$1" --argjson now "$now" "$DUE_JQ"'
    ((.reports.mergeTimes.repositories // []) | map(select(type == "object" and .repository == $slug)) | first // null) as $row
    | if $row == null then true else old($row.attemptAt; 3600; $now) end
  ' "$STATE_FILE" 2>/dev/null
}

# Build the repository list from the policy, grouping projects that share a repository slug.
REPO_ROWS=""
SLUGS_JSON=""
PROJECTS_JSON=""
POLICY_OK=0
if [ -f "$POL" ] && [ -r "$POL" ]; then
  if jq -e 'type == "object" and (.repositories|type) == "object"' "$POL" >/dev/null 2>&1; then POLICY_OK=1; fi
fi
if [ "$POLICY_OK" = 1 ]; then
  REPO_ROWS=$(jq -r '
    . as $p
    | ($p.linear.excludedProjects // []) as $ex
    | $p.repositories | keys_unsorted[]
    | select(. as $name | ($ex | index($name)) == null)
    | . as $name | $p.repositories[$name] as $r
    | ($r.forge // "github") as $f
    | (if ($r.slug|type) == "string" and ($r.slug|length) > 0 then $r.slug
       elif $f == "gitlab" then (($r.project // "") | split("/") | last | ascii_downcase)
       else (($r.github // "") | split("/") | last | ascii_downcase) end) as $slug
    | (if $f == "gitlab" then "https://" + ($r.host // "gitlab.com") + "/" + ($r.project // "")
       else ($r.github // "") end) as $repo
    | [$slug, $name, $f, $repo] | @tsv
  ' "$POL" 2>/dev/null) || { REPO_ROWS=""; POLICY_OK=0; }
fi
if [ "$POLICY_OK" = 1 ]; then
  SLUGS_JSON=$(jq -c "$SLUGS_JQ" "$POL" 2>/dev/null) || { SLUGS_JSON=""; POLICY_OK=0; }
fi
if [ "$POLICY_OK" = 1 ]; then
  PROJECTS_JSON=$(jq -c "$PROJECTS_JQ" "$POL" 2>/dev/null) || { PROJECTS_JSON=""; POLICY_OK=0; }
fi
if [ "$POLICY_OK" = 1 ]; then
  state_update '.reports.mergeTimes.problem = null' || true
  if [ -n "$SLUGS_JSON" ]; then
    state_update --argjson slugs "$SLUGS_JSON" '.reports.mergeTimes.repositories |= map(select(.repository as $r | ($slugs | index($r)) != null))' || true
  fi
  if [ -n "$PROJECTS_JSON" ]; then
    state_update --argjson projects "$PROJECTS_JSON" '.reports.mergeTimes.repositories |= map(if (.repository|type) == "string" and ($projects[.repository]|type) == "string" then .project = $projects[.repository] else . end)' || true
  fi
else
  state_update '.reports.mergeTimes.problem = "policy could not be read"' || true
  ANY_PROBLEM=1
fi
set_calc_time() {
  CALC=$(now_iso)
  CALC_DAY=${CALC%%T*}
  CALC_EPOCH=$(iso_epoch "$CALC")
  CALC_CUTOFF=$(history_cutoff "$CALC_DAY")
  CALC_FROM_7=$(iso_from_epoch "$((CALC_EPOCH - 7 * 86400))")
  CALC_FROM_1=$(iso_from_epoch "$((CALC_EPOCH - 1 * 86400))")
}

# ---- tokens ----
DUE_CHECK_NOW=$(date -u +%s)
DUE_TOKENS=$(report_due tokens 600)
DUE_CONTEXT=$(report_due conversationSize 600)
if [ "$DUE_TOKENS" = "true" ]; then
  [ "$STOP_SIGNAL" = 1 ] && handle_stop
  ATTEMPT_AT=$(now_iso)
  state_update --arg at "$ATTEMPT_AT" '.reports.tokens.attemptAt = $at | .reports.tokens.outcome = null | .reports.tokens.problem = null' || true
  if [ ! -f "$DIR/usage.sh" ]; then
    state_update '.reports.tokens.outcome = "failed" | .reports.tokens.problem = "report script not installed"' || true
    ANY_PROBLEM=1
  else
    STEP_TIMEOUT=$(effective_timeout 1200)
    if [ "$STEP_TIMEOUT" = 0 ]; then
      state_update '.reports.tokens.outcome = "timeout" | .reports.tokens.problem = "report took too long"' || true
      ANY_PROBLEM=1; ANY_TIMEOUT=1
    else
      OUT="$WORKDIR/tokens.json"
      run_step "$OUT" "$STEP_TIMEOUT" bash "$DIR/usage.sh" --json --days 7
      [ "$STOP_SIGNAL" = 1 ] && handle_stop
      if [ "$LIMIT_RC" = 0 ]; then
        set_calc_time
        if jq -c --arg calc "$CALC" --argjson days 7 --arg fallback_from "$CALC_FROM_7" "$TOKENS_NORM_JQ" "$OUT" > "$WORKDIR/tokens.norm" 2>/dev/null && jq -e . "$WORKDIR/tokens.norm" >/dev/null 2>&1; then
          state_update --slurpfile norm "$WORKDIR/tokens.norm" '.reports.tokens.good = $norm[0] | .reports.tokens.outcome = "ok" | .reports.tokens.problem = null' || true
          history_update --arg day "$CALC_DAY" --arg cutoff "$CALC_CUTOFF" --slurpfile g "$WORKDIR/tokens.norm" "$HISTORY_DEFS"'
            upsert_factory($day; {
              tokens: ($g[0].data.totals // null),
              cost: {totalUsd: ($g[0].data.cost.totalUsd // null),
                     perMergedPullRequestUsd: ($g[0].data.cost.perMergedPullRequestUsd // null),
                     unpricedTokens: ($g[0].data.cost.unpricedTokens // null)}
            }) | prune_history($cutoff)
          ' || true
          ANY_SUCCESS=1
        else
          state_update '.reports.tokens.outcome = "failed" | .reports.tokens.problem = "report failed"' || true
          ANY_PROBLEM=1
        fi
      elif [ "$LIMIT_RC" = 124 ]; then
        state_update '.reports.tokens.outcome = "timeout" | .reports.tokens.problem = "report took too long"' || true
        ANY_PROBLEM=1; ANY_TIMEOUT=1
      else
        state_update '.reports.tokens.outcome = "failed" | .reports.tokens.problem = "report failed"' || true
        ANY_PROBLEM=1
      fi
    fi
  fi
fi

# ---- conversation size ----
if [ "$DUE_CONTEXT" = "true" ]; then
  [ "$STOP_SIGNAL" = 1 ] && handle_stop
  ATTEMPT_AT=$(now_iso)
  state_update --arg at "$ATTEMPT_AT" '.reports.conversationSize.attemptAt = $at | .reports.conversationSize.outcome = null | .reports.conversationSize.problem = null' || true
  if [ ! -f "$DIR/context-size.sh" ]; then
    state_update '.reports.conversationSize.outcome = "failed" | .reports.conversationSize.problem = "report script not installed"' || true
    ANY_PROBLEM=1
  else
    STEP_TIMEOUT=$(effective_timeout 1200)
    if [ "$STEP_TIMEOUT" = 0 ]; then
      state_update '.reports.conversationSize.outcome = "timeout" | .reports.conversationSize.problem = "report took too long"' || true
      ANY_PROBLEM=1; ANY_TIMEOUT=1
    else
      OUT="$WORKDIR/context.json"
      run_step "$OUT" "$STEP_TIMEOUT" bash "$DIR/context-size.sh" --json --days 1
      [ "$STOP_SIGNAL" = 1 ] && handle_stop
      if [ "$LIMIT_RC" = 0 ]; then
        set_calc_time
        if jq -c --arg calc "$CALC" --arg fallback_from "$CALC_FROM_1" "$CONV_NORM_JQ" "$OUT" > "$WORKDIR/context.norm" 2>/dev/null && jq -e . "$WORKDIR/context.norm" >/dev/null 2>&1; then
          state_update --slurpfile norm "$WORKDIR/context.norm" '.reports.conversationSize.good = $norm[0] | .reports.conversationSize.outcome = "ok" | .reports.conversationSize.problem = null' || true
          history_update --arg day "$CALC_DAY" --arg cutoff "$CALC_CUTOFF" --slurpfile g "$WORKDIR/context.norm" "$HISTORY_DEFS"'
            upsert_factory($day; {conversationSize: $g[0].data}) | prune_history($cutoff)
          ' || true
          ANY_SUCCESS=1
        else
          state_update '.reports.conversationSize.outcome = "failed" | .reports.conversationSize.problem = "report failed"' || true
          ANY_PROBLEM=1
        fi
      elif [ "$LIMIT_RC" = 124 ]; then
        state_update '.reports.conversationSize.outcome = "timeout" | .reports.conversationSize.problem = "report took too long"' || true
        ANY_PROBLEM=1; ANY_TIMEOUT=1
      else
        state_update '.reports.conversationSize.outcome = "failed" | .reports.conversationSize.problem = "report failed"' || true
        ANY_PROBLEM=1
      fi
    fi
  fi
fi

# ---- merge times, one repository at a time ----
SEEN_DONE=$'\n'
DUE_REPO_LIST=$'\n'
DUE_SORT=""
REPO_ORDER=0
REPO_DUE_NOW=$(date -u +%s)
while IFS=$'\t' read -r r_slug r_project r_forge r_repo; do
  [ -n "$r_slug" ] || continue
  case "$SEEN_DONE" in *$'\n'"$r_slug"$'\n'*) continue;; esac
  SEEN_DONE="${SEEN_DONE}${r_slug}"$'\n'
  DUE_REPO=$(repo_due "$r_slug")
  [ "$DUE_REPO" = "true" ] || continue
  DUE_REPO_LIST="${DUE_REPO_LIST}${r_slug}"$'\n'
  ATTEMPT_TS=$(jq -r --arg slug "$r_slug" '
    ((.reports.mergeTimes.repositories // []) | map(select(type == "object" and .repository == $slug)) | first // null) as $row
    | if $row == null then 0
      elif ($row.attemptAt|type) == "string" then (try ($row.attemptAt | fromdateiso8601) catch 0)
      else 0 end
  ' "$STATE_FILE" 2>/dev/null) || ATTEMPT_TS=0
  case "$ATTEMPT_TS" in ''|*[!0-9]*) ATTEMPT_TS=0;; esac
  REPO_ORDER=$((REPO_ORDER + 1))
  DUE_SORT="${DUE_SORT}${ATTEMPT_TS}"$'\t'"${REPO_ORDER}"$'\t'"${r_slug}"$'\t'"${r_project}"$'\t'"${r_forge}"$'\t'"${r_repo}"$'\n'
done <<EOF
$REPO_ROWS
EOF
DUE_ROWS=""
if [ -n "$DUE_SORT" ]; then
  TAB=$(printf '\t')
  DUE_ROWS=$(printf '%s' "$DUE_SORT" | sort -t "$TAB" -k1,1n -k2,2n | cut -f3-)
fi
while IFS=$'\t' read -r r_slug r_project r_forge r_repo; do
  [ -n "$r_slug" ] || continue
  [ "$STOP_SIGNAL" = 1 ] && handle_stop
  RATE_TIMEOUT=$(effective_timeout 30)
  if [ "$RATE_TIMEOUT" = 0 ]; then
    state_update --arg slug "$r_slug" --arg project "$r_project" '
      .reports.mergeTimes.repositories as $rows
      | if ([$rows[] | select(.repository == $slug)] | length) == 0 then
          .reports.mergeTimes.repositories = ($rows + [{project:$project, repository:$slug, attemptAt:null, outcome:"timeout", problem:"report took too long", good:null}])
        else
          .reports.mergeTimes.repositories = ($rows | map(if .repository == $slug then .project = $project | .outcome = "timeout" | .problem = "report took too long" else . end))
        end
    ' || true
    ANY_PROBLEM=1; ANY_TIMEOUT=1
    continue
  fi
  ATTEMPT_AT=$(now_iso)
  state_update --arg slug "$r_slug" --arg project "$r_project" --arg at "$ATTEMPT_AT" '
    .reports.mergeTimes.repositories as $rows
    | if ([$rows[] | select(.repository == $slug)] | length) == 0 then
        .reports.mergeTimes.repositories = ($rows + [{project:$project, repository:$slug, attemptAt:$at, outcome:null, problem:null, good:null}])
      else
        .reports.mergeTimes.repositories = ($rows | map(if .repository == $slug then .project = $project | .attemptAt = $at | .outcome = null | .problem = null else . end))
      end
  ' || true
  SKIP=0
  FORGE="$r_forge"
  export FORGE
  RATE_OUT="$WORKDIR/rate.txt"
  run_step "$RATE_OUT" "$RATE_TIMEOUT" bash "$DIR/reports-refresh.sh" rate-left "$r_forge" "$r_repo"
  [ "$STOP_SIGNAL" = 1 ] && handle_stop
  RRC=$LIMIT_RC
  RATE=""
  if [ -f "$RATE_OUT" ]; then RATE=$(tr -d '[:space:]' < "$RATE_OUT" 2>/dev/null) || RATE=""; fi
  if [ "$RRC" = "${FG_UNSUPPORTED:-5}" ]; then
    SKIP=0
  elif [ "$RRC" = 124 ]; then
    SKIP=1
    ANY_TIMEOUT=1
  elif [ "$r_forge" = "github" ]; then
    case "$RATE" in
      ''|*[!0-9]*) SKIP=1;;
      *) [ "$RATE" -ge $((GITHUB_RESERVE_CALLS + GITHUB_READ_BUDGET_CALLS)) ] || SKIP=1;;
    esac
  fi
  if [ "$SKIP" = 1 ]; then
    state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "skipped" | .problem = "GitHub limit is low" else . end)' || true
    ANY_PROBLEM=1
    continue
  fi
  if [ ! -f "$DIR/merge-metrics.sh" ]; then
    state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "failed" | .problem = "report script not installed" else . end)' || true
    ANY_PROBLEM=1
    continue
  fi
  STEP_TIMEOUT=$(effective_timeout 600)
  if [ "$STEP_TIMEOUT" = 0 ]; then
    state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "timeout" | .problem = "report took too long" else . end)' || true
    ANY_PROBLEM=1; ANY_TIMEOUT=1
    continue
  fi
  OUT="$WORKDIR/merge.json"
  run_step "$OUT" "$STEP_TIMEOUT" bash "$DIR/merge-metrics.sh" --project "$r_project" --days 7 --limit 20 --json
  [ "$STOP_SIGNAL" = 1 ] && handle_stop
  if [ "$LIMIT_RC" = 0 ]; then
    set_calc_time
    if jq -c --arg calc "$CALC" --arg fallback_from "$CALC_FROM_7" "$MERGE_NORM_JQ" "$OUT" > "$WORKDIR/merge.norm" 2>/dev/null && jq -e . "$WORKDIR/merge.norm" >/dev/null 2>&1; then
      state_update --arg slug "$r_slug" --arg project "$r_project" --slurpfile norm "$WORKDIR/merge.norm" '
        .reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .good = $norm[0] | .outcome = "ok" | .problem = null else . end)
      ' || true
      history_update --arg day "$CALC_DAY" --arg cutoff "$CALC_CUTOFF" --arg project "$r_project" --arg repository "$r_slug" --slurpfile g "$WORKDIR/merge.norm" "$HISTORY_DEFS"'
        upsert_repo($day; $project; $repository; $g[0].data) | prune_history($cutoff)
      ' || true
      ANY_SUCCESS=1
    else
      state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "failed" | .problem = "report failed" else . end)' || true
      ANY_PROBLEM=1
    fi
  elif [ "$LIMIT_RC" = 124 ]; then
    state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "timeout" | .problem = "report took too long" else . end)' || true
    ANY_PROBLEM=1; ANY_TIMEOUT=1
  else
    state_update --arg slug "$r_slug" --arg project "$r_project" '.reports.mergeTimes.repositories |= map(if .repository == $slug then .project = $project | .outcome = "failed" | .problem = "report failed" else . end)' || true
    ANY_PROBLEM=1
  fi
done <<EOF
$DUE_ROWS
EOF

# Fill today's history from stored results whose good calculatedAt is still fresh (not due) and not already recorded.
FILL_NOW=$(date -u +%s)
FILL_DAY=$(iso_from_epoch "$FILL_NOW" | cut -c1-10)
FILL_CUTOFF=$(history_cutoff "$FILL_DAY")
if [ "$DUE_TOKENS" != "true" ]; then
  HAS_TOK=$(jq -r --arg day "$FILL_DAY" '([.factory[]? | select(.day == $day)] | last // {}) | if (.tokens // null) == null then "no" else "yes" end' "$HISTORY_FILE" 2>/dev/null) || HAS_TOK=yes
  if [ "$HAS_TOK" = "no" ]; then
    history_update --arg day "$FILL_DAY" --arg cutoff "$FILL_CUTOFF" --argjson now "$DUE_CHECK_NOW" --slurpfile st "$STATE_FILE" "$HISTORY_DEFS"'
      ($st[0].reports.tokens.good) as $good
      | if ($good|type) == "object" and ($good.data|type) == "object" and fresh_ts($good.calculatedAt; 600; $now) then
          upsert_factory($day; {
            tokens: ($good.data.totals // null),
            cost: {totalUsd: ($good.data.cost.totalUsd // null),
                   perMergedPullRequestUsd: ($good.data.cost.perMergedPullRequestUsd // null),
                   unpricedTokens: ($good.data.cost.unpricedTokens // null)}
          }) | prune_history($cutoff)
        else . end
    ' || true
  fi
fi
if [ "$DUE_CONTEXT" != "true" ]; then
  HAS_CONV=$(jq -r --arg day "$FILL_DAY" '([.factory[]? | select(.day == $day)] | last // {}) | if (.conversationSize // null) == null then "no" else "yes" end' "$HISTORY_FILE" 2>/dev/null) || HAS_CONV=yes
  if [ "$HAS_CONV" = "no" ]; then
    history_update --arg day "$FILL_DAY" --arg cutoff "$FILL_CUTOFF" --argjson now "$DUE_CHECK_NOW" --slurpfile st "$STATE_FILE" "$HISTORY_DEFS"'
      ($st[0].reports.conversationSize.good) as $good
      | if ($good|type) == "object" and ($good.data|type) == "object" and fresh_ts($good.calculatedAt; 600; $now) then
          upsert_factory($day; {conversationSize: $good.data}) | prune_history($cutoff)
        else . end
    ' || true
  fi
fi
SEEN_FILL=$'\n'
while IFS=$'\t' read -r r_slug r_project r_forge r_repo; do
  [ -n "$r_slug" ] || continue
  case "$SEEN_FILL" in *$'\n'"$r_slug"$'\n'*) continue;; esac
  SEEN_FILL="${SEEN_FILL}${r_slug}"$'\n'
  case "$DUE_REPO_LIST" in *$'\n'"$r_slug"$'\n'*) continue;; esac
  HAS_REPO=$(jq -r --arg day "$FILL_DAY" --arg slug "$r_slug" '
    ([.repositories[]? | select(.day == $day and .repository == $slug)] | last // {}) | if (.mergeTimes // null) == null then "no" else "yes" end
  ' "$HISTORY_FILE" 2>/dev/null) || HAS_REPO=yes
  if [ "$HAS_REPO" = "no" ]; then
    history_update --arg day "$FILL_DAY" --arg cutoff "$FILL_CUTOFF" --argjson now "$REPO_DUE_NOW" --arg project "$r_project" --arg repository "$r_slug" --slurpfile st "$STATE_FILE" --arg slug "$r_slug" "$HISTORY_DEFS"'
      ((($st[0].reports.mergeTimes.repositories // []) | map(select(type == "object" and .repository == $slug)) | first) // null) as $row
      | if $row != null and ($row.good|type) == "object" and ($row.good.data|type) == "object" and fresh_ts($row.good.calculatedAt; 3600; $now) then
          upsert_repo($day; $project; $repository; $row.good.data) | prune_history($cutoff)
        else . end
    ' || true
  fi
done <<EOF
$REPO_ROWS
EOF

FINISHED_AT=$(now_iso)
if [ "$ANY_TIMEOUT" = 1 ]; then
  OUTCOME="timeout"
elif [ "$ANY_PROBLEM" = 0 ]; then
  OUTCOME="ok"
elif [ "$ANY_SUCCESS" = 1 ]; then
  OUTCOME="partial"
else
  OUTCOME="failed"
fi
state_update --arg at "$FINISHED_AT" --arg outcome "$OUTCOME" '.refresh.finishedAt = $at | .refresh.outcome = $outcome' || true
cleanup_work
eval "exec ${FACTORY_REPORTS_LOCK_FD}>&-" 2>/dev/null || true
exit 0
