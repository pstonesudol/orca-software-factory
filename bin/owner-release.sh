#!/bin/bash
# owner-release.sh list --json [--sf DIR]
# owner-release.sh release KEY --json [--sf DIR]
# Lists the owner's unreleased tickets in every configured project, or releases one ticket
# by adding agent-ready, removing the plan approval label and moving it to the first eligible
# state when needed. The answer is one JSON object on stdout; free text goes to stderr.
# See docs/OWNER-RELEASE-JSON.md.
# Exit codes: 0 success, 2 bad arguments, 3 unreadable policy, projects or claim,
# 4 refused or update-running, 6 Linear unreadable, local error or nothing changed,
# 7 partly done or unconfirmed, 129, 130, 143 interrupted by HUP, INT or TERM.
# shellcheck disable=SC2034 # read by bin/lib.sh when sourced
FACTORY_DEFER_PROJECT=1
export FACTORY_DEFER_PROJECT
exec 3>&1 4>&2
if [ "${FACTORY_STATUS_EXTRA_PATH+set}" = "set" ]; then
  [ -z "$FACTORY_STATUS_EXTRA_PATH" ] || export PATH="$PATH:$FACTORY_STATUS_EXTRA_PATH"
else
  export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin"
fi

CMD=""
KEY=""
SF_ARG=""
JSON_COUNT=0
BAD_ARGS=0
HAVE_SF=0
TICKET_OUT=""
RELEASE_ENABLED_JSON=false
WRITE_STARTED=0
WORK=""
ORCA_TIMEOUT=15
LIST_DEADLINE=60
LIST_DEADLINE_VAR=""
DEADLINE_END=0

usage() {
  cat >&2 <<'EOF'
Usage:
  owner-release.sh list --json [--sf DIR]
  owner-release.sh release KEY --json [--sf DIR]
EOF
}

emit_list() { # EXIT OK CODE MESSAGE RELEASE_ENABLED BLOCKERS_COMPLETE FAILED_JSON TICKETS_JSON
  trap '' TERM INT HUP
  local ec=$1 ok=$2 code=$3 msg=$4 rel=${5:-false} bc=${6:-false} failed=${7:-[]} tickets=${8:-null} now
  now=$(date -u +%FT%TZ)
  if ! printf '%s\n%s\n' "$failed" "$tickets" | jq -sc --arg code "$code" --arg msg "$msg" --arg now "$now" \
    --argjson ok "$ok" --argjson rel "$rel" --argjson bc "$bc" '
    .[0] as $failed | .[1] as $tickets
    | {schemaVersion:1,ok:$ok,code:$code,message:$msg,generatedAt:$now,
       releaseEnabled:$rel,blockersComplete:$bc,failedProjects:$failed,tickets:$tickets}
  ' >&3; then
    printf '{"schemaVersion":1,"ok":false,"code":"local-error","message":"The answer could not be encoded.","generatedAt":"%s","releaseEnabled":%s,"blockersComplete":false,"failedProjects":[],"tickets":null}\n' "$now" "$rel" >&3
    printf '%s\n' "The answer could not be encoded." >&4
    exit 6
  fi
  printf '%s\n' "$msg" >&4
  exit "$ec"
}

emit_release() { # EXIT OK CHANGED CODE MESSAGE PROJECT STATE_STEP PLAN_STEP AGENT_STEP REMAINING_JSON
  trap '' TERM INT HUP
  local ec=$1 ok=$2 changed=$3 code=$4 msg=$5 project=${6:-}
  local sstep=${7:-not-tried} pstep=${8:-not-tried} astep=${9:-not-tried} remaining=${10:-[]}
  jq -nc --arg code "$code" --arg msg "$msg" --arg ticket "$TICKET_OUT" \
    --arg project "$project" --argjson ok "$ok" --argjson changed "$changed" \
    --arg sstep "$sstep" --arg pstep "$pstep" --arg astep "$astep" \
    --argjson remaining "$remaining" '
    {schemaVersion:1,ok:$ok,changed:$changed,code:$code,message:$msg,
     ticket:(if $ticket == "" then null else $ticket end),
     project:(if $project == "" then null else $project end),
     steps:{state:$sstep,planApproval:$pstep,agentReady:$astep},
     remainingExcludedLabels:$remaining}
  ' >&3
  printf '%s\n' "$msg" >&4
  exit "$ec"
}

bad_arguments() { # MESSAGE
  local msg=${1:-"Invalid arguments."}
  if [ "$CMD" = release ]; then
    emit_release 2 false false bad-arguments "$msg" "" not-tried not-tried not-tried '[]'
  fi
  emit_list 2 false bad-arguments "$msg" false false '[]' null
}

while [ $# -gt 0 ]; do
  case "$1" in
    list)
      if [ -z "$CMD" ]; then CMD=list; else BAD_ARGS=1; fi
      shift;;
    release)
      if [ -z "$CMD" ]; then CMD=release; else BAD_ARGS=1; fi
      shift;;
    --json)
      JSON_COUNT=$((JSON_COUNT+1)); shift;;
    --sf)
      if [ "$HAVE_SF" = 1 ] || [ $# -lt 2 ]; then BAD_ARGS=1; else SF_ARG=$2; HAVE_SF=1; fi
      shift; [ $# -gt 0 ] && shift;;
    -h|--help)
      usage; exit 0;;
    -*)
      BAD_ARGS=1; shift;;
    *)
      if [ "$CMD" = release ] && [ -z "$KEY" ]; then
        KEY=$1
      else
        BAD_ARGS=1
      fi
      shift;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "owner-release.sh: jq is not installed" >&2; exit 1; }
if [ "$JSON_COUNT" = 0 ]; then
  bad_arguments "Pass --json once."
fi
if [ "$JSON_COUNT" -gt 1 ]; then
  bad_arguments "Pass --json once."
fi
if [ -z "$CMD" ]; then
  bad_arguments "The command must be list or release."
fi
if [ "$BAD_ARGS" = 1 ]; then
  bad_arguments "Unknown, repeated or malformed argument."
fi
if [ "$HAVE_SF" = 1 ] && [ -z "$SF_ARG" ]; then
  bad_arguments "--sf needs a directory."
fi
if [ "$CMD" = release ]; then
  if [ -z "$KEY" ]; then
    bad_arguments "KEY is required."
  fi
  if [[ ! "$KEY" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
    bad_arguments "KEY must look like ABC-123."
  fi
fi

TICKET_OUT=""
if [ "$CMD" = release ]; then TICKET_OUT="$KEY"; fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/ofs-owner-release.XXXXXX" 2>/dev/null) || {
  echo "owner-release.sh: cannot create a temporary directory" >&2
  exit 1
}

cleanup() {
  trap '' TERM INT HUP
  if declare -F _factory_running_cleanup >/dev/null 2>&1; then _factory_running_cleanup; fi
  if [ -n "${WORK:-}" ] && [ -d "$WORK" ]; then rm -rf "$WORK"; fi
}
trap cleanup EXIT

signal_exit() { # SIGNAL CODE
  local sig=$1 ec=$2
  if [ "${WRITE_STARTED:-0}" = 1 ]; then return 0; fi
  trap '' TERM INT HUP
  if declare -F _factory_running_cleanup >/dev/null 2>&1; then _factory_running_cleanup; fi
  if [ "$CMD" = release ]; then
    emit_release "$ec" false false interrupted "The command was stopped by SIG$sig before anything was changed." "" not-tried not-tried not-tried '[]'
  fi
  emit_list "$ec" false interrupted "The command was stopped by SIG$sig before it finished." "${RELEASE_ENABLED_JSON:-false}" false '[]' null
}
trap 'signal_exit TERM 143' TERM
trap 'signal_exit INT 130' INT
trap 'signal_exit HUP 129' HUP

# Keep this variable list in step with agent_session_detected in bin/owner-approve.sh.
agent_session_detected() {
  local v val
  for v in CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE CLAUDE_CODE_IS_COWORK \
    OPENCODE_SESSION_ID OPENCODE_BIN_PATH OPENCODE AGENT AI_AGENT \
    CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID \
    ORCA_SESSION_ID ORCA_AGENT_SESSION_ID ORCA_TASK_ID ORCA_DISPATCH_ID ORCA_WORKER \
    FACTORY_WORKER CI GITHUB_ACTIONS; do
    eval "val=\${$v:-}"
    [ -n "$val" ] && return 0
  done
  return 1
}

if [ "$CMD" = release ] && agent_session_detected; then
  emit_release 4 false false agent-session "This command refuses to run from an agent session." "" not-tried not-tried not-tried '[]'
fi

if [ -n "$SF_ARG" ]; then
  FACTORY_SF="$SF_ARG"
  export FACTORY_SF
fi
# Record this running script for installs and check the replacement marker once. Children must never
# inherit record-only: they need their own normal marker check and record. Keep this variable unexported
# even when the parent environment exported it.
FACTORY_RUNNING_RECORD=record-only
export -n FACTORY_RUNNING_RECORD 2>/dev/null || true
if [ "$CMD" = list ]; then
  FACTORY_READONLY=1
  export FACTORY_READONLY
fi
HERE=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
# shellcheck source=bin/lib.sh
. "$HERE/lib.sh"
# shellcheck source=bin/blockers.sh
. "$HERE/blockers.sh"
# shellcheck source=bin/projects.sh
. "$HERE/projects.sh"

if [ "${_FACTORY_UPDATE_RUNNING:-0}" = 1 ]; then
  if [ "$CMD" = release ]; then
    emit_release 4 false false update-running "An update is running. Try again in a minute." "" not-tried not-tried not-tried '[]'
  fi
  emit_list 4 false update-running "An update is running. Try again in a minute." false false '[]' null
fi

ORCA_TIMEOUT="${OWNER_RELEASE_ORCA_TIMEOUT:-${FACTORY_OWNER_RELEASE_TIMEOUT:-${OWNER_RELEASE_TIMEOUT:-15}}}"
case "$ORCA_TIMEOUT" in ''|*[!0-9]*) ORCA_TIMEOUT=15;; esac
[ "$ORCA_TIMEOUT" -gt 0 ] 2>/dev/null || ORCA_TIMEOUT=15
LIST_DEADLINE="${OWNER_RELEASE_DEADLINE:-${FACTORY_OWNER_RELEASE_DEADLINE:-${OWNER_RELEASE_LIST_DEADLINE:-60}}}"
case "$LIST_DEADLINE" in ''|*[!0-9]*) LIST_DEADLINE=60;; esac
[ "$LIST_DEADLINE" -gt 0 ] 2>/dev/null || LIST_DEADLINE=60

policy_readable() {
  [ -f "$POL" ] && [ -r "$POL" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  jq -e 'type == "object"' "$POL" >/dev/null 2>&1
}

release_enabled() {
  jq -e 'if (.dashboard | type) == "object" then
      if (.dashboard.actions | type) == "object" then (.dashboard.actions.release == true) else false end
    else false end' "$POL" >/dev/null 2>&1
}

emit_policy_unreadable() {
  if [ "$CMD" = release ]; then
    emit_release 3 false false policy-unreadable "The policy file cannot be read or linear.eligibleStates is missing or not a list." "" not-tried not-tried not-tried '[]'
  fi
  emit_list 3 false policy-unreadable "The policy file cannot be read or linear.eligibleStates is missing or not a list." false false '[]' null
}

emit_projects_unreadable() {
  if [ "$CMD" = release ]; then
    emit_release 3 false false projects-unreadable "The configured projects cannot be read." "" not-tried not-tried not-tried '[]'
  fi
  emit_list 3 false projects-unreadable "The configured projects cannot be read." "${RELEASE_ENABLED_JSON:-false}" false '[]' null
}

policy_readable || emit_policy_unreadable
jq -e '.linear.eligibleStates | type == "array" and length > 0 and all(.[]; type == "string" and length > 0)' "$POL" >/dev/null 2>&1 || emit_policy_unreadable
if release_enabled; then RELEASE_ENABLED_JSON=true; else RELEASE_ENABLED_JSON=false; fi

projects_readable() {
  local reg="$SF/state/projects.json" receipt idea
  if [ -e "$reg" ]; then
    [ -f "$reg" ] && [ -r "$reg" ] || return 1
    jq -e 'type == "array"' "$reg" >/dev/null 2>&1 || return 1
    while IFS= read -r idea; do
      [ -n "$idea" ] || continue
      receipt="$SF/state/ideas/$idea.project.json"
      if [ -e "$receipt" ]; then
        [ -f "$receipt" ] && [ -r "$receipt" ] || return 1
        jq -e . "$receipt" >/dev/null 2>&1 || return 1
      fi
    done < <(jq -r '.[] | objects | .idea | strings' "$reg" 2>/dev/null)
  fi
  return 0
}
projects_readable || emit_projects_unreadable

PROJECTS=""
PROJECTS=$(projects 2>/dev/null) || emit_projects_unreadable
: > "$WORK/projects.txt"
if [ -n "$PROJECTS" ]; then printf '%s\n' "$PROJECTS" > "$WORK/projects.txt"; fi

jq -r '.linear.eligibleStates[]' "$POL" > "$WORK/eligible.txt"
ELIGIBLE_FIRST=$(sed -n '1p' "$WORK/eligible.txt")
IDEA_LABEL=$(jq -r '.ideas.labels.idea // "idea"' "$POL" 2>/dev/null)
SPEC_READY_LABEL=$(jq -r '.ideas.labels.specReady // "spec-ready"' "$POL" 2>/dev/null)
PLAN_LABEL=$(jq -r '.ideas.labels.childPlanLabel // "plan-approval-required"' "$POL" 2>/dev/null)

team_for_project() { # PROJECT
  local proj=$1 key
  key=$(FACTORY_PROJECT="$proj" repository_key 2>/dev/null) || key=""
  if [ -n "$key" ]; then
    jq -r --arg p "$key" '(.repositories[$p].team // .linear.teams[0]) // empty' "$POL" 2>/dev/null
  else
    jq -r '.linear.teams[0] // empty' "$POL" 2>/dev/null
  fi
}

orca_call_t() { # TIMEOUT OUT COMMAND...
  local tmo=$1 out=$2; shift 2
  local marker="${out}.timeout" pid wpid rc
  rm -f "$marker"
  "$@" >"$out" 2>"${out}.err" &
  pid=$!
  (
    sleep "$tmo"
    : > "$marker"
    pkill -P "$pid" >/dev/null 2>&1 || true
    kill -TERM "$pid" >/dev/null 2>&1 || true
    sleep 0.2
    kill -KILL "$pid" >/dev/null 2>&1 || true
  ) >/dev/null 2>&1 &
  wpid=$!
  wait "$pid" 2>/dev/null
  rc=$?
  local wchild
  wchild=$(pgrep -P "$wpid" 2>/dev/null | head -n 1) || wchild=""
  kill -KILL "$wpid" >/dev/null 2>&1 || true
  if [ -n "$wchild" ]; then kill -KILL "$wchild" >/dev/null 2>&1 || true; fi
  wait "$wpid" 2>/dev/null || true
  if [ -f "$marker" ]; then rc=124; fi
  return "$rc"
}

orca_call() { # OUT COMMAND...
  local out=$1; shift
  orca_call_t "$ORCA_TIMEOUT" "$out" "$@"
}

fetch_project_issues() { # TEAM PROJECT OUT
  local team=$1 project=$2 out=$3
  local pages=0 cursor="" seen="$WORK/seen-cursors.$$.$RANDOM" pagefile page_ndjson meta hasmore nextcursor rc nlines
  : > "$out"
  : > "$seen"
  FETCH_COUNT=0
  while :; do
    pages=$((pages + 1))
    if [ "$pages" -gt 100 ]; then rm -f "$seen"; return 1; fi
    pagefile="$WORK/list-page.$$.$RANDOM"
    page_ndjson="$WORK/list-page.ndjson.$$.$RANDOM"
    if [ -n "$cursor" ]; then
      orca_call "$pagefile" orca linear list-issues --team "$team" --project "$project" --assignee me --state open --json --cursor "$cursor"; rc=$?
    else
      orca_call "$pagefile" orca linear list-issues --team "$team" --project "$project" --assignee me --state open --json; rc=$?
    fi
    if [ "$rc" != 0 ] || [ ! -s "$pagefile" ]; then rm -f "$pagefile" "$page_ndjson" "$seen"; return 1; fi
    if ! meta=$(jq -ce '
      def bad: error("page");
      def bad_we: if . == null then false elif type == "array" then length > 0 else true end;
      if type != "object" or .ok != true then bad
      elif ((.result | type) != "object") then bad
      elif ((.result.issues | type) != "array") then bad
      elif ((.result.meta | type) != "object") then bad
      elif ((.result.meta.hasMore | type) != "boolean") then bad
      elif (.result.meta.partial == true) or (.result.partial == true) or (.partial == true) then bad
      elif (.result.meta.workspaceErrors | bad_we) or (.result.workspaceErrors | bad_we) or (.workspaceErrors | bad_we) then bad
      else
        ((.result.meta.truncated == true) or (.result.truncated == true) or (.truncated == true)) as $tr
        | (.result.meta.hasMore) as $hm
        | (.result.meta.nextCursor // null) as $nc
        | if ($tr) and (($hm != true) or (($nc | type) != "string") or (($nc | length) == 0)) then bad
          elif ($hm == true) and (($nc | type) != "string" or ($nc | length) == 0 or ($nc | test("[[:cntrl:]]"))) then bad
          else {hasMore: $hm, nextCursor: (if ($nc | type) == "string" then $nc else null end)}
          end
      end
    ' "$pagefile" 2>/dev/null); then rm -f "$pagefile" "$page_ndjson" "$seen"; return 1; fi
    hasmore=$(printf '%s' "$meta" | jq -r '.hasMore')
    nextcursor=$(printf '%s' "$meta" | jq -r '.nextCursor // ""')
    if ! jq -c '
      def label_name:
        if type == "string" and length > 0 then .
        elif type == "object" and ((.name | type) == "string") and ((.name | length) > 0) then .name
        else error("label") end;
      def clean_title:
        if type == "string" then (gsub("[[:cntrl:]]+"; " ") | .[0:200]) as $t | if ($t | length) == 0 then null else $t end
        else null end;
      def clean_url:
        if type == "string" and test("^https://linear\\.app/[A-Za-z0-9._~%/-]+$") then . else null end;
      .result.issues[]
      | if type != "object" then error("issue")
        elif ((.identifier | type) != "string") or ((.identifier | test("^[A-Z][A-Z0-9]*-[0-9]+$")) | not) then error("key")
        elif (has("labels") | not) then error("labels")
        else
          (if (.labels | type) == "array" then .labels
           elif (.labels | type) == "object" and ((.labels.nodes? // null) | type) == "array" then .labels.nodes
           else error("labels") end) as $rawlabels
          | ($rawlabels | map(label_name) | unique) as $labels
          | (.state) as $st
          | if ($st | type) != "object" or (($st.name | type) != "string") or (($st.name | length) == 0)
               or (($st.type | type) != "string") or (($st.type | length) == 0) then error("state")
            else
              {key: .identifier,
               title: (.title | clean_title),
               url: (.url | clean_url),
               stateName: ($st.name | gsub("[[:cntrl:]]+"; " ")),
               stateType: ($st.type | ascii_downcase),
               labels: $labels}
            end
        end
    ' "$pagefile" > "$page_ndjson" 2>/dev/null; then rm -f "$pagefile" "$page_ndjson" "$seen"; return 1; fi
    nlines=$(wc -l < "$page_ndjson" | tr -d ' ')
    if ! cat "$page_ndjson" >> "$out"; then rm -f "$pagefile" "$page_ndjson" "$seen"; return 1; fi
    FETCH_COUNT=$((FETCH_COUNT + nlines))
    rm -f "$pagefile" "$page_ndjson"
    if [ "$hasmore" = true ]; then
      if [ -z "$nextcursor" ] || grep -Fxq -- "$nextcursor" "$seen"; then rm -f "$seen"; return 1; fi
      printf '%s\n' "$nextcursor" >> "$seen"
      cursor=$nextcursor
    else
      break
    fi
  done
  rm -f "$seen"
  return 0
}

fetch_project_list() { # OUT_FILE
  local out=$1 pages=0 cursor="" seen="$WORK/seen-proj-cursors.$$.$RANDOM" pagefile namesfile meta hasmore nextcursor rc
  : > "$out"
  : > "$seen"
  while :; do
    pages=$((pages + 1))
    if [ "$pages" -gt 100 ]; then rm -f "$seen"; return 1; fi
    pagefile="$WORK/project-page.$$.$RANDOM"
    namesfile="$WORK/project-names.$$.$RANDOM"
    if [ -n "$cursor" ]; then
      orca_call "$pagefile" orca linear project list --json --cursor "$cursor"; rc=$?
    else
      orca_call "$pagefile" orca linear project list --json; rc=$?
    fi
    if [ "$rc" != 0 ] || [ ! -s "$pagefile" ]; then rm -f "$pagefile" "$namesfile" "$seen"; return 1; fi
    if ! meta=$(jq -ce '
      def bad: error("page");
      def bad_we: if . == null then false elif type == "array" then length > 0 else true end;
      if type != "object" or .ok != true then bad
      elif ((.result | type) != "object") then bad
      elif ((.result.projects | type) != "array") then bad
      elif ((.result.meta | type) != "object") then bad
      elif ((.result.meta.hasMore | type) != "boolean") then bad
      elif (.result.meta.partial == true) or (.result.partial == true) or (.partial == true) then bad
      elif (.result.meta.workspaceErrors | bad_we) or (.result.workspaceErrors | bad_we) or (.workspaceErrors | bad_we) then bad
      else
        ((.result.meta.truncated == true) or (.result.truncated == true) or (.truncated == true)) as $tr
        | (.result.meta.hasMore) as $hm
        | (.result.meta.nextCursor // null) as $nc
        | if ($tr) and (($hm != true) or (($nc | type) != "string") or (($nc | length) == 0)) then bad
          elif ($hm == true) and (($nc | type) != "string" or ($nc | length) == 0 or ($nc | test("[[:cntrl:]]"))) then bad
          else {hasMore: $hm, nextCursor: (if ($nc | type) == "string" then $nc else null end)}
          end
      end
    ' "$pagefile" 2>/dev/null); then rm -f "$pagefile" "$namesfile" "$seen"; return 1; fi
    hasmore=$(printf '%s' "$meta" | jq -r '.hasMore')
    nextcursor=$(printf '%s' "$meta" | jq -r '.nextCursor // ""')
    if ! jq -r '
      def proj_name:
        if type == "string" and length > 0 then .
        elif type == "object" and ((.name | type) == "string") and ((.name | length) > 0) then .name
        else error("project") end;
      .result.projects[] | proj_name | gsub("[[:cntrl:]]+"; " ")
    ' "$pagefile" > "$namesfile" 2>/dev/null; then rm -f "$pagefile" "$namesfile" "$seen"; return 1; fi
    cat "$namesfile" >> "$out"
    rm -f "$pagefile" "$namesfile"
    if [ "$hasmore" = true ]; then
      if [ -z "$nextcursor" ] || grep -Fxq -- "$nextcursor" "$seen"; then rm -f "$seen"; return 1; fi
      printf '%s\n' "$nextcursor" >> "$seen"
      cursor=$nextcursor
    else
      break
    fi
  done
  rm -f "$seen"
  return 0
}

label_present() { # FILE LABEL
  jq -e --arg l "$2" '.labels | index($l) != null' "$1" >/dev/null 2>&1
}

is_eligible_state() { # STATE
  grep -Fxq -- "$1" "$WORK/eligible.txt"
}

is_finished_ticket() { # FILE
  jq -e '
    (.stateType == "completed" or .stateType == "canceled" or .stateType == "cancelled" or .stateType == "duplicate")
    or ((.stateName | ascii_downcase) == "done" or (.stateName | ascii_downcase) == "canceled"
        or (.stateName | ascii_downcase) == "cancelled" or (.stateName | ascii_downcase) == "duplicate")
  ' "$1" >/dev/null 2>&1
}

remaining_excluded() { # FILE
  jq -c --slurpfile pol "$POL" '
    .labels as $labels
    | ($pol[0].linear.excludedLabels // [])
    | if type != "array" then [] else . end
    | [ .[] | select(type == "string") | select(. as $l | $labels | index($l) != null) ]
    | unique
  ' "$1" 2>/dev/null || printf '[]'
}

claim_path_for() { # PROJECT KEY
  local proj=$1 key=$2
  (
    FACTORY_PROJECT="$proj"
    export FACTORY_PROJECT
    sf_load_project >/dev/null 2>&1 || exit 1
    claim_dir "$key"
  ) 2>/dev/null
}

claim_state_check() { # PROJECT KEY -> 0 none/inactive, 1 active, 2 unreadable
  local proj=$1 key=$2 dir file stage
  dir=$(claim_path_for "$proj" "$key") || return 2
  file="$dir/state.json"
  if [ ! -e "$file" ]; then return 0; fi
  [ -f "$file" ] && [ -r "$file" ] || return 2
  jq -e 'type == "object" and (.stage | type) == "string"' "$file" >/dev/null 2>&1 || return 2
  stage=$(jq -r '.stage' "$file" 2>/dev/null) || return 2
  case "$stage" in
    released|done) return 0;;
    *) return 1;;
  esac
}

claim_questions_json() { # PROJECT KEY
  local proj=$1 key=$2 dir file out
  dir=$(claim_path_for "$proj" "$key") || { printf '{"questions":[],"note":"Read the ticket in Linear."}\n'; return 0; }
  file="$dir/state.json"
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    printf '{"questions":[],"note":"Read the ticket in Linear."}\n'
    return 0
  fi
  if out=$(jq -ce '
    def clean_q: if type == "string" then (gsub("[[:cntrl:]]+"; " ") | .[0:500]) else error("q") end;
    if type != "object" then error("claim")
    elif (.heldOutcome // "") == "released" then {questions:[], note:"Read the ticket in Linear."}
    elif ((.heldQuestions | type) != "array") or ((.heldQuestions | length) == 0) then {questions:[], note:"Read the ticket in Linear."}
    else {questions: (.heldQuestions | map(clean_q)), note: null}
    end
  ' "$file" 2>/dev/null); then
    printf '%s\n' "$out"
  else
    printf '{"questions":[],"note":"Read the ticket in Linear."}\n'
  fi
}

list_local_error() {
  emit_list 6 false local-error "The ticket list could not be assembled because a local step failed." "$RELEASE_ENABLED_JSON" false '[]' null
}

run_list() {
  local p team tmp key line failed_json failed_names tickets_json blockers_json
  local blockers_complete=1 deadline total idx now remaining call_timeout
  local rc rel_status rel_state rel_output bkey bstate btype ticket_ok rows bjson qjson proj needs
  local rel_rows lookup state_line cache_line
  local -a batch_keys pids
  : > "$WORK/raw.ndjson"
  : > "$WORK/failed.txt"
  : > "$WORK/empty.txt"
  : > "$WORK/seen_keys.txt"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    team=$(team_for_project "$p")
    if [ -z "$team" ]; then
      printf '%s\n' "$p" >> "$WORK/failed.txt" || list_local_error
      continue
    fi
    tmp="$WORK/project-$RANDOM.ndjson"
    if ! fetch_project_issues "$team" "$p" "$tmp"; then
      printf '%s\n' "$p" >> "$WORK/failed.txt" || list_local_error
      continue
    fi
    if [ "$FETCH_COUNT" = 0 ]; then printf '%s\n' "$p" >> "$WORK/empty.txt" || list_local_error; fi
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      if ! key=$(printf '%s' "$line" | jq -r '.key' 2>/dev/null) || [ -z "$key" ]; then list_local_error; fi
      if grep -Fxq -- "$key" "$WORK/seen_keys.txt"; then continue; fi
      printf '%s\n' "$key" >> "$WORK/seen_keys.txt" || list_local_error
      if ! printf '%s' "$line" | jq -c --arg p "$p" '. + {project: $p}' >> "$WORK/raw.ndjson" 2>/dev/null; then list_local_error; fi
    done < "$tmp"
    rm -f "$tmp"
  done <<< "$PROJECTS"

  if [ -s "$WORK/empty.txt" ]; then
    if fetch_project_list "$WORK/project-names.txt"; then
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        if ! grep -Fxq -- "$p" "$WORK/project-names.txt"; then printf '%s\n' "$p" >> "$WORK/failed.txt" || list_local_error; fi
      done < "$WORK/empty.txt"
    else
      cat "$WORK/empty.txt" >> "$WORK/failed.txt" || list_local_error
    fi
  fi

  if [ -s "$WORK/failed.txt" ]; then
    if ! failed_json=$(jq -R -s 'split("\n") | map(select(length > 0)) | unique' "$WORK/failed.txt" 2>/dev/null); then list_local_error; fi
    if ! failed_names=$(printf '%s' "$failed_json" | jq -r 'join(", ")' 2>/dev/null); then list_local_error; fi
    emit_list 6 false linear-unreadable "The Linear ticket list could not be read for: $failed_names." "$RELEASE_ENABLED_JSON" false "$failed_json" null
  fi

  if ! jq -c --arg agent "agent-ready" --arg idea "$IDEA_LABEL" --arg sr "$SPEC_READY_LABEL" '
    def finished:
      (.stateType == "completed" or .stateType == "canceled" or .stateType == "cancelled" or .stateType == "duplicate")
      or ((.stateName | ascii_downcase) == "done" or (.stateName | ascii_downcase) == "canceled"
          or (.stateName | ascii_downcase) == "cancelled" or (.stateName | ascii_downcase) == "duplicate");
    select((finished | not)
      and (.labels | index($agent) == null)
      and (.labels | index($idea) == null)
      and (.labels | index($sr) == null))
  ' "$WORK/raw.ndjson" > "$WORK/candidates.ndjson" 2>/dev/null; then list_local_error; fi
  if ! jq -r '[.key, .stateName, .stateType] | @tsv' "$WORK/raw.ndjson" > "$WORK/state-map.tsv" 2>/dev/null; then list_local_error; fi
  : > "$WORK/order.txt" || list_local_error
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if ! key=$(printf '%s' "$line" | jq -r '.key' 2>/dev/null) || [ -z "$key" ]; then list_local_error; fi
    printf '%s\n' "$key" >> "$WORK/order.txt" || list_local_error
    if ! printf '%s' "$line" | jq -c '
      {key:.key, title:.title, url:.url, project:.project, state:.stateName,
       needsHuman:(.labels | index("needs-human") != null),
       blockers:null, questions:[], questionsNote:null, releasable:true}
    ' > "$WORK/ticket_$key.json" 2>/dev/null; then list_local_error; fi
  done < "$WORK/candidates.ndjson"

  : > "$WORK/blocker_cache.tsv" || list_local_error
  deadline=$(( $(date +%s) + LIST_DEADLINE ))
  total=$(wc -l < "$WORK/order.txt" | tr -d ' ')
  idx=0
  while [ "$idx" -lt "$total" ]; do
    batch_keys=()
    while [ "$idx" -lt "$total" ] && [ "${#batch_keys[@]}" -lt 8 ]; do
      idx=$((idx + 1))
      key=$(sed -n "${idx}p" "$WORK/order.txt")
      [ -n "$key" ] && batch_keys+=("$key")
    done
    now=$(date +%s)
    if [ "$now" -ge "$deadline" ]; then
      blockers_complete=0
      continue
    fi
    remaining=$((deadline - now))
    call_timeout=$ORCA_TIMEOUT
    if [ "$remaining" -lt "$call_timeout" ]; then call_timeout=$remaining; fi
    [ "$call_timeout" -ge 1 ] || call_timeout=1
    pids=()
    for key in "${batch_keys[@]}"; do
      (
        orca_call_t "$call_timeout" "$WORK/rel_$key.out" orca linear issue "$key" --relations --json
        printf '%s\n' "$?" > "$WORK/rel_$key.rc"
      ) &
      pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
    now=$(date +%s)
    if [ "$now" -ge "$deadline" ]; then
      blockers_complete=0
      continue
    fi
    for key in "${batch_keys[@]}"; do
      rc=$(cat "$WORK/rel_$key.rc" 2>/dev/null || echo 1)
      if [ "$rc" != 0 ] || [ ! -s "$WORK/rel_$key.out" ]; then
        blockers_complete=0
        continue
      fi
      rows=$(blockers < "$WORK/rel_$key.out" 2>/dev/null) || { blockers_complete=0; continue; }
      : > "$WORK/blk_$key.ndjson" || list_local_error
      ticket_ok=1
      rel_rows=$(printf '%s' "$rows" | jq -r '.[] | [.key, (.state // ""), (.stateType // "")] | @tsv' 2>/dev/null) || { blockers_complete=0; continue; }
      while IFS=$'\t' read -r bkey bstate btype; do
        [ -n "$bkey" ] || continue
        if [ "$bstate" = "null" ]; then bstate=""; fi
        if [ -z "$bstate" ]; then
          bstate=""; btype=""
          state_line=$(awk -F '\t' -v k="$bkey" '$1 == k { print $2 "\t" $3; exit }' "$WORK/state-map.tsv")
          if [ -n "$state_line" ]; then
            IFS=$'\t' read -r bstate btype <<< "$state_line" || true
          fi
        fi
        if [ -z "$bstate" ]; then
          bstate=""; btype=""
          cache_line=$(awk -F '\t' -v k="$bkey" '$1 == k { print $2 "\t" $3; exit }' "$WORK/blocker_cache.tsv")
          if [ -n "$cache_line" ]; then
            IFS=$'\t' read -r bstate btype <<< "$cache_line" || true
          fi
          if [ "$bstate" = "!ERR" ]; then
            ticket_ok=0
            break
          fi
          if [ -z "$bstate" ]; then
            now=$(date +%s)
            if [ "$now" -ge "$deadline" ]; then
              ticket_ok=0
              break
            fi
            remaining=$((deadline - now))
            call_timeout=$ORCA_TIMEOUT
            if [ "$remaining" -lt "$call_timeout" ]; then call_timeout=$remaining; fi
            [ "$call_timeout" -ge 1 ] || call_timeout=1
            lookup=""
            if orca_call_t "$call_timeout" "$WORK/blk-lookup.out" orca linear issue "$bkey" --json \
              && [ -s "$WORK/blk-lookup.out" ]; then
              lookup=$(jq -er --arg k "$bkey" '
                if type != "object" or (.ok == false) then error("shape")
                elif ((.result | type) != "object") or ((.result.issue | type) != "object") then error("issue")
                elif ((.result.issue.identifier | type) != "string") or (.result.issue.identifier != $k) then error("id")
                else (.result.issue.state) as $st
                  | if ($st | type) == "object" then
                      (($st.name | if type == "string" and length > 0 then gsub("[[:cntrl:]]+"; " ") else error("state") end)) as $name
                      | {name: $name,
                         type: (if ($st.type | type) == "string" then ($st.type | gsub("[[:cntrl:]]+"; " ") | ascii_downcase) else "" end)}
                    elif ($st | type) == "string" then
                      {name: ($st | if length > 0 then gsub("[[:cntrl:]]+"; " ") else error("state") end), type: ""}
                    else error("state") end
                  | [.name, .type] | @tsv
                end
              ' "$WORK/blk-lookup.out" 2>/dev/null) || lookup=""
            fi
            if [ -n "$lookup" ]; then
              IFS=$'\t' read -r bstate btype <<< "$lookup" || true
              printf '%s\t%s\t%s\n' "$bkey" "$bstate" "$btype" >> "$WORK/blocker_cache.tsv" || list_local_error
            else
              printf '%s\t!ERR\n' "$bkey" >> "$WORK/blocker_cache.tsv" || list_local_error
              ticket_ok=0
              break
            fi
          fi
        fi
        # Match check_blockers in bin/blockers.sh: only Done and Canceled blockers are resolved.
        case "$bstate" in
          Done|Canceled) continue;;
        esac
        if ! jq -nc --arg k "$bkey" --arg s "$bstate" '{key:$k,state:$s}' >> "$WORK/blk_$key.ndjson" 2>/dev/null; then
          blockers_complete=0
          ticket_ok=0
          break
        fi
      done <<< "$rel_rows"
      if [ "$ticket_ok" = 1 ]; then
        bjson=$(jq -sc '.' "$WORK/blk_$key.ndjson" 2>/dev/null) || bjson=""
        if [ -n "$bjson" ]; then
          if ! jq --argjson b "$bjson" '.blockers = $b' "$WORK/ticket_$key.json" > "$WORK/ticket_$key.tmp" 2>/dev/null \
            || ! mv "$WORK/ticket_$key.tmp" "$WORK/ticket_$key.json"; then
            blockers_complete=0
          fi
        else
          blockers_complete=0
        fi
      else
        blockers_complete=0
      fi
    done
  done

  while IFS= read -r key; do
    [ -n "$key" ] || continue
    if ! needs=$(jq -r '.needsHuman' "$WORK/ticket_$key.json" 2>/dev/null); then list_local_error; fi
    if [ "$needs" = true ]; then
      if ! proj=$(jq -r '.project' "$WORK/ticket_$key.json" 2>/dev/null); then list_local_error; fi
      qjson=$(claim_questions_json "$proj" "$key")
      if ! jq --argjson q "$qjson" '
        .questions = ($q.questions // [])
        | .questionsNote = ($q.note // null)
        | .releasable = false
      ' "$WORK/ticket_$key.json" > "$WORK/ticket_$key.tmp" 2>/dev/null; then list_local_error; fi
      mv "$WORK/ticket_$key.tmp" "$WORK/ticket_$key.json" || list_local_error
    else
      if ! jq '.releasable = true' "$WORK/ticket_$key.json" > "$WORK/ticket_$key.tmp" 2>/dev/null; then list_local_error; fi
      mv "$WORK/ticket_$key.tmp" "$WORK/ticket_$key.json" || list_local_error
    fi
  done < "$WORK/order.txt"

  : > "$WORK/final.ndjson" || list_local_error
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    [ -f "$WORK/ticket_$key.json" ] || list_local_error
    cat "$WORK/ticket_$key.json" >> "$WORK/final.ndjson" || list_local_error
    printf '\n' >> "$WORK/final.ndjson" || list_local_error
  done < "$WORK/order.txt"
  if ! tickets_json=$(jq -sc '.' "$WORK/final.ndjson" 2>/dev/null); then list_local_error; fi
  case "$tickets_json" in
    \[*\]) ;;
    *) list_local_error;;
  esac
  if [ "$blockers_complete" = 1 ]; then rel_status=true; else rel_status=false; fi
  emit_list 0 true ok "Listed the unreleased owner tickets." "$RELEASE_ENABLED_JSON" "$rel_status" '[]' "$tickets_json"
}

read_ticket() { # KEY OUT_JSON
  local key=$1 out=$2 rc
  orca_call "$out.raw" orca linear issue "$key" --json; rc=$?
  [ "$rc" = 0 ] || return 1
  [ -s "$out.raw" ] || return 1
  jq -ce --arg k "$key" '
    def label_name:
      if type == "string" and length > 0 then .
      elif type == "object" and ((.name | type) == "string") and ((.name | length) > 0) then .name
      else error("label") end;
    def clean_url:
      if type == "string" and test("^https://linear\\.app/[A-Za-z0-9._~%/-]+$") then . else null end;
    if type != "object" or (.ok == false) then error("shape")
    elif ((.result | type) != "object") or ((.result.issue | type) != "object") then error("issue")
    else
      .result.issue as $i
      | if ($i.identifier | type) != "string" or $i.identifier != $k then error("id")
        elif ($i | has("title")) and ($i.title != null) and (($i.title | type) != "string") then error("title")
        elif ($i | has("url")) and ($i.url != null) and (($i.url | type) != "string") then error("url")
        elif ($i | has("labels") | not) then error("labels")
        else
          (if ($i.labels | type) == "array" then $i.labels
           elif ($i.labels | type) == "object" and (($i.labels.nodes? // null) | type) == "array" then $i.labels.nodes
           else error("labels") end) as $rawlabels
          | ($rawlabels | map(label_name) | unique) as $labels
          | ($i.state) as $st
          | (if ($i | has("project") | not) or ($i.project == null) then null
             elif ($i.project | type) == "object" then
               (if ($i.project.name == null) then null
                elif (($i.project.name | type) == "string") and (($i.project.name | length) > 0) then $i.project.name
                else error("project") end)
             elif ($i.project | type) == "string" then
               (if ($i.project | length) > 0 then $i.project else null end)
             else error("project") end) as $proj
          | if ($st | type) != "object" or (($st.name | type) != "string") or (($st.name | length) == 0)
               or (($st.type | type) != "string") or (($st.type | length) == 0) then error("state")
            else
              {key: $k, project: $proj,
               stateName: ($st.name | gsub("[[:cntrl:]]+"; " ")),
               stateType: ($st.type | ascii_downcase),
               labels: $labels,
               title: (if ($i.title | type) == "string" then (($i.title | gsub("[[:cntrl:]]+"; " ")) | .[0:200]) else null end),
               url: ($i.url | clean_url)}
            end
        end
    end
  ' "$out.raw" > "$out" 2>/dev/null
}

classify_step() { # INITIAL_HELD ATTEMPTED FINAL_HELD
  if [ "$3" = 1 ]; then
    if [ "$1" = 1 ]; then printf 'already\n'
    elif [ "$2" = 1 ]; then printf 'done\n'
    else printf 'done\n'; fi
  else
    if [ "$2" = 1 ]; then printf 'failed\n'
    else printf 'not-tried\n'; fi
  fi
}

join_steps() { # STEP_NAMES...
  local out="" s
  for s in "$@"; do
    [ -n "$s" ] || continue
    if [ -z "$out" ]; then out=$s; else out="$out, $s"; fi
  done
  printf '%s\n' "$out"
}

release_log() { # KEY CODE MESSAGE PROJECT CHANGED STEPS_JSON REMAINING_JSON
  local key=$1 code=$2 msg=$3 project=$4 changed=$5 steps=$6 remaining=$7 extra
  extra=$(jq -nc --arg ticket "$key" --arg project "$project" --arg code "$code" \
    --arg msg "$msg" --argjson changed "$changed" --argjson steps "$steps" \
    --argjson remaining "$remaining" '
    {event:"owner-release",ticket:$ticket,project:$project,code:$code,message:$msg,
     changed:$changed,steps:$steps,remainingExcludedLabels:$remaining}
  ' 2>/dev/null) || extra=""
  FACTORY_PROJECT="$project" log "$key" owner-release "$code: $msg" "$extra" || true
}

run_release() {
  local rc init_plan=0 init_agent=0 init_state_eligible=0 init_state_started=0
  local need_state need_plan need_agent att_state=0 att_plan=0 att_agent=0 stop=0 wrc
  local fin_state_eligible=0 fin_state_started=0 fin_state_ok=0 fin_state_type fin_plan_absent=0 fin_agent=0 init_sig fin_sig changed
  local sstep pstep astep all_hold msg done_names left_names remaining_json
  local team init_remaining steps_json

  if [ "$RELEASE_ENABLED_JSON" != true ]; then
    emit_release 4 false false switch-off "Releasing tickets from the dashboard is off (dashboard.actions.release is not true)." "" not-tried not-tried not-tried '[]'
  fi

  if ! read_ticket "$KEY" "$WORK/ticket1.json"; then
    emit_release 6 false false ticket-unreadable "The ticket $KEY could not be read from Linear." "" not-tried not-tried not-tried '[]'
  fi
  REL_PROJECT=$(jq -r '.project // ""' "$WORK/ticket1.json" 2>/dev/null)
  init_remaining=$(remaining_excluded "$WORK/ticket1.json")

  if [ -z "$REL_PROJECT" ]; then
    emit_release 4 false false unknown-project "The ticket $KEY has no Linear project, so it is not configured for the factory." "" not-tried not-tried not-tried "$init_remaining"
  fi
  if ! grep -Fxq -- "$REL_PROJECT" "$WORK/projects.txt"; then
    emit_release 4 false false unknown-project "The project $REL_PROJECT is not configured for the factory." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi
  if is_finished_ticket "$WORK/ticket1.json"; then
    emit_release 4 false false finished "The ticket $KEY is finished." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi
  if label_present "$WORK/ticket1.json" "$IDEA_LABEL" || label_present "$WORK/ticket1.json" "$SPEC_READY_LABEL"; then
    emit_release 4 false false idea "The ticket $KEY is an idea or spec-ready ticket." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi
  if label_present "$WORK/ticket1.json" "needs-human"; then
    emit_release 4 false false needs-human "The ticket $KEY has the needs-human label and is not released." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi

  team=$(team_for_project "$REL_PROJECT")
  if [ -z "$team" ] || ! fetch_project_issues "$team" "$REL_PROJECT" "$WORK/owner-list.ndjson"; then
    emit_release 6 false false linear-unreadable "The owner ticket list for $REL_PROJECT could not be read from Linear." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi
  if [ "$FETCH_COUNT" = 0 ]; then
    if ! fetch_project_list "$WORK/owner-project-names.txt" \
      || ! grep -Fxq -- "$REL_PROJECT" "$WORK/owner-project-names.txt"; then
      emit_release 6 false false linear-unreadable "The owner ticket list for $REL_PROJECT could not be read from Linear." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
    fi
  fi
  if ! jq -r '.key' "$WORK/owner-list.ndjson" 2>/dev/null | grep -Fxq -- "$KEY"; then
    emit_release 4 false false not-owner-ticket "The ticket $KEY is not in the owner's open ticket list for $REL_PROJECT." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi

  init_state_name=$(jq -r '.stateName' "$WORK/ticket1.json")
  init_state_type=$(jq -r '.stateType' "$WORK/ticket1.json")
  if is_eligible_state "$init_state_name"; then init_state_eligible=1; fi
  if [ "$init_state_type" = started ]; then init_state_started=1; fi
  if label_present "$WORK/ticket1.json" "$PLAN_LABEL"; then init_plan=1; fi
  if label_present "$WORK/ticket1.json" "agent-ready"; then init_agent=1; fi

  if [ "$init_agent" = 1 ] && [ "$init_plan" = 0 ] && { [ "$init_state_eligible" = 1 ] || [ "$init_state_started" = 1 ]; }; then
    emit_release 0 true false already-released "The ticket $KEY is already released; nothing was changed." "$REL_PROJECT" already already already "$init_remaining"
  fi

  claim_state_check "$REL_PROJECT" "$KEY"; rc=$?
  if [ "$rc" = 2 ]; then
    emit_release 3 false false claim-unreadable "The claim for $KEY cannot be read." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  elif [ "$rc" = 1 ]; then
    emit_release 4 false false already-started "The ticket $KEY has an active claim and is already started." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi
  if [ "$init_agent" = 1 ] && [ "$init_state_started" = 1 ]; then
    emit_release 4 false false already-started "The ticket $KEY has agent-ready and is already started." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi

  need_state=0; [ "$init_state_eligible" = 1 ] || need_state=1
  need_plan=0; [ "$init_plan" = 1 ] && need_plan=1
  need_agent=0; [ "$init_agent" = 1 ] || need_agent=1

  # Re-check the claim right before the first write so a worker that claimed the ticket after the
  # first check is not moved.
  claim_state_check "$REL_PROJECT" "$KEY"; rc=$?
  if [ "$rc" = 2 ]; then
    emit_release 3 false false claim-unreadable "The claim for $KEY cannot be read." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  elif [ "$rc" = 1 ]; then
    emit_release 4 false false already-started "The ticket $KEY has an active claim and is already started." "$REL_PROJECT" not-tried not-tried not-tried "$init_remaining"
  fi

  if [ "$need_state" = 1 ]; then
    trap '' TERM INT HUP
    WRITE_STARTED=1
    att_state=1
    orca_call "$WORK/write-state.out" orca linear status set "$KEY" --to "$ELIGIBLE_FIRST" >/dev/null 2>&1; wrc=$?
    [ "$wrc" = 0 ] || stop=1
  fi
  if [ "$stop" = 0 ] && [ "$need_plan" = 1 ]; then
    trap '' TERM INT HUP
    WRITE_STARTED=1
    att_plan=1
    orca_call "$WORK/write-plan.out" orca linear label remove "$KEY" --label "$PLAN_LABEL" >/dev/null 2>&1; wrc=$?
    [ "$wrc" = 0 ] || stop=1
  fi
  if [ "$stop" = 0 ] && [ "$need_agent" = 1 ]; then
    trap '' TERM INT HUP
    WRITE_STARTED=1
    att_agent=1
    orca_call "$WORK/write-agent.out" orca linear label add "$KEY" --label agent-ready >/dev/null 2>&1; wrc=$?
    [ "$wrc" = 0 ] || stop=1
  fi

  if ! read_ticket "$KEY" "$WORK/ticket2.json"; then
    release_log "$KEY" unconfirmed "the ticket could not be read after the release attempt" "$REL_PROJECT" null \
      "$(jq -nc '{state:"unknown",planApproval:"unknown",agentReady:"unknown"}')" '[]'
    emit_release 7 false null unconfirmed "The release was attempted but the ticket could not be read back, so the result is unconfirmed." "$REL_PROJECT" unknown unknown unknown '[]'
  fi

  fin_state_name=$(jq -r '.stateName' "$WORK/ticket2.json")
  fin_state_type=$(jq -r '.stateType' "$WORK/ticket2.json")
  if is_eligible_state "$fin_state_name"; then fin_state_eligible=1; fi
  if [ "$fin_state_type" = started ]; then fin_state_started=1; fi
  if [ "$fin_state_eligible" = 1 ] || [ "$fin_state_started" = 1 ]; then fin_state_ok=1; fi
  if ! label_present "$WORK/ticket2.json" "$PLAN_LABEL"; then fin_plan_absent=1; fi
  if label_present "$WORK/ticket2.json" "agent-ready"; then fin_agent=1; fi
  remaining_json=$(remaining_excluded "$WORK/ticket2.json")

  sstep=$(classify_step "$init_state_eligible" "$att_state" "$fin_state_ok")
  if [ "$init_plan" = 1 ]; then init_plan_held=0; else init_plan_held=1; fi
  pstep=$(classify_step "$init_plan_held" "$att_plan" "$fin_plan_absent")
  astep=$(classify_step "$init_agent" "$att_agent" "$fin_agent")
  steps_json=$(jq -nc --arg s "$sstep" --arg p "$pstep" --arg a "$astep" '{state:$s,planApproval:$p,agentReady:$a}')

  init_sig=$(jq -c '{stateName:.stateName,labels:(.labels|sort)}' "$WORK/ticket1.json" 2>/dev/null)
  fin_sig=$(jq -c '{stateName:.stateName,labels:(.labels|sort)}' "$WORK/ticket2.json" 2>/dev/null)
  if [ "$init_sig" = "$fin_sig" ]; then changed=false; else changed=true; fi

  all_hold=0
  if [ "$fin_state_ok" = 1 ] && [ "$fin_plan_absent" = 1 ] && [ "$fin_agent" = 1 ]; then all_hold=1; fi

  if [ "$all_hold" = 1 ]; then
    msg="The ticket $KEY was released. The factory waits for any blockers before it takes the ticket."
    if [ "$remaining_json" != "[]" ]; then
      msg="$msg Still excluded by intake: $(printf '%s' "$remaining_json" | jq -r 'join(", ")')."
    fi
    release_log "$KEY" released "$msg" "$REL_PROJECT" true "$steps_json" "$remaining_json"
    emit_release 0 true true released "$msg" "$REL_PROJECT" "$sstep" "$pstep" "$astep" "$remaining_json"
  fi

  if [ "$changed" = true ]; then
    done_names=""
    left_names=""
    if [ "$fin_state_ok" = 1 ]; then done_names="$done_names state"; else left_names="$left_names state"; fi
    if [ "$fin_plan_absent" = 1 ]; then done_names="$done_names plan-approval-required"; else left_names="$left_names plan-approval-required"; fi
    if [ "$fin_agent" = 1 ]; then done_names="$done_names agent-ready"; else left_names="$left_names agent-ready"; fi
    done_names=$(printf '%s' "$done_names" | sed 's/^ //')
    left_names=$(printf '%s' "$left_names" | sed 's/^ //')
    [ -n "$done_names" ] || done_names="none"
    [ -n "$left_names" ] || left_names="none"
    msg="The ticket $KEY was partly released. Done: $done_names. Left: $left_names. Running the command again is safe. The factory waits for any blockers before it takes the ticket."
    if [ "$remaining_json" != "[]" ]; then
      msg="$msg Still excluded by intake: $(printf '%s' "$remaining_json" | jq -r 'join(", ")')."
    fi
    release_log "$KEY" partly-released "$msg" "$REL_PROJECT" true "$steps_json" "$remaining_json"
    emit_release 7 false true partly-released "$msg" "$REL_PROJECT" "$sstep" "$pstep" "$astep" "$remaining_json"
  fi

  msg="The release failed and nothing changed."
  if [ "$remaining_json" != "[]" ]; then
    msg="$msg Still excluded by intake: $(printf '%s' "$remaining_json" | jq -r 'join(", ")')."
  fi
  emit_release 6 false false release-failed "$msg" "$REL_PROJECT" "$sstep" "$pstep" "$astep" "$remaining_json"
}

if [ "$CMD" = list ]; then
  run_list
else
  run_release
fi
