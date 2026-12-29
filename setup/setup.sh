#!/bin/bash
# setup/setup.sh [--dry-run] [--yes] [--sf DIR] [--offline] [-h|--help]
# Guided first-time setup after orca-factory install: checks Linear labels, Orca bots and bot instructions,
# sets bot models from the policy, creates missing scheduled sweeps and runs the first dry run, each only after a yes
# (the approval sweep is created only after its own question at a terminal, never by --yes),
# offers the optional dashboard plugin without approving or updating it, and reports what is left.
# It never calls orca bot create, never sets enabled or turns on merging, and never reads a token or Orca's private database.
# It calls orca bot set, orca automations create and the installed dry-run scripts only after a yes.
#   --dry-run   print the steps and what it would do, prompt for nothing and write nothing
#   --yes       accept the yes/no prompts (never replaces changed bot instructions and never creates the Factory approval sweep)
#   --sf DIR    use another install folder (default ~/.orca/software-factory)
#   --offline   pass --offline to setup/doctor.sh at the end
# Exit 0 = every step is done and setup/doctor.sh passes, 1 = anything is left (including unknown or a doctor FAIL), 2 = usage error or unreadable install.
set -u
exec 3<&0
TMP_FILE=""
cleanup_tmp() { if [ -n "${TMP_FILE:-}" ]; then rm -f -- "$TMP_FILE"; TMP_FILE=""; fi; }
trap cleanup_tmp EXIT
trap 'cleanup_tmp; exit 130' INT
trap 'cleanup_tmp; exit 143' TERM
trap 'cleanup_tmp; exit 129' HUP
CAN_PROMPT=0
if [ -t 0 ]; then CAN_PROMPT=1; fi
HERE="$(cd "$(dirname "$0")" && pwd)"
DRY=0; YES=0; OFFLINE=0; SF="$HOME/.orca/software-factory"
usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift;;
    --yes) YES=1; shift;;
    --offline) OFFLINE=1; shift;;
    --sf)
      [ $# -ge 2 ] || { echo "setup: --sf needs a value" >&2; exit 2; }
      SF="$2"; shift 2;;
    --sf=*) SF=${1#*=}; shift;;
    -h|--help) usage; exit 0;;
    *) echo "unknown option: $1" >&2; exit 2;;
  esac
done

# ---- preconditions: jq and a readable install, before any read or write ----
command -v jq >/dev/null 2>&1 || { echo "setup: jq is not installed; next step: install jq, then run orca-factory install" >&2; exit 2; }
P="$SF/intake-policy.json"
if [ ! -r "$P" ] || [ ! -d "$SF/bots-rendered" ] || [ ! -r "$SF/bots-rendered" ] || ! jq -e . "$P" >/dev/null 2>&1; then
  echo "setup: no readable install at $SF (missing intake-policy.json or bots-rendered/); next step: orca-factory install" >&2
  exit 2
fi

# ---- read-only Orca allow-list: the only read calls this command can make ----
ro_orca() {
  case "$*" in
    "bot list"|"bot list --json") orca "$@";;
    "linear team labels --team "*" --json") orca "$@";;
    "plugin list --json") orca "$@";;
    "automations list --json") orca "$@";;
    *) echo "setup: blocked orca call: $*" >&2; return 99;;
  esac
}

# ---- write allow-list: only the two exact shapes setup may call after a yes ----
rw_orca() {
  local argc=$#
  if [ "${1:-}" = bot ] && [ "${2:-}" = set ] && [ "$argc" = 8 ] && [ "${3:-}" = --bot ] && [ "${5:-}" = --agent ] && [ "${7:-}" = --model ] && [ -n "${4:-}" ] && [ -n "${6:-}" ] && [ -n "${8:-}" ]; then
    orca "$@"; return $?
  fi
  if [ "${1:-}" = automations ] && [ "${2:-}" = create ] && [ "$argc" = 16 ] && [ "${3:-}" = --name ] && [ "${5:-}" = --trigger ] && [ "${7:-}" = --bot ] && [ "${9:-}" = --agent ] && [ "${11:-}" = --runs-in ] && [ "${13:-}" = --results-to ] && [ "${15:-}" = --prompt ] && [ "${10}" = opencode ] && [ "${12}" = new ] && [ "${14}" = chat ] && [ -n "${4:-}" ] && [ -n "${6:-}" ] && [ -n "${8:-}" ] && [ -n "${16:-}" ]; then
    orca "$@"; return $?
  fi
  if [ "${1:-}" = automations ] && [ "${2:-}" = create ] && [ "$argc" = 20 ] && [ "${3:-}" = --name ] && [ "${5:-}" = --trigger ] && [ "${7:-}" = --bot ] && [ "${9:-}" = --agent ] && [ "${11:-}" = --runs-in ] && [ "${13:-}" = --results-to ] && [ "${15:-}" = --precheck ] && [ "${17:-}" = --precheck-timeout ] && [ "${19:-}" = --prompt ] && [ "${10}" = opencode ] && [ "${12}" = new ] && [ "${14}" = chat ] && [ "${18}" = 600 ] && [ -n "${4:-}" ] && [ -n "${6:-}" ] && [ -n "${8:-}" ] && [ -n "${16:-}" ] && [ -n "${20:-}" ]; then
    orca "$@"; return $?
  fi
  if [ "${1:-}" = automations ] && [ "${2:-}" = create ] && [ "$argc" = 16 ] && [ "${3:-}" = --name ] && [ "${5:-}" = --trigger ] && [ "${7:-}" = --bot ] && [ "${9:-}" = --agent ] && [ "${11:-}" = --runs-in ] && [ "${13:-}" = --results-to ] && [ "${15:-}" = --prompt ] && [ "${10}" = opencode ] && [ "${12}" = new ] && [ "${14}" = chat ] && [ -n "${4:-}" ] && [ -n "${6:-}" ] && [ -n "${8:-}" ] && [ -n "${16:-}" ]; then
    orca "$@"; return $?
  fi
  echo "setup: blocked orca call: $*" >&2
  return 99
}

TEAMS=""; TEAMS_OK=0
BOTS_JSON=""; BOTS_OK=0; BOT_ROWS=""; BOTS_ERR=""
LEAD_ID=""; LEAD_ESC=""
STAMP=""
LABEL_STATUS=""; LABEL_NEXT=""; LABEL_DETAIL=""
BOTS_STATUS=""; BOTS_NEXT=""; BOT_MISSING=""; BOT_DUP_ALL=""
INSTR_STATUS=""; INSTR_NEXT=""; INSTR_MISSING=""; INSTR_EMPTY=""; INSTR_CHANGED=""
INSTR_UNKNOWN=""; INSTR_OK=""; INSTR_NOFOLDER=""; INSTR_SYMLINK=""
INSTR_PLACEHOLDER_FILL=""; INSTR_PLACEHOLDER_KEEP=""; INSTR_PLACEHOLDER_NEXT=""
MATCHED=""; FOLDER_NOTES=""; FOLDER_STRAY=""; AMBIG_ROLES=""
DASH_STATUS=""; DASH_VERSION=""; DASH_OUT=""; DASH_RC=""
MODELS_STATUS=""; MODELS_NEXT=""; MODELS_ROWS=""; MODELS_SETTABLE=""
MODELS_UNKNOWN_ROLES=""; MODELS_UNFILLED_KEYS=""; MODELS_STALE_ROLES=""; MODELS_MISSING_RECORDS=""; MODELS_FAILED=""
AUT_STATUS=""; AUT_NEXT=""; AUT_NAMES=""; AUT_OK=0; AUT_ERR=""; AUT_MISSING=""
DRY_STATUS=""; DRY_NEXT=""; DRY_BAD_SCRIPTS=""

# Pick the stat form once: GNU stat reads -f as file system status, so -f cannot be tried first.
if stat -c '%a' / >/dev/null 2>&1; then STAT_MODE=gnu; else STAT_MODE=bsd; fi

ask_yes_no() { # PROMPT -> 0 on yes, 1 otherwise (default no)
  local ans=""
  printf '%s [y/N] ' "$1"
  IFS= read -r -u 3 ans || ans=""
  ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
  case "$ans" in y|yes) return 0;; *) return 1;; esac
}
can_prompt() { [ "$CAN_PROMPT" = 1 ]; }

bot_rows() {
  printf '%s' "$BOTS_JSON" | jq -r '.result.bots[]? | select(type == "object") | [(.id // "" | tostring), (.name // "" | tostring)] | @tsv'
}
read_bots() {
  local out rc
  BOTS_ERR=""
  out=$(ro_orca bot list --json 2>/dev/null); rc=$?
  if [ "$rc" != 0 ] || ! printf '%s' "$out" | jq -e '.result.bots | type == "array"' >/dev/null 2>&1; then
    BOTS_JSON=""; BOTS_OK=0
    BOTS_ERR="could not read bots from orca bot list --json"
    return 1
  fi
  if ! printf '%s' "$out" | jq -e '(.result.unreachable // []) | if type == "array" then length == 0 elif type == "object" then length == 0 elif type == "string" then length == 0 elif type == "boolean" then . == false else . == null end' >/dev/null 2>&1; then
    BOTS_JSON=""; BOTS_OK=0
    BOTS_ERR="some Orca servers are unreachable (orca bot list --json reports .result.unreachable); cannot tell which bots exist"
    return 1
  fi
  BOTS_JSON="$out"; BOTS_OK=1
  return 0
}
resolve_lead() { # fill LEAD_ID only when exactly one Factory Lead bot exists, 1 when awk fails
  local count id
  LEAD_ID=""; LEAD_ESC=""
  [ "$BOTS_OK" = 1 ] || return 0
  count=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 == "Factory Lead" { c++ } END { print c + 0 }') || return 1
  [ "$count" = 1 ] || return 0
  id=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 == "Factory Lead" { print $1; exit }') || return 1
  [ -n "$id" ] || return 0
  LEAD_ID="$id"
  LEAD_ESC=$(printf '%s' "$LEAD_ID" | sed -e 's/[\\|&]/\\&/g') || return 1
  return 0
}
render_expected() { # RENDERED_FILE -> rendered content with the Factory Lead id filled when resolved
  if [ -n "$LEAD_ESC" ]; then
    sed "s|<factory-lead-bot-id>|$LEAD_ESC|g" "$1"
  else
    cat "$1"
  fi
}
file_mode() { # FILE -> octal mode on stdout, return 1 when stat fails or the result is not octal
  local m
  if [ "$STAT_MODE" = gnu ]; then
    m=$(stat -c '%a' "$1" 2>/dev/null) || return 1
  else
    m=$(stat -f '%Lp' "$1" 2>/dev/null) || return 1
  fi
  case "$m" in ''|*[!0-7]*) return 1;; esac
  printf '%s\n' "$m"
}
new_file_mode() { # -> 0666 with the current umask applied
  local um
  um=$(umask) || return 1
  case "$um" in ''|*[!0-7]*) return 1;; esac
  printf '%03o\n' $(( 0666 & ~0$um ))
}
write_soul_atomic() { # DEST RENDERED fill|placeholder -> write temp in same folder, set mode, then mv
  local dest=$1 rendered=$2 mode=$3 dir base tmp oldmode newmode
  dir=$(dirname "$dest"); base=$(basename "$dest")
  if [ -L "$dest" ]; then return 1; fi
  tmp=$(mktemp "${dir}/.${base}.setup.XXXXXX") || return 1
  TMP_FILE="$tmp"
  case "$mode" in
    fill)
      if ! render_expected "$rendered" > "$tmp"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi;;
    placeholder)
      if ! sed "s|<factory-lead-bot-id>|${LEAD_ESC}|g" "$dest" > "$tmp"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi;;
    *)
      rm -f -- "$tmp"; TMP_FILE=""; return 1;;
  esac
  if [ -e "$dest" ]; then
    oldmode=$(file_mode "$dest") || { rm -f -- "$tmp"; TMP_FILE=""; return 1; }
    if ! chmod "$oldmode" "$tmp" 2>/dev/null; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  else
    newmode=$(new_file_mode) || { rm -f -- "$tmp"; TMP_FILE=""; return 1; }
    if ! chmod "$newmode" "$tmp" 2>/dev/null; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  fi
  if ! mv -f "$tmp" "$dest"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  TMP_FILE=""
  return 0
}
BACKUP_PATH=""
backup_soul() { # FILE FOLDER -> copy to backups/setup-<stamp>/<folder>/SOUL.md, sets BACKUP_PATH
  local file=$1 folder=$2 bdir
  if [ -z "$STAMP" ]; then STAMP=$(date -u +%Y%m%dT%H%M%SZ); fi
  bdir="${SF}/backups/setup-${STAMP}/${folder}"
  if ! mkdir -p "$bdir" || ! cp "$file" "${bdir}/SOUL.md"; then return 1; fi
  BACKUP_PATH="${bdir}/SOUL.md"
  return 0
}

# ---- shared state, policy and agent/model helpers ----
bare_sf_default() { [ "${SF%/}" = "${HOME%/}/.orca/software-factory" ]; }
STATE_FILE="$SF/state/setup.json"
STATE_BAD=0; STATE_REASON=""; STATE_NEXT=""
state_timestamp() { date -u +%FT%TZ; }
check_state_file() { # sets STATE_BAD, STATE_REASON and STATE_NEXT; a missing file counts as empty
  local bad_type
  STATE_BAD=0; STATE_REASON=""
  STATE_NEXT="make ${STATE_FILE} a readable JSON object (or move it aside), then run setup again."
  if [ -L "$SF/state" ]; then
    STATE_BAD=1; STATE_REASON="its folder ${SF}/state is a symlink, so setup will not read or write through it"
    STATE_NEXT="make ${SF}/state a real directory that setup can read and write (or move it aside), then run setup again."
    return 0
  fi
  if [ -e "$SF/state" ] && [ ! -d "$SF/state" ]; then
    STATE_BAD=1; STATE_REASON="its folder ${SF}/state is not a directory"
    STATE_NEXT="make ${SF}/state a real directory that setup can read and write (or move it aside), then run setup again."
    return 0
  fi
  if [ -d "$SF/state" ] && { [ ! -r "$SF/state" ] || [ ! -x "$SF/state" ] || [ ! -w "$SF/state" ]; }; then
    STATE_BAD=1; STATE_REASON="setup cannot read or write inside its folder ${SF}/state"
    STATE_NEXT="make ${SF}/state a real directory that setup can read and write (or move it aside), then run setup again."
    return 0
  fi
  if [ -L "$STATE_FILE" ]; then
    STATE_BAD=1; STATE_REASON="it is a symlink, so setup will not read or write through it"
    return 0
  fi
  if [ ! -e "$STATE_FILE" ]; then
    return 0
  fi
  if [ ! -f "$STATE_FILE" ] || [ ! -r "$STATE_FILE" ]; then
    STATE_BAD=1; STATE_REASON="it is not a readable regular file"
    return 0
  fi
  if ! jq -e 'type == "object"' "$STATE_FILE" >/dev/null 2>&1; then
    if jq -e . "$STATE_FILE" >/dev/null 2>&1; then
      STATE_BAD=1; STATE_REASON="it is valid JSON but not a JSON object"
    else
      STATE_BAD=1; STATE_REASON="it is not valid JSON"
    fi
    return 0
  fi
  if ! bad_type=$(jq -r '. as $o | ["models","automations","dryRun"] | map(select(($o[.] != null) and (($o[.] | type) != "object"))) | first // empty' "$STATE_FILE" 2>/dev/null); then
    STATE_BAD=1; STATE_REASON="it is not valid JSON"
    return 0
  fi
  if [ -n "$bad_type" ]; then
    STATE_BAD=1; STATE_REASON="its ${bad_type} field is not a JSON object"
    STATE_NEXT="make the models, automations and dryRun fields in ${STATE_FILE} JSON objects (or move it aside), then run setup again."
    return 0
  fi
  return 0
}
read_state() { # print the recorded state object; {} when missing; never rewrites or repairs the file
  local out
  if [ "$STATE_BAD" = 1 ] || [ -L "$STATE_FILE" ] || [ ! -f "$STATE_FILE" ] || [ ! -r "$STATE_FILE" ]; then
    printf '{}\n'
    return 0
  fi
  if out=$(jq -c 'if type == "object" then . else empty end' "$STATE_FILE" 2>/dev/null) && [ -n "$out" ]; then
    printf '%s\n' "$out"
  else
    printf '{}\n'
  fi
  return 0
}
write_state_key() { # JQ_PATH JSON_VALUE
  local path=$1 val=$2 base merged tmp newmode
  [ "$DRY" = 1 ] && return 1
  check_state_file
  [ "$STATE_BAD" = 1 ] && return 1
  if [ -L "$STATE_FILE" ] || [ -L "$SF/state" ]; then return 1; fi
  mkdir -p "$SF/state" || return 1
  base=$(read_state) || base='{}'
  if ! merged=$(printf '%s' "$base" | jq --argjson v "$val" ".version = 1 | .${path} = \$v" 2>/dev/null); then return 1; fi
  newmode=$(new_file_mode) || return 1
  tmp=$(mktemp "${SF}/state/.setup.json.XXXXXX") || return 1
  TMP_FILE="$tmp"
  if ! printf '%s\n' "$merged" > "$tmp"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  if ! chmod "$newmode" "$tmp" 2>/dev/null; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  if ! mv -f "$tmp" "$STATE_FILE"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  TMP_FILE=""
  return 0
}
policy_model() { # POLICY_KEY -> first filled model id; 1 when missing, empty or a placeholder
  local key=$1 val
  val=$(jq -r --arg k "$key" '
    (.models // {}) as $m
    | ($m[$k] // null)
    | if type == "array" and length > 0 and (.[0] | type) == "string" and ((.[0] | length) > 0) then .[0] else empty end
  ' "$P" 2>/dev/null) || return 1
  [ -n "$val" ] || return 1
  case "$val" in
    *'<'*'>'*) return 1;;
  esac
  printf '%s\n' "$val"
  return 0
}
agent_for_model() { # POLICY_ENTRY -> sets AFM_AGENT and AFM_MODEL
  case "$1" in
    claude/*) AFM_AGENT="claude"; AFM_MODEL="${1#claude/}";;
    *) AFM_AGENT="opencode"; AFM_MODEL="$1";;
  esac
}
role_slug() {
  case "$1" in
    "Factory Lead") echo factory-lead;;
    "Architect") echo architect;;
    "Spec Validator") echo spec-validator;;
    "Developer") echo developer;;
    "QA Validator") echo qa-validator;;
    "PR Maintenance") echo pr-maintenance;;
    "Code Reviewer") echo code-reviewer;;
    "Lightweight Triage") echo lightweight-triage;;
    "Complex Escalation") echo complex-escalation;;
    "Installer") echo installer;;
    *) return 1;;
  esac
}
bot_purpose() {
  case "$1" in
    "Factory Lead") echo "takes eligible tickets, runs the pipeline and opens pull requests";;
    "Architect") echo "writes the technical spec and the implementation plan";;
    "Spec Validator") echo "checks the plan against the ticket";;
    "Developer") echo "implements the plan and runs the pre-handoff checks";;
    "QA Validator") echo "re-runs the checks and reports evidence for each acceptance criterion";;
    "PR Maintenance") echo "fixes failing CI, review comments and conflicts on pull requests";;
    "Code Reviewer") echo "reviews the diff against the plan and acceptance criteria";;
    "Lightweight Triage") echo "screens the ticket before any planning starts";;
    "Complex Escalation") echo "one-time stronger model after a stage fails twice";;
    "Installer") echo "installs merged fixes into the live factory after owner approval";;
    *) echo "factory role";;
  esac
}

# ---- step 1: labels ----
check_labels_once() {
  local team out rc labels miss l
  LABEL_ANY_UNKNOWN=0; LABEL_ALL_DONE=1; LABEL_DETAIL=""; LABEL_TEAM_COUNT=0
  if [ "$TEAMS_OK" != 1 ]; then
    LABEL_STATUS="unknown"; LABEL_NEXT="fix the read error in intake-policy.json, then run setup again"
    LABEL_DETAIL="   unknown: could not read .repositories[].team from intake-policy.json"$'\n'
    return 0
  fi
  while IFS= read -r team; do
    [ -n "$team" ] || continue
    LABEL_TEAM_COUNT=$((LABEL_TEAM_COUNT + 1))
    out=$(ro_orca linear team labels --team "$team" --json 2>/dev/null); rc=$?
    if [ "$rc" != 0 ] || ! printf '%s' "$out" | jq -e '.result.labels | type == "array"' >/dev/null 2>&1; then
      LABEL_ANY_UNKNOWN=1; LABEL_ALL_DONE=0
      LABEL_DETAIL="${LABEL_DETAIL}   team ${team}: unknown (could not read labels with orca)"$'\n'
      continue
    fi
    if ! labels=$(printf '%s' "$out" | jq -r '.result.labels[]? | select(type == "object") | (.name // empty)'); then
      LABEL_ANY_UNKNOWN=1; LABEL_ALL_DONE=0
      LABEL_DETAIL="${LABEL_DETAIL}   team ${team}: unknown (could not parse labels with jq)"$'\n'
      continue
    fi
    miss=""
    for l in agent-ready needs-human plan-approval-required aspirational security idea spec-ready needs-revision approve-split approve-project merge-approval-required auto-merge-ok install-approved install-approval-required; do
      printf '%s\n' "$labels" | grep -qxF -- "$l" || miss="${miss} $l"
    done
    if [ -z "$miss" ]; then
      LABEL_DETAIL="${LABEL_DETAIL}   all fourteen labels exist in team ${team}"$'\n'
    else
      LABEL_ALL_DONE=0
      LABEL_DETAIL="${LABEL_DETAIL}   team ${team} missing labels:${miss}"$'\n'
      LABEL_DETAIL="${LABEL_DETAIL}   create them in Linear, Team settings, Labels, for team ${team}"$'\n'
    fi
  done <<< "$TEAMS"
  if [ "$LABEL_TEAM_COUNT" = 0 ]; then
    LABEL_STATUS="not done"; LABEL_NEXT="set .repositories[].team in intake-policy.json, then run setup again"
    LABEL_DETAIL="   no team found in .repositories[].team"$'\n'
  elif [ "$LABEL_ANY_UNKNOWN" = 1 ]; then
    LABEL_STATUS="unknown"; LABEL_NEXT="check the Orca CLI and Linear connection, then run setup again"
  elif [ "$LABEL_ALL_DONE" = 1 ]; then
    LABEL_STATUS="done"; LABEL_NEXT="none"
  else
    LABEL_STATUS="not done"; LABEL_NEXT="create the missing labels in Linear (Team settings, Labels), then run setup again"
  fi
}
run_step_labels() {
  local did_recheck=0
  check_labels_once
  echo "1. Labels: ${LABEL_STATUS}"
  echo "   next: ${LABEL_NEXT}"
  printf '%s' "$LABEL_DETAIL"
  if [ "$DRY" = 1 ]; then
    if [ "$LABEL_STATUS" = "not done" ]; then
      echo "   dry run: would list the missing labels and wait for you to create them in Linear; no label is created and no token is asked for"
    fi
    return 0
  fi
  if [ "$LABEL_STATUS" = "not done" ] && [ -t 0 ]; then
    while :; do
      if [ "$YES" = 1 ]; then
        [ "$did_recheck" = 0 ] || break
        did_recheck=1
      else
        ask_yes_no "   check again now (y) or skip for now (N)?" || break
      fi
      check_labels_once
      if [ "$LABEL_STATUS" != "not done" ]; then
        echo "   check again: labels are now ${LABEL_STATUS}"
        break
      fi
      printf '%s' "$LABEL_DETAIL"
      [ "$YES" = 1 ] && break
    done
  fi
}

# ---- step 2: bots ----
eval_bots_state() {
  local b c dup_raw
  BOT_MISSING=""; BOT_DUP_ALL=""; BOT_DUP_REQUIRED=0
  if [ "$BOTS_OK" != 1 ]; then
    BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  if ! BOT_ROWS=$(bot_rows); then
    BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  for b in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation" "Installer"; do
    if ! c=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v n="$b" '$2 == n { c++ } END { print c + 0 }'); then
      BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
      return 0
    fi
    case "$c" in ''|*[!0-9]*) BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"; return 0;; esac
    if [ "$c" = 0 ]; then BOT_MISSING="${BOT_MISSING}${b}"$'\n'; fi
    if [ "$c" -gt 1 ]; then BOT_DUP_REQUIRED=1; fi
  done
  if ! dup_raw=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 != "" { c[$2]++ } END { for (n in c) if (c[n] > 1) print n "\t" c[n] }'); then
    BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  if ! BOT_DUP_ALL=$(printf '%s\n' "$dup_raw" | LC_ALL=C sort); then
    BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  if [ -n "$BOT_MISSING" ]; then
    BOTS_STATUS="not done"; BOTS_NEXT="create the missing bots in Orca, then run setup again"
  elif [ "$BOT_DUP_REQUIRED" = 1 ]; then
    BOTS_STATUS="not done"; BOTS_NEXT="remove the duplicate bot in Orca, then run setup again"
  else
    BOTS_STATUS="done"; BOTS_NEXT="none"
  fi
}
print_bots_detail() {
  local b p rec name count
  if [ "$BOTS_OK" != 1 ]; then
    echo "   unknown: ${BOTS_ERR:-could not read bots from orca bot list --json}"
    return 0
  fi
  [ "$BOTS_STATUS" != "done" ] || echo "   all ten bots exist"
  if [ -n "$BOT_MISSING" ]; then
    echo "   missing bots:"
    while IFS= read -r b; do
      [ -n "$b" ] || continue
      p=$(bot_purpose "$b")
      echo "   - ${b}: ${p}"
    done <<< "$BOT_MISSING"
    echo "   manual steps: in Orca, open a bot chat, ask it to propose each missing bot by name, accept the proposal there, then check again."
  fi
  if [ -n "$BOT_DUP_ALL" ]; then
    while IFS= read -r rec; do
      [ -n "$rec" ] || continue
      name=$(printf '%s' "$rec" | awk -F '\t' '{ print $1 }') || name="unknown"
      count=$(printf '%s' "$rec" | awk -F '\t' '{ print $2 }') || count="unknown"
      echo "   warning: duplicate bot name in Orca: ${name} (${count} bots); setup never fixes duplicates automatically"
    done <<< "$BOT_DUP_ALL"
  fi
}
run_step_bots() {
  local did=0
  eval_bots_state
  echo "2. Bots: ${BOTS_STATUS}"
  echo "   next: ${BOTS_NEXT}"
  print_bots_detail
  if [ "$DRY" = 1 ]; then
    if [ "$BOTS_STATUS" = "not done" ]; then
      echo "   dry run: would print the missing bots and manual steps, then ask you to check again with orca bot list; setup never calls orca bot create"
    fi
    return 0
  fi
  if [ "$BOTS_STATUS" = "not done" ] && [ -t 0 ]; then
    while :; do
      if [ "$YES" = 1 ]; then
        [ "$did" = 0 ] || break
        did=1
      else
        ask_yes_no "   check again now (y) or skip for now (N)?" || break
      fi
      if ! read_bots; then BOTS_JSON=""; BOTS_OK=0; fi
      if [ "$BOTS_OK" = 1 ]; then
        if ! BOT_ROWS=$(bot_rows) || ! resolve_lead; then BOTS_OK=0; BOT_ROWS=""; LEAD_ID=""; LEAD_ESC=""; fi
      else
        BOT_ROWS=""; LEAD_ID=""; LEAD_ESC=""
      fi
      eval_bots_state
      if [ "$BOTS_STATUS" != "not done" ]; then
        echo "   check again: bots are now ${BOTS_STATUS}"
        break
      fi
      print_bots_detail
      [ "$YES" = 1 ] && break
    done
  fi
}

# ---- step 3: bot instructions ----
matched_folder() { printf '%s\n' "$MATCHED" | awk -F '|' -v r="$1" '$1 == r { print $2; exit }'; }
matched_dir() { printf '%s\n' "$MATCHED" | awk -F '|' -v r="$1" '$1 == r { print $3; exit }'; }
is_ambig_role() { printf '%s\n' "$AMBIG_ROLES" | grep -qxF -- "$1"; }
is_real_id_architect() { # FILE RENDERED -> 0 when file differs from rendered only by a real id at the placeholder
  local file=$1 rendered=$2
  awk '
    BEGIN {
      rf = ARGV[1]; ff = ARGV[2]
      while ((getline line < rf) > 0) r = r line "\n"
      close(rf)
      while ((getline line < ff) > 0) f = f line "\n"
      close(ff)
      ph = "<factory-lead-bot-id>"
      p = index(r, ph)
      if (p == 0) exit 1
      pre = substr(r, 1, p - 1)
      post = substr(r, p + length(ph))
      if (index(post, ph) > 0) exit 1
      if (substr(f, 1, length(pre)) != pre) exit 1
      rest = substr(f, length(pre) + 1)
      if (length(rest) <= length(post)) exit 1
      if (substr(rest, length(rest) - length(post) + 1) != post) exit 1
      mid = substr(rest, 1, length(rest) - length(post))
      if (mid == "" || mid == ph || mid ~ /[[:space:]]/) exit 1
      exit 0
    }
  ' "$rendered" "$file"
}
architect_holds_real_id() { # FILE [RENDERED] -> 0 when file has a real --to bot: id anywhere, ignoring surrounding prose
  local file=$1
  awk '
    BEGIN { ph = "<factory-lead-bot-id>" }
    {
      line = $0
      while ((i = index(line, "--to bot:")) > 0) {
        rest = substr(line, i + 9)
        line = rest
        sub(/^["`]+/, "", rest)
        tok = rest
        sub(/[[:space:]()"`,;].*$/, "", tok)
        if (tok != "" && tok != ph) { hit = 1; exit 0 }
      }
    }
    END { if (hit) exit 0; exit 1 }
  ' "$file"
}

eval_instructions() {
  local b slug rendered folder d file id name idcount existing dir is_real_rc
  INSTR_STATUS=""; INSTR_NEXT=""; INSTR_MISSING=""; INSTR_EMPTY=""; INSTR_CHANGED=""
  INSTR_UNKNOWN=""; INSTR_OK=""; INSTR_NOFOLDER=""; INSTR_SYMLINK=""
  INSTR_PLACEHOLDER_FILL=""; INSTR_PLACEHOLDER_KEEP=""; INSTR_PLACEHOLDER_NEXT=""
  INSTR_BAD_JSON=0; INSTR_AWK_ERR=0
  MATCHED=""; FOLDER_NOTES=""; FOLDER_STRAY=""; AMBIG_ROLES=""
  if [ "$BOTS_OK" != 1 ]; then
    INSTR_STATUS="unknown"; INSTR_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  if ! BOT_ROWS=$(bot_rows); then
    INSTR_STATUS="unknown"; INSTR_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  for dir in "$HOME"/.orca/bots/*; do
    [ -d "$dir" ] || [ -L "$dir" ] || continue
    d="${dir%/}"
    folder=$(basename "$d")
    if [ -L "$d" ]; then
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot folder is a symlink; never written)"$'\n'
      continue
    fi
    if [ ! -r "$d" ] || [ ! -x "$d" ]; then
      INSTR_BAD_JSON=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot folder cannot be read or searched; never written)"$'\n'
      continue
    fi
    if [ ! -e "$d/bot.json" ] && [ ! -L "$d/bot.json" ]; then
      FOLDER_STRAY="${FOLDER_STRAY}${folder}"$'\n'
      continue
    fi
    if [ ! -f "$d/bot.json" ] || [ ! -r "$d/bot.json" ]; then
      INSTR_BAD_JSON=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (no readable bot.json; never written)"$'\n'
      continue
    fi
    if ! id=$(jq -r '.id // .botId // empty' "$d/bot.json" 2>/dev/null); then
      INSTR_BAD_JSON=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot.json is not valid JSON; never written)"$'\n'
      continue
    fi
    if [ -z "$id" ]; then
      INSTR_BAD_JSON=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (no bot id in bot.json; never written)"$'\n'
      continue
    fi
    if ! name=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v id="$id" '$1 == id { print $2; exit }'); then
      INSTR_AWK_ERR=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (could not match bot id ${id} with awk; never written)"$'\n'
      continue
    fi
    if ! idcount=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v id="$id" '$1 == id { c++ } END { print c + 0 }'); then
      INSTR_AWK_ERR=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (could not count bot id ${id} with awk; never written)"$'\n'
      continue
    fi
    if [ "$idcount" = 0 ]; then
      FOLDER_NOTES="${FOLDER_NOTES}leftover|${folder}|unknown (leftover folder: bot id ${id} is not in orca bot list; never written)"$'\n'
      continue
    fi
    if [ -z "$name" ]; then
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot id ${id} has no name in orca bot list; never written)"$'\n'
      continue
    fi
    slug=$(role_slug "$name") || slug=""
    if [ -z "$slug" ]; then
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot ${name} is not one of the ten factory roles; never written)"$'\n'
      continue
    fi
    if is_ambig_role "$slug"; then
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (another folder also matches role ${name}; never written)"$'\n'
      continue
    fi
    if ! existing=$(matched_folder "$slug"); then
      INSTR_AWK_ERR=1
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (could not read the matched folder list with awk; never written)"$'\n'
      continue
    fi
    if [ -n "$existing" ] && [ "$existing" != "$folder" ]; then
      if ! MATCHED=$(printf '%s\n' "$MATCHED" | awk -F '|' -v r="$slug" '$1 != r { print }'); then INSTR_AWK_ERR=1; fi
      AMBIG_ROLES="${AMBIG_ROLES}${slug}"$'\n'
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${existing}|unknown (multiple folders match role ${name}; never written)"$'\n'
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (multiple folders match role ${name}; never written)"$'\n'
      continue
    fi
    if [ -n "$MATCHED" ]; then
      MATCHED="${MATCHED}"$'\n'"${slug}|${folder}|${d}"
    else
      MATCHED="${slug}|${folder}|${d}"
    fi
  done
  for b in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation" "Installer"; do
    slug=$(role_slug "$b") || continue
    rendered="${SF}/bots-rendered/${slug}/SOUL.md"
    if is_ambig_role "$slug"; then
      INSTR_UNKNOWN="${INSTR_UNKNOWN}${b}|multiple bot folders match this role; nothing written"$'\n'
      continue
    fi
    if ! folder=$(matched_folder "$slug") || ! d=$(matched_dir "$slug"); then
      INSTR_AWK_ERR=1
      continue
    fi
    if [ -z "$folder" ]; then
      INSTR_NOFOLDER="${INSTR_NOFOLDER}${b}|no bot folder matched by the id in bot.json; nothing written"$'\n'
      continue
    fi
    file="${d}/SOUL.md"
    if [ ! -r "$rendered" ]; then
      INSTR_UNKNOWN="${INSTR_UNKNOWN}${b}|rendered file is missing or unreadable: ${rendered}"$'\n'
      continue
    fi
    if [ -L "$file" ]; then
      INSTR_SYMLINK="${INSTR_SYMLINK}${slug}|${b}|${folder}|${file}"$'\n'
      continue
    fi
    if [ ! -e "$file" ]; then
      INSTR_MISSING="${INSTR_MISSING}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
      continue
    fi
    if [ ! -r "$file" ]; then
      INSTR_UNKNOWN="${INSTR_UNKNOWN}${b}|bot SOUL.md is unreadable: ${file}"$'\n'
      continue
    fi
    if [ ! -s "$file" ]; then
      INSTR_EMPTY="${INSTR_EMPTY}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
      continue
    fi
    if [ "$slug" = "architect" ] && grep -qF '<factory-lead-bot-id>' "$file" 2>/dev/null; then
      if [ -n "$LEAD_ID" ]; then
        if cmp -s "$rendered" "$file"; then
          INSTR_PLACEHOLDER_FILL="${INSTR_PLACEHOLDER_FILL}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
        else
          INSTR_PLACEHOLDER_KEEP="${INSTR_PLACEHOLDER_KEEP}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
        fi
      elif cmp -s "$rendered" "$file"; then
        INSTR_PLACEHOLDER_NEXT="${INSTR_PLACEHOLDER_NEXT}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
      else
        INSTR_CHANGED="${INSTR_CHANGED}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
      fi
    elif cmp -s <(render_expected "$rendered") "$file"; then
      INSTR_OK="${INSTR_OK}${slug}|${b}|${folder}|${file}"$'\n'
    elif [ "$slug" = "architect" ] && [ -z "$LEAD_ID" ]; then
      is_real_id_architect "$file" "$rendered"; is_real_rc=$?
      if [ "$is_real_rc" = 0 ]; then
        INSTR_OK="${INSTR_OK}${slug}|${b}|${folder}|${file}"$'\n'
      elif [ "$is_real_rc" = 1 ]; then
        INSTR_CHANGED="${INSTR_CHANGED}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
      else
        INSTR_AWK_ERR=1
      fi
    else
      INSTR_CHANGED="${INSTR_CHANGED}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
    fi
  done
  if [ "$INSTR_AWK_ERR" = 1 ] || [ -n "$INSTR_UNKNOWN" ] || [ -n "$AMBIG_ROLES" ] || [ "$INSTR_BAD_JSON" = 1 ]; then
    INSTR_STATUS="unknown"; INSTR_NEXT="check the files and Orca bot list, then run setup again"
  elif [ -n "$INSTR_MISSING" ] || [ -n "$INSTR_EMPTY" ] || [ -n "$INSTR_CHANGED" ] || [ -n "$INSTR_NOFOLDER" ] || [ -n "$INSTR_SYMLINK" ] || [ -n "$INSTR_PLACEHOLDER_FILL" ] || [ -n "$INSTR_PLACEHOLDER_KEEP" ] || [ -n "$INSTR_PLACEHOLDER_NEXT" ]; then
    INSTR_STATUS="not done"
    if [ -n "$INSTR_PLACEHOLDER_NEXT" ] && [ -z "$INSTR_MISSING$INSTR_EMPTY$INSTR_CHANGED$INSTR_NOFOLDER$INSTR_SYMLINK$INSTR_PLACEHOLDER_FILL$INSTR_PLACEHOLDER_KEEP" ]; then
      INSTR_NEXT="make sure exactly one Factory Lead bot exists in Orca, then run setup again to fill <factory-lead-bot-id>"
    else
      INSTR_NEXT="confirm the bot instruction changes (or run setup again), then fix the remaining files"
    fi
  else
    INSTR_STATUS="done"; INSTR_NEXT="none"
  fi
}

print_instructions_detail() {
  local rec slug role folder file rendered msg
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file <<< "$rec"
    echo "   ${role}: done (SOUL.md matches the rendered file in ~/.orca/bots/${folder})"
  done <<< "$INSTR_OK"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r role msg <<< "$rec"
    echo "   ${role}: ${msg}"
  done <<< "$INSTR_NOFOLDER"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: missing SOUL.md in ~/.orca/bots/${folder} (would be filled from bots-rendered/${slug}/SOUL.md after confirmation)"
  done <<< "$INSTR_MISSING"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: empty SOUL.md in ~/.orca/bots/${folder} (would be filled from bots-rendered/${slug}/SOUL.md after confirmation)"
  done <<< "$INSTR_EMPTY"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: SOUL.md differs from bots-rendered/${slug}/SOUL.md"
  done <<< "$INSTR_CHANGED"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: SOUL.md still holds <factory-lead-bot-id> and otherwise matches bots-rendered/${slug}/SOUL.md (would fill it after confirmation, with a backup)"
  done <<< "$INSTR_PLACEHOLDER_FILL"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: SOUL.md has other changes and still holds <factory-lead-bot-id> (would replace only the placeholder after confirmation, keeping the rest, with a backup)"
  done <<< "$INSTR_PLACEHOLDER_KEEP"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   ${role}: <factory-lead-bot-id> remains in SOUL.md; next: make sure exactly one Factory Lead bot exists in Orca, then run setup again"
  done <<< "$INSTR_PLACEHOLDER_NEXT"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file <<< "$rec"
    echo "   ${role}: SOUL.md is a symlink at ${file}; never written"
  done <<< "$INSTR_SYMLINK"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r role msg <<< "$rec"
    echo "   ${role}: unknown (${msg})"
  done <<< "$INSTR_UNKNOWN"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r _ folder msg <<< "$rec"
    echo "   bot folder ${folder}: ${msg}"
  done <<< "$FOLDER_NOTES"
  while IFS= read -r folder; do
    [ -n "$folder" ] || continue
    echo "   bot folder ${folder}: stray folder with no bot.json; skipped, never written"
  done <<< "$FOLDER_STRAY"
}

run_step_instructions() {
  local n_miss n_chg n_phfill n_phkeep fill_ok=0 ok=0 rec list slug role folder file rendered
  local hidden total view_cmd full_diff
  eval_instructions
  echo "3. Bot instructions: ${INSTR_STATUS}"
  echo "   next: ${INSTR_NEXT}"
  if [ "$BOTS_OK" != 1 ]; then
    echo "   unknown: ${BOTS_ERR:-could not read orca bot list --json}, so no bot folder can be matched and nothing is written"
    return 0
  fi
  print_instructions_detail
  n_miss=$(printf '%s' "${INSTR_MISSING}${INSTR_EMPTY}" | grep -c . || true)
  n_chg=$(printf '%s' "$INSTR_CHANGED" | grep -c . || true)
  n_phfill=$(printf '%s' "$INSTR_PLACEHOLDER_FILL" | grep -c . || true)
  n_phkeep=$(printf '%s' "$INSTR_PLACEHOLDER_KEEP" | grep -c . || true)
  if [ "$DRY" = 1 ]; then
    [ "$n_miss" = 0 ] || echo "   dry run: would fill ${n_miss} missing or empty SOUL.md file(s) from bots-rendered/ after confirmation"
    [ "$n_phfill" = 0 ] || echo "   dry run: would fill <factory-lead-bot-id> in ${n_phfill} Architect SOUL.md file(s) after confirmation, with a backup"
    [ "$n_phkeep" = 0 ] || echo "   dry run: would replace only <factory-lead-bot-id> in ${n_phkeep} changed Architect SOUL.md file(s) after confirmation, keeping the rest, with a backup"
    [ "$n_chg" = 0 ] || echo "   dry run: would show a diff and ask before replacing ${n_chg} changed SOUL.md file(s); a backup would be made under ${SF}/backups/setup-<timestamp>/<folder>/SOUL.md and --yes never replaces changed instructions"
    return 0
  fi
  if [ "$n_miss" -gt 0 ]; then
    if [ "$YES" = 1 ]; then
      fill_ok=1
    elif can_prompt; then
      ask_yes_no "   Fill ${n_miss} missing or empty bot instruction file(s) from bots-rendered?" && fill_ok=1
    else
      echo "   not filling missing or empty instruction files without a terminal or --yes"
    fi
    if [ "$fill_ok" = 1 ]; then
      for list in "$INSTR_MISSING" "$INSTR_EMPTY"; do
        while IFS= read -r rec; do
          [ -n "$rec" ] || continue
          IFS='|' read -r slug role folder file rendered <<< "$rec"
          if write_soul_atomic "$file" "$rendered" fill; then
            echo "   filled ${role}: ${file}"
          else
            echo "   could not write ${role}: ${file}" >&2
          fi
        done <<< "$list"
      done
    fi
  fi
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    ok=0
    if [ "$YES" = 1 ]; then
      ok=1
    elif can_prompt; then
      if ask_yes_no "   Fill <factory-lead-bot-id> in ${role} SOUL.md with the Factory Lead id? A backup of the old file is kept first."; then ok=1; else echo "   left ${role} unchanged"; fi
    else
      echo "   left ${role} unchanged: no terminal for confirmation"
    fi
    if [ "$ok" = 1 ]; then
      if backup_soul "$file" "$folder"; then
        if write_soul_atomic "$file" "$rendered" fill; then
          echo "   filled <factory-lead-bot-id> in ${role}: ${file} (backup: ${BACKUP_PATH})"
        else
          echo "   could not write ${role}: ${file}" >&2
        fi
      else
        echo "   could not back up ${role}; leaving it unchanged" >&2
      fi
    fi
  done <<< "$INSTR_PLACEHOLDER_FILL"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   diff for ${role} (current to placeholder filled, first 40 lines):"
    full_diff=$(diff -u -L "${HOME}/.orca/bots/${folder}/SOUL.md" -L "${HOME}/.orca/bots/${folder}/SOUL.md (placeholder filled)" "$file" <(sed "s|<factory-lead-bot-id>|${LEAD_ESC}|g" "$file") 2>/dev/null || true)
    total=$(printf '%s\n' "$full_diff" | wc -l | tr -d ' ')
    printf '%s\n' "$full_diff" | head -n 40
    if [ "$total" -gt 40 ]; then
      hidden=$((total - 40))
      echo "   (${hidden} more diff lines not shown; see all of it with: diff -u '${file}' <(sed 's|<factory-lead-bot-id>|${LEAD_ID}|g' '${file}'))"
    fi
    ok=0
    if [ "$YES" = 1 ]; then
      echo "   leaving changed ${role} unchanged: --yes never replaces changed bot instructions"
    elif can_prompt; then
      if ask_yes_no "   Replace only <factory-lead-bot-id> in changed ${role} SOUL.md with the Factory Lead id, keeping the rest? A backup of the old file is kept first."; then ok=1; else echo "   left changed ${role} unchanged"; fi
    else
      echo "   left changed ${role} unchanged: no terminal for confirmation"
    fi
    if [ "$ok" = 1 ]; then
      if backup_soul "$file" "$folder"; then
        if write_soul_atomic "$file" "$rendered" placeholder; then
          echo "   replaced only <factory-lead-bot-id> in ${role}: ${file} (kept the other content; backup: ${BACKUP_PATH})"
        else
          echo "   could not write ${role}: ${file}" >&2
        fi
      else
        echo "   could not back up ${role}; leaving it unchanged" >&2
      fi
    fi
  done <<< "$INSTR_PLACEHOLDER_KEEP"
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    echo "   diff for ${role} (current to rendered, first 40 lines):"
    full_diff=$(diff -u -L "${HOME}/.orca/bots/${folder}/SOUL.md" -L "bots-rendered/${slug}/SOUL.md" "$file" <(render_expected "$rendered") 2>/dev/null || true)
    total=$(printf '%s\n' "$full_diff" | wc -l | tr -d ' ')
    printf '%s\n' "$full_diff" | head -n 40
    if [ "$total" -gt 40 ]; then
      hidden=$((total - 40))
      if [ -n "$LEAD_ID" ]; then
        view_cmd="diff -u '${file}' <(sed 's|<factory-lead-bot-id>|${LEAD_ID}|g' '${rendered}')"
      else
        view_cmd="diff -u '${file}' '${rendered}'"
      fi
      echo "   (${hidden} more diff lines not shown; see all of it with: ${view_cmd})"
    fi
    if [ "$slug" = "architect" ] && [ -z "$LEAD_ID" ] && architect_holds_real_id "$file" "$rendered"; then
      echo "   not replacing changed ${role}: it holds a real bot id where <factory-lead-bot-id> goes; set exactly one Factory Lead bot in Orca or update it by hand"
    elif [ "$YES" = 1 ]; then
      echo "   leaving changed ${role} unchanged: --yes never replaces changed bot instructions"
    elif can_prompt; then
      if ask_yes_no "   Replace changed ${role} SOUL.md with the rendered file? A backup of the old file is kept first."; then
        if backup_soul "$file" "$folder"; then
          if write_soul_atomic "$file" "$rendered" fill; then
            echo "   replaced ${role}: ${file} (backup: ${BACKUP_PATH})"
          else
            echo "   could not write ${role}: ${file}" >&2
          fi
        else
          echo "   could not back up ${role}; leaving it unchanged" >&2
        fi
      else
        echo "   left changed ${role} unchanged"
      fi
    else
      echo "   left changed ${role} unchanged: no terminal for confirmation"
    fi
  done <<< "$INSTR_CHANGED"
  eval_instructions
}

# ---- step 4: models ----
policy_key_for_role() {
  case "$1" in
    "Factory Lead") printf '%s\n' factory-lead;;
    "Architect") printf '%s\n' architect;;
    "Spec Validator") printf '%s\n' spec-validator;;
    "Developer") printf '%s\n' developer;;
    "QA Validator") printf '%s\n' qa-validator;;
    "PR Maintenance") printf '%s\n' pr-maintenance;;
    "Code Reviewer") printf '%s\n' code-reviewer;;
    "Lightweight Triage") printf '%s\n' triage;;
    "Complex Escalation") printf '%s\n' escalation;;
    *) return 1;;
  esac
}
eval_models() {
  local role key count bot_id entry agent model rec has agent_rec model_rec rec_bot state
  MODELS_ROWS=""; MODELS_SETTABLE=""
  MODELS_UNKNOWN_ROLES=""; MODELS_UNFILLED_KEYS=""; MODELS_STALE_ROLES=""; MODELS_MISSING_RECORDS=""
  if ! bare_sf_default; then
    MODELS_STATUS="unknown"
    MODELS_NEXT="run setup against ~/.orca/software-factory to set the bot models"
    return 0
  fi
  if [ "$STATE_BAD" = 1 ]; then
    MODELS_STATUS="unknown"
    MODELS_NEXT="fix or move ${STATE_FILE}, then run setup again"
    return 0
  fi
  for role in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation"; do
    key=$(policy_key_for_role "$role") || continue
    count="0"; bot_id=""
    if [ "$BOTS_OK" = 1 ]; then
      count=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v n="$role" '$2 == n { c++ } END { print c + 0 }') || count="err"
      if [ "$count" = 1 ]; then
        bot_id=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v n="$role" '$2 == n { print $1; exit }') || bot_id=""
      fi
    fi
    if [ "$BOTS_OK" != 1 ] || [ "$count" != 1 ] || [ -z "$bot_id" ]; then
      MODELS_UNKNOWN_ROLES="${MODELS_UNKNOWN_ROLES}${role}"$'\n'
      MODELS_ROWS="${MODELS_ROWS}bot_unknown|${role}|${key}|||||"$'\n'
      continue
    fi
    if ! entry=$(policy_model "$key"); then
      MODELS_UNFILLED_KEYS="${MODELS_UNFILLED_KEYS}${key}"$'\n'
      MODELS_ROWS="${MODELS_ROWS}unfilled|${role}|${key}|||||"$'\n'
      continue
    fi
    agent_for_model "$entry"; agent="$AFM_AGENT"; model="$AFM_MODEL"
    rec=$(read_state | jq -c --arg k "$key" '.models[$k] // null' 2>/dev/null) || rec="null"
    has=$(printf '%s' "$rec" | jq -r 'if type == "object" and (.agent | type) == "string" and (.model | type) == "string" and ((.agent | length) > 0) and ((.model | length) > 0) then "yes" else "no" end' 2>/dev/null) || has="no"
    rec_bot=$(printf '%s' "$rec" | jq -r 'if type == "object" and (.botId | type) == "string" then .botId else empty end' 2>/dev/null) || rec_bot=""
    agent_rec=""; model_rec=""
    if [ "$has" = yes ]; then
      agent_rec=$(printf '%s' "$rec" | jq -r '.agent' 2>/dev/null) || agent_rec=""
      model_rec=$(printf '%s' "$rec" | jq -r '.model' 2>/dev/null) || model_rec=""
    fi
    if [ "$has" != yes ] || [ -z "$rec_bot" ] || [ "$rec_bot" != "$bot_id" ]; then
      if printf '%s\n' "$MODELS_FAILED" | grep -qxF -- "$role"; then
        state="failed"
        MODELS_STALE_ROLES="${MODELS_STALE_ROLES}${role}"$'\n'
        MODELS_ROWS="${MODELS_ROWS}${state}|${role}|${key}|${agent}|${model}|${agent_rec}|${model_rec}|${rec_bot}|${bot_id}"$'\n'
      else
        state="record_unknown"
        MODELS_MISSING_RECORDS="${MODELS_MISSING_RECORDS}${role}"$'\n'
        MODELS_SETTABLE="${MODELS_SETTABLE}${role}|${key}|${agent}|${model}|${bot_id}"$'\n'
        MODELS_ROWS="${MODELS_ROWS}${state}|${role}|${key}|${agent}|${model}|${agent_rec}|${model_rec}|${rec_bot}|${bot_id}"$'\n'
      fi
      continue
    fi
    if [ "$agent_rec" = "$agent" ] && [ "$model_rec" = "$model" ]; then
      MODELS_ROWS="${MODELS_ROWS}done|${role}|${key}|${agent}|${model}|${agent_rec}|${model_rec}|${rec_bot}|${bot_id}"$'\n'
    else
      MODELS_STALE_ROLES="${MODELS_STALE_ROLES}${role}"$'\n'
      MODELS_SETTABLE="${MODELS_SETTABLE}${role}|${key}|${agent}|${model}|${bot_id}"$'\n'
      MODELS_ROWS="${MODELS_ROWS}stale|${role}|${key}|${agent}|${model}|${agent_rec}|${model_rec}|${rec_bot}|${bot_id}"$'\n'
    fi
  done
  if [ -n "$MODELS_UNKNOWN_ROLES" ] || [ -n "$MODELS_MISSING_RECORDS" ]; then
    MODELS_STATUS="unknown"
    if [ -n "$MODELS_UNKNOWN_ROLES" ]; then
      MODELS_NEXT="fix step 2 (Bots) so exactly one bot exists for each role, then run setup again"
    else
      MODELS_NEXT="run setup at a terminal or with --yes to set the bot models"
    fi
  elif [ -n "$MODELS_UNFILLED_KEYS" ] || [ -n "$MODELS_STALE_ROLES" ]; then
    MODELS_STATUS="not done"
    if [ -n "$MODELS_UNFILLED_KEYS" ]; then
      first=$(printf '%s\n' "$MODELS_UNFILLED_KEYS" | sed -n '1p')
      count=$(printf '%s\n' "$MODELS_UNFILLED_KEYS" | grep -c . || true)
      if [ "$count" -gt 1 ]; then
        count=$((count - 1))
        MODELS_NEXT="fill models.${first} in intake-policy.json (and ${count} more unfilled models entries), then run setup again"
      else
        MODELS_NEXT="fill models.${first} in intake-policy.json, then run setup again"
      fi
    elif [ -n "$MODELS_FAILED" ]; then
      MODELS_NEXT="fix the orca bot set failure, then run setup again"
    else
      MODELS_NEXT="run setup again at a terminal or with --yes to set the changed bot models"
    fi
  else
    MODELS_STATUS="done"; MODELS_NEXT="none"
  fi
}
print_models_detail() {
  local state role key agent model rec_agent rec_model rec_bot bot_id
  while IFS='|' read -r state role key agent model rec_agent rec_model rec_bot bot_id; do
    [ -n "$role" ] || continue
    case "$state" in
      bot_unknown) echo "   ${role}: unknown (bot is missing or duplicated in orca bot list; fix step 2 first)";;
      unfilled) echo "   ${role}: not done (models.${key} is not filled in intake-policy.json)";;
      done) echo "   ${role}: done (agent ${agent}, model ${model})";;
      record_unknown)
        if [ -n "$rec_bot" ]; then
          echo "   ${role}: unknown (record is for bot id ${rec_bot}; orca bot list has bot id ${bot_id}; policy asks for agent ${agent}, model ${model})"
        else
          echo "   ${role}: unknown (no record with a bot id in state/setup.json; policy asks for agent ${agent}, model ${model})"
        fi;;
      failed) echo "   ${role}: not done (orca bot set failed; policy asks for agent ${agent}, model ${model})";;
      stale) echo "   ${role}: not done (record has agent ${rec_agent}, model ${rec_model}; policy asks for agent ${agent}, model ${model})";;
    esac
  done <<< "$MODELS_ROWS"
  echo "   Installer: manual choice: the Installer has no models entry in the policy; set its agent and model by hand, see docs/guide/bot-setup.md"
}
run_step_models() {
  local role key agent model bot_id out rc val do_set=0 n_set pre_status pre_next
  MODELS_FAILED=""
  eval_models
  pre_status="$MODELS_STATUS"; pre_next="$MODELS_NEXT"
  echo "4. Models: ${MODELS_STATUS}"
  echo "   next: ${MODELS_NEXT}"
  if ! bare_sf_default; then
    echo "   skipped: --sf is ${SF}, not \$HOME/.orca/software-factory, so setup would change the real bots in Orca; nothing was set"
    return 0
  fi
  if [ "$STATE_BAD" = 1 ]; then
    echo "   unknown: state file ${STATE_FILE} cannot be used (${STATE_REASON}); setup will not rewrite it and nothing was set"
    return 0
  fi
  print_models_detail
  n_set=$(printf '%s\n' "$MODELS_SETTABLE" | grep -c . || true)
  if [ "$DRY" = 1 ]; then
    echo "   dry run: would run orca bot set for ${n_set} bot(s)"
    while IFS='|' read -r role key agent model bot_id; do
      [ -n "$role" ] || continue
      echo "   dry run: would run: orca bot set --bot \"${role}\" --agent ${agent} --model ${model}"
    done <<< "$MODELS_SETTABLE"
  elif [ "$n_set" -gt 0 ]; then
    if [ "$YES" = 1 ]; then
      do_set=1
    elif can_prompt; then
      if ask_yes_no "   Set the agent and model of ${n_set} bot(s) from the policy with orca bot set?"; then do_set=1; fi
    else
      echo "   not setting bot models without a terminal or --yes"
    fi
    if [ "$do_set" = 1 ]; then
      while IFS='|' read -r role key agent model bot_id; do
        [ -n "$role" ] || continue
        out=$(rw_orca bot set --bot "$role" --agent "$agent" --model "$model" 2>&1 </dev/null); rc=$?
        if [ "$rc" = 0 ]; then
          [ -z "$out" ] || printf '%s\n' "$out"
          val=$(jq -nc --arg b "$bot_id" --arg a "$agent" --arg m "$model" --arg t "$(state_timestamp)" '{botId:$b, agent:$a, model:$m, at:$t}') || val=""
          if [ -n "$val" ] && write_state_key "models[\"${key}\"]" "$val"; then
            echo "   set ${role}: agent ${agent}, model ${model}"
          else
            echo "   set ${role}: agent ${agent}, model ${model} (could not record state in ${STATE_FILE})"
          fi
        else
          [ -z "$out" ] || printf '%s\n' "$out"
          echo "   orca bot set failed for ${role}: exited ${rc}; setup continues"
          MODELS_FAILED="${MODELS_FAILED}${role}"$'\n'
        fi
      done <<< "$MODELS_SETTABLE"
      eval_models
    fi
  fi
  if [ "$MODELS_STATUS" != "$pre_status" ] || [ "$MODELS_NEXT" != "$pre_next" ]; then
    echo "   models are now ${MODELS_STATUS}"
    echo "   next: ${MODELS_NEXT}"
  fi
}

# ---- step 5: automations ----
AUTOMATION_ROWS='Factory intake sweep|*/10 * * * *|bin/sweep.sh intake|prompts/intake-sweep.txt
Factory health sweep|*/30 * * * *|bin/sweep.sh health|prompts/health-sweep.txt
Factory idea sweep|*/30 * * * *|bin/sweep.sh ideas|prompts/idea-sweep.txt
Factory approval sweep|* * * * *|bin/sweep.sh approvals|prompts/approval-sweep.txt
Factory score summary|0 9 * * 1|bin/sweep.sh score-summary|prompts/score-summary-sweep.txt'
read_automations() {
  local out rc names
  AUT_NAMES=""; AUT_OK=0; AUT_ERR=""
  out=$(ro_orca automations list --json 2>/dev/null); rc=$?
  if [ "$rc" != 0 ] || [ -z "$out" ]; then
    AUT_ERR="could not read automations from orca automations list --json"
    return 1
  fi
  if ! names=$(printf '%s' "$out" | jq -r '
    if type != "object" then error("bad") else
      (if ((.result.automations? // null) | type) == "array" then .result.automations else (.result // null) end)
      | if type == "array" then .[]? | select(type == "object" and (.name | type) == "string") | .name else error("bad") end
    end
  ' 2>/dev/null); then
    AUT_ERR="could not read automations from orca automations list --json"
    return 1
  fi
  AUT_NAMES="$names"; AUT_OK=1
  return 0
}
eval_automations() {
  local name trigger pre prompt_rel
  AUT_MISSING=""
  if ! bare_sf_default; then
    AUT_STATUS="unknown"
    AUT_NEXT="run setup against ~/.orca/software-factory to create the scheduled sweeps"
    return 0
  fi
  if [ "$STATE_BAD" = 1 ]; then
    AUT_STATUS="unknown"
    AUT_NEXT="fix or move ${STATE_FILE}, then run setup again"
    return 0
  fi
  if [ "$AUT_OK" != 1 ]; then
    AUT_STATUS="unknown"; AUT_NEXT="check the Orca CLI and automations list, then run setup again"
    return 0
  fi
  while IFS='|' read -r name trigger pre prompt_rel; do
    [ -n "$name" ] || continue
    if ! printf '%s\n' "$AUT_NAMES" | grep -qxF -- "$name"; then
      AUT_MISSING="${AUT_MISSING}${name}"$'\n'
    fi
  done <<< "$AUTOMATION_ROWS"
  if [ -z "$AUT_MISSING" ]; then
    AUT_STATUS="done"; AUT_NEXT="none"
  elif printf '%s\n' "$AUT_MISSING" | grep -qxF -- "Factory approval sweep"; then
    AUT_STATUS="not done"
    if [ "$YES" = 1 ]; then
      if printf '%s\n' "$AUT_MISSING" | grep -vxF -- "Factory approval sweep" | grep -q .; then
        AUT_NEXT="run setup again without --yes at a terminal and answer the question to create the Factory approval sweep; the other missing scheduled sweeps need a terminal yes or --yes"
      else
        AUT_NEXT="run setup again without --yes at a terminal and answer the question to create the Factory approval sweep"
      fi
    elif printf '%s\n' "$AUT_MISSING" | grep -vxF -- "Factory approval sweep" | grep -q .; then
      AUT_NEXT="run setup at a terminal and answer the question to create the Factory approval sweep; the other missing scheduled sweeps need a terminal yes or --yes"
    else
      AUT_NEXT="run setup at a terminal and answer the question to create the Factory approval sweep"
    fi
  else
    AUT_STATUS="not done"; AUT_NEXT="create the missing scheduled sweeps with setup at a terminal or with --yes"
  fi
}
print_automations_detail() {
  local name trigger pre prompt_rel
  if [ "$AUT_OK" != 1 ]; then
    echo "   unknown: ${AUT_ERR}"
  else
    while IFS='|' read -r name trigger pre prompt_rel; do
      [ -n "$name" ] || continue
      if printf '%s\n' "$AUT_NAMES" | grep -qxF -- "$name"; then
        echo "   ${name}: present"
      else
        echo "   ${name}: missing (trigger ${trigger})"
      fi
    done <<< "$AUTOMATION_ROWS"
  fi
  echo "   manual: the four event automations (Factory event: github.ci_failed, github.review_comment, linear.issue_created, linear.issue_moved), the github.pr_merged event and the GitLab webhook are created in the Orca UI; see automations/README.md; setup never creates event automations or reads or writes a webhook URL"
}
run_step_automations() {
  local name trigger pre prompt_rel prompt_path pre_path prompt_text out rc val names_list do_general=0 do_approval=0 refused="" attempted=0 lead_count general_count=0 approval_missing=0 pre_status pre_next
  if bare_sf_default && [ "$STATE_BAD" != 1 ]; then
    read_automations || true
  fi
  eval_automations
  pre_status="$AUT_STATUS"; pre_next="$AUT_NEXT"
  echo "5. Automations: ${AUT_STATUS}"
  echo "   next: ${AUT_NEXT}"
  if ! bare_sf_default; then
    echo "   skipped: --sf is ${SF}, not \$HOME/.orca/software-factory, so setup would create live sweeps in Orca; nothing was created"
    return 0
  fi
  if [ "$STATE_BAD" = 1 ]; then
    echo "   unknown: state file ${STATE_FILE} cannot be used (${STATE_REASON}); setup will not rewrite it and nothing was created"
    return 0
  fi
  print_automations_detail
  if [ "$AUT_OK" = 1 ]; then
    if printf '%s\n' "$AUT_MISSING" | grep -qxF -- "Factory approval sweep"; then approval_missing=1; fi
    names_list=""
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      [ "$name" = "Factory approval sweep" ] && continue
      general_count=$((general_count + 1))
      if [ -z "$names_list" ]; then names_list="$name"; else names_list="${names_list}, ${name}"; fi
    done <<< "$AUT_MISSING"
    if [ "$DRY" = 1 ]; then
      [ -n "$names_list" ] || names_list="none"
      echo "   dry run: would run orca automations create for: ${names_list}"
      if [ "$approval_missing" = 1 ]; then
        echo "   dry run: Factory approval sweep needs its own yes at a terminal; it runs every minute and carries out merges the owner has approved; --yes never creates it"
      fi
    else
      if [ "$general_count" -gt 0 ]; then
        if [ "$YES" = 1 ]; then
          do_general=1
        elif can_prompt; then
          if ask_yes_no "   Create the ${general_count} missing scheduled sweep(s) with orca automations create?"; then do_general=1; fi
        else
          echo "   not creating scheduled sweeps without a terminal or --yes"
        fi
      fi
      if [ "$approval_missing" = 1 ]; then
        if [ "$YES" = 1 ]; then
          echo "   not creating the Factory approval sweep: --yes never creates it; it runs every minute and carries out merges the owner has approved, so run setup again without --yes at a terminal and answer its own question"
        elif can_prompt; then
          if ask_yes_no "   Create the Factory approval sweep? It runs every minute and carries out merges the owner has approved."; then do_approval=1; fi
        else
          echo "   not creating the Factory approval sweep without a terminal: it runs every minute and carries out merges the owner has approved, so run setup at a terminal and answer its own question; --yes never creates it"
        fi
      fi
      if [ "$do_general" = 1 ] || [ "$do_approval" = 1 ]; then
        lead_count="0"
        if [ "$BOTS_OK" = 1 ]; then
          lead_count=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 == "Factory Lead" { c++ } END { print c + 0 }') || lead_count="0"
        fi
        if [ "$BOTS_OK" != 1 ]; then
          echo "   not creating scheduled sweeps: the bot list could not be read, so the number of Factory Lead bots is unknown; fix step 2 (Bots) first"
          refused=unreadable
        elif [ "$lead_count" != 1 ]; then
          echo "   not creating scheduled sweeps: exactly one Factory Lead bot is required; fix step 2 (Bots) first"
          refused=count
        else
          attempted=1
          while IFS='|' read -r name trigger pre prompt_rel; do
            [ -n "$name" ] || continue
            if [ "$name" = "Factory approval sweep" ]; then
              [ "$do_approval" = 1 ] || continue
            else
              [ "$do_general" = 1 ] || continue
            fi
            if ! printf '%s\n' "$AUT_MISSING" | grep -qxF -- "$name"; then continue; fi
            prompt_path="${SF}/${prompt_rel}"
            if [ ! -f "$prompt_path" ] || [ ! -r "$prompt_path" ]; then
              echo "   skipped ${name}: prompt file is missing or unreadable: ${prompt_path}"
              continue
            fi
            if [ -n "$pre" ]; then
              pre_path="${SF}/${pre%% *}"
              if [ ! -e "$pre_path" ]; then
                echo "   skipped ${name}: precheck file is missing: ${pre_path}"
                continue
              fi
            fi
            if ! prompt_text=$(cat "$prompt_path" 2>/dev/null); then
              echo "   skipped ${name}: could not read prompt file: ${prompt_path}"
              continue
            fi
            if [ -n "$pre" ]; then
              out=$(rw_orca automations create --name "$name" --trigger "$trigger" --bot "Factory Lead" --agent opencode --runs-in new --results-to chat --precheck "${SF}/${pre}" --precheck-timeout 600 --prompt "$prompt_text" 2>&1 </dev/null); rc=$?
            else
              out=$(rw_orca automations create --name "$name" --trigger "$trigger" --bot "Factory Lead" --agent opencode --runs-in new --results-to chat --prompt "$prompt_text" 2>&1 </dev/null); rc=$?
            fi
            if [ "$rc" = 0 ]; then
              [ -z "$out" ] || printf '%s\n' "$out"
              val=$(jq -nc --arg t "$(state_timestamp)" '{at:$t}') || val=""
              if [ -n "$val" ] && write_state_key "automations[\"${name}\"]" "$val"; then
                echo "   created scheduled sweep: ${name}"
              else
                echo "   created scheduled sweep: ${name} (could not record state in ${STATE_FILE})"
              fi
            else
              [ -z "$out" ] || printf '%s\n' "$out"
              echo "   orca automations create failed for ${name}: exited ${rc}; setup continues"
            fi
          done <<< "$AUTOMATION_ROWS"
        fi
      fi
    fi
  fi
  if [ "$attempted" = 1 ]; then
    if read_automations; then :; fi
    eval_automations
  fi
  if [ "$refused" = unreadable ]; then
    AUT_STATUS="unknown"
    AUT_NEXT="check the Orca CLI and bot list so setup can confirm one Factory Lead bot, then run setup again"
  elif [ "$refused" = count ]; then
    AUT_STATUS="not done"
    AUT_NEXT="fix step 2 (Bots) so exactly one Factory Lead bot exists, then run setup again"
  fi
  if [ "$AUT_STATUS" != "$pre_status" ] || [ "$AUT_NEXT" != "$pre_next" ]; then
    echo "   automations are now ${AUT_STATUS}"
    echo "   next: ${AUT_NEXT}"
  fi
}

# ---- step 6: first dry run ----
eval_first_dry_run() {
  local result reason
  DRY_BAD_SCRIPTS=""
  if ! bare_sf_default; then
    DRY_STATUS="unknown"
    DRY_NEXT="run setup against ~/.orca/software-factory to run the first dry run"
    return 0
  fi
  if [ "$STATE_BAD" = 1 ]; then
    DRY_STATUS="unknown"
    DRY_NEXT="fix or move ${STATE_FILE}, then run setup again"
    return 0
  fi
  if [ ! -f "$SF/bin/watchdog.sh" ] || [ ! -x "$SF/bin/watchdog.sh" ]; then
    if [ ! -f "$SF/bin/watchdog.sh" ]; then reason="missing"; else reason="not executable"; fi
    DRY_BAD_SCRIPTS="${DRY_BAD_SCRIPTS}bin/watchdog.sh --dry|${reason}|${SF}/bin/watchdog.sh"$'\n'
  fi
  if [ ! -f "$SF/bin/recover.sh" ] || [ ! -x "$SF/bin/recover.sh" ]; then
    if [ ! -f "$SF/bin/recover.sh" ]; then reason="missing"; else reason="not executable"; fi
    DRY_BAD_SCRIPTS="${DRY_BAD_SCRIPTS}bin/recover.sh --dry|${reason}|${SF}/bin/recover.sh"$'\n'
  fi
  if [ ! -f "$SF/precheck-intake.sh" ] || [ ! -x "$SF/precheck-intake.sh" ]; then
    if [ ! -f "$SF/precheck-intake.sh" ]; then reason="missing"; else reason="not executable"; fi
    DRY_BAD_SCRIPTS="${DRY_BAD_SCRIPTS}precheck-intake.sh|${reason}|${SF}/precheck-intake.sh"$'\n'
  fi
  result=$(read_state | jq -r '.dryRun.result // empty' 2>/dev/null || true)
  if [ -n "$DRY_BAD_SCRIPTS" ]; then
    DRY_STATUS="not done"
    DRY_NEXT="fix the dry-run scripts in ${SF}, then run setup again"
  elif [ "$result" = "pass" ]; then
    DRY_STATUS="done"; DRY_NEXT="none"
  else
    DRY_STATUS="not done"; DRY_NEXT="run the first dry run with setup at a terminal or with --yes"
  fi
}
run_step_first_dry_run() {
  local label reason path cmd_out cmd_rc w_rc="" r_rc="" p_rc="" w_ok=0 r_ok=0 p_ok=0 do_run=0 val pre_status pre_next
  eval_first_dry_run
  pre_status="$DRY_STATUS"; pre_next="$DRY_NEXT"
  echo "6. First dry run: ${DRY_STATUS}"
  echo "   next: ${DRY_NEXT}"
  if ! bare_sf_default; then
    echo "   skipped: --sf is ${SF}, not \$HOME/.orca/software-factory, so the installed dry-run scripts would read the wrong install; nothing was run"
  elif [ "$STATE_BAD" = 1 ]; then
    echo "   unknown: state file ${STATE_FILE} cannot be used (${STATE_REASON}); setup will not rewrite it and nothing was run"
  elif [ -n "$DRY_BAD_SCRIPTS" ]; then
    while IFS='|' read -r label reason path; do
      [ -n "$label" ] || continue
      echo "   ${label}: fail (${reason}: ${path})"
    done <<< "$DRY_BAD_SCRIPTS"
  fi
  if [ "$DRY" = 1 ]; then
    if bare_sf_default && [ "$STATE_BAD" != 1 ] && [ "$DRY_STATUS" != "done" ]; then
      echo "   dry run: would run: bash bin/watchdog.sh --dry, bash bin/recover.sh --dry, bash precheck-intake.sh"
    fi
  elif bare_sf_default && [ "$STATE_BAD" != 1 ] && [ "$DRY_STATUS" != "done" ]; then
    if [ "$YES" = 1 ]; then
      do_run=1
    elif can_prompt; then
      if ask_yes_no "   Run the first dry run now (bin/watchdog.sh --dry, bin/recover.sh --dry, precheck-intake.sh)?"; then do_run=1; fi
    else
      echo "   not running the first dry run without a terminal or --yes"
    fi
    if [ "$do_run" = 1 ]; then
      if [ ! -f "$SF/bin/watchdog.sh" ] || [ ! -x "$SF/bin/watchdog.sh" ]; then
        echo "   bin/watchdog.sh --dry: fail (missing or not executable: ${SF}/bin/watchdog.sh)"
      else
        cmd_out=$(cd "$SF" && bash "$SF/bin/watchdog.sh" --dry 2>&1 </dev/null); cmd_rc=$?
        [ -z "$cmd_out" ] || printf '%s\n' "$cmd_out"
        if [ "$cmd_rc" = 0 ]; then
          w_ok=1; w_rc=0
          echo "   bin/watchdog.sh --dry: exit ${cmd_rc}, pass"
        else
          w_rc=$cmd_rc
          echo "   bin/watchdog.sh --dry: exit ${cmd_rc}, fail"
        fi
      fi
      if [ ! -f "$SF/bin/recover.sh" ] || [ ! -x "$SF/bin/recover.sh" ]; then
        echo "   bin/recover.sh --dry: fail (missing or not executable: ${SF}/bin/recover.sh)"
      else
        cmd_out=$(cd "$SF" && bash "$SF/bin/recover.sh" --dry 2>&1 </dev/null); cmd_rc=$?
        [ -z "$cmd_out" ] || printf '%s\n' "$cmd_out"
        if [ "$cmd_rc" = 0 ]; then
          r_ok=1; r_rc=0
          echo "   bin/recover.sh --dry: exit ${cmd_rc}, pass"
        else
          r_rc=$cmd_rc
          echo "   bin/recover.sh --dry: exit ${cmd_rc}, fail"
        fi
      fi
      if [ ! -f "$SF/precheck-intake.sh" ] || [ ! -x "$SF/precheck-intake.sh" ]; then
        echo "   precheck-intake.sh: fail (missing or not executable: ${SF}/precheck-intake.sh)"
      else
        cmd_out=$(cd "$SF" && bash "$SF/precheck-intake.sh" 2>&1 </dev/null); cmd_rc=$?
        [ -z "$cmd_out" ] || printf '%s\n' "$cmd_out"
        if [ "$cmd_rc" = 0 ] || [ "$cmd_rc" = 1 ]; then
          p_ok=1; p_rc=$cmd_rc
          echo "   precheck-intake.sh: exit ${cmd_rc}, pass"
        else
          p_rc=$cmd_rc
          echo "   precheck-intake.sh: exit ${cmd_rc}, fail"
        fi
      fi
      if [ "$w_ok" = 1 ] && [ "$r_ok" = 1 ] && [ "$p_ok" = 1 ]; then
        val=$(jq -nc --arg t "$(state_timestamp)" --argjson w "$w_rc" --argjson r "$r_rc" --argjson p "$p_rc" '{at:$t, result:"pass", watchdog:$w, recover:$r, precheckIntake:$p}') || val=""
        if [ -n "$val" ] && write_state_key "dryRun" "$val"; then
          echo "   first dry run: pass"
        else
          echo "   first dry run: pass (could not record state in ${STATE_FILE})"
        fi
      else
        echo "   first dry run: fail; next: fix the reported error, then run setup again"
      fi
      eval_first_dry_run
    fi
  fi
  if [ "$DRY_STATUS" != "$pre_status" ] || [ "$DRY_NEXT" != "$pre_next" ]; then
    echo "   the first dry run is now ${DRY_STATUS}"
    echo "   next: ${DRY_NEXT}"
  fi
}

# ---- step 7: optional dashboard plugin ----
read_dashboard_state() {
  local out rc matches ver
  DASH_VERSION=""
  if ! command -v orca >/dev/null 2>&1; then
    DASH_STATUS="no-orca"
    return 0
  fi
  out=$(ro_orca plugin list --json 2>/dev/null); rc=$?
  if [ "$rc" != 0 ] || ! printf '%s' "$out" | jq -e '.result.plugins | type == "array"' >/dev/null 2>&1; then
    DASH_STATUS="unreadable"
    return 0
  fi
  if ! matches=$(printf '%s' "$out" | jq -r '[.result.plugins[]? | select(type == "object" and .pluginKey == "pstonesudol.software-factory")] | length' 2>/dev/null); then
    DASH_STATUS="unreadable"
    return 0
  fi
  case "$matches" in
    ''|*[!0-9]*) DASH_STATUS="unreadable"; return 0;;
  esac
  if [ "$matches" -gt 0 ]; then
    ver=$(printf '%s' "$out" | jq -r '[.result.plugins[]? | select(type == "object" and .pluginKey == "pstonesudol.software-factory") | ((.version // "") | tostring)] | first // ""' 2>/dev/null) || ver=""
    [ -n "$ver" ] || ver="unknown"
    DASH_VERSION="$ver"
    DASH_STATUS="installed"
  else
    DASH_STATUS="absent"
  fi
  return 0
}
install_dashboard() {
  DASH_OUT=$(orca plugin install pstonesudol/orca-software-factory-plugin 2>&1 </dev/null); DASH_RC=$?
}
run_step_dashboard() {
  local do_install=0
  if [ "$DRY" = 1 ]; then
    echo "7. Dashboard (optional): not checked because this is a dry run"
    echo "   dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin"
    return 0
  fi
  read_dashboard_state
  case "$DASH_STATUS" in
    installed)
      echo "7. Dashboard (optional): installed (${DASH_VERSION})"
      echo "   update: run orca plugin update pstonesudol.software-factory at a terminal; setup never updates it"
      ;;
    no-orca)
      echo "7. Dashboard (optional): unknown"
      echo "   skipped: orca is not on PATH, so the dashboard was not checked or installed"
      ;;
    unreadable)
      echo "7. Dashboard (optional): unknown"
      echo "   skipped: could not read orca plugin list --json, so the dashboard was not checked or installed"
      ;;
    absent)
      if [ "$YES" = 1 ]; then
        do_install=1
      elif can_prompt; then
        if ask_yes_no "   Install the latest released dashboard plugin with orca plugin install pstonesudol/orca-software-factory-plugin now?"; then
          do_install=1
        fi
      fi
      if [ "$do_install" = 1 ]; then
        install_dashboard
        case "$DASH_RC" in
          0)
            [ -z "$DASH_OUT" ] || printf '%s\n' "$DASH_OUT"
            echo "7. Dashboard (optional): installed"
            ;;
          3)
            echo "7. Dashboard (optional): not installed"
            [ -z "$DASH_OUT" ] || printf '%s\n' "$DASH_OUT"
            echo "Read what the dashboard is allowed to do. If you agree, run the command above yourself. Setup never approves it."
            ;;
          *)
            echo "7. Dashboard (optional): not installed"
            [ -z "$DASH_OUT" ] || printf '%s\n' "$DASH_OUT"
            echo "   dashboard install failed: orca plugin install exited ${DASH_RC}; setup continues"
            ;;
        esac
      else
        echo "7. Dashboard (optional): not installed"
        if [ "$YES" != 1 ] && can_prompt; then
          echo "   skipped: run orca plugin install pstonesudol/orca-software-factory-plugin later to install the dashboard"
        else
          echo "   skipped: no terminal and no --yes; run orca plugin install pstonesudol/orca-software-factory-plugin later to install the dashboard"
        fi
      fi
      ;;
  esac
}

echo "orca-factory setup: $SF"
check_state_file
if [ "$STATE_BAD" = 1 ]; then
  echo "setup: cannot use state file ${STATE_FILE}: ${STATE_REASON}."
  echo "   setup will not rewrite that file and will not set bot models, create scheduled sweeps or run the first dry run while it is unusable."
  echo "   next: ${STATE_NEXT}"
fi
if TEAMS=$(jq -r '[.repositories[]? | .team | select(type == "string" and length > 0)] | unique[]' "$P" 2>/dev/null); then
  TEAMS_OK=1
else
  TEAMS=""; TEAMS_OK=0
fi
if read_bots; then
  if BOT_ROWS=$(bot_rows) && resolve_lead; then :; else BOTS_JSON=""; BOTS_OK=0; BOT_ROWS=""; LEAD_ID=""; LEAD_ESC=""; fi
fi
run_step_labels
run_step_bots
run_step_instructions
run_step_models
run_step_automations
run_step_first_dry_run
run_step_dashboard

if [ "$DRY" = 1 ]; then
  if [ "$OFFLINE" = 1 ]; then
    echo "dry run: would run: bash \"$HERE/doctor.sh\" --offline --sf \"$SF\""
  else
    echo "dry run: would run: bash \"$HERE/doctor.sh\" --sf \"$SF\""
  fi
  DRY_LEFT=0
  [ "$LABEL_STATUS" = "done" ] || DRY_LEFT=1
  [ "$BOTS_STATUS" = "done" ] || DRY_LEFT=1
  [ "$INSTR_STATUS" = "done" ] || DRY_LEFT=1
  [ "$MODELS_STATUS" = "done" ] || DRY_LEFT=1
  [ "$AUT_STATUS" = "done" ] || DRY_LEFT=1
  [ "$DRY_STATUS" = "done" ] || DRY_LEFT=1
  [ "$DRY_LEFT" = 0 ] && exit 0
  exit 1
fi

echo
echo "== setup/doctor.sh"
if [ "$OFFLINE" = 1 ]; then
  DOC_OUT=$(bash "$HERE/doctor.sh" --offline --sf "$SF" 2>&1); DOC_RC=$?
else
  DOC_OUT=$(bash "$HERE/doctor.sh" --sf "$SF" 2>&1); DOC_RC=$?
fi
printf '%s\n' "$DOC_OUT"
DOCTOR_FAILS=$(printf '%s\n' "$DOC_OUT" | grep '^FAIL  ' || true)
if [ "$DOC_RC" != 0 ] && [ -z "$DOCTOR_FAILS" ]; then
  DOCTOR_FAILS="setup/doctor.sh exited ${DOC_RC}"
fi

LEFT=""
[ "$LABEL_STATUS" = "done" ] || LEFT="${LEFT}- 1. Labels: ${LABEL_STATUS}; next: ${LABEL_NEXT}"$'\n'
[ "$BOTS_STATUS" = "done" ] || LEFT="${LEFT}- 2. Bots: ${BOTS_STATUS}; next: ${BOTS_NEXT}"$'\n'
[ "$INSTR_STATUS" = "done" ] || LEFT="${LEFT}- 3. Bot instructions: ${INSTR_STATUS}; next: ${INSTR_NEXT}"$'\n'
[ "$MODELS_STATUS" = "done" ] || LEFT="${LEFT}- 4. Models: ${MODELS_STATUS}; next: ${MODELS_NEXT}"$'\n'
[ "$AUT_STATUS" = "done" ] || LEFT="${LEFT}- 5. Automations: ${AUT_STATUS}; next: ${AUT_NEXT}"$'\n'
[ "$DRY_STATUS" = "done" ] || LEFT="${LEFT}- 6. First dry run: ${DRY_STATUS}; next: ${DRY_NEXT}"$'\n'
if [ -n "$FOLDER_NOTES" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r _ folder msg <<< "$rec"
    LEFT="${LEFT}- bot folder ${folder}: ${msg}"$'\n'
  done <<< "$FOLDER_NOTES"
fi
if [ -n "$BOT_DUP_ALL" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    name=$(printf '%s' "$rec" | awk -F '\t' '{ print $1 }') || name="unknown"
    count=$(printf '%s' "$rec" | awk -F '\t' '{ print $2 }') || count="unknown"
    LEFT="${LEFT}- duplicate bot name: ${name} (${count} bots)"$'\n'
  done <<< "$BOT_DUP_ALL"
fi
if [ -n "$INSTR_PLACEHOLDER_FILL" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    LEFT="${LEFT}- ${role}: <factory-lead-bot-id> remains in ${file}; next: confirm filling it from the Factory Lead id, with a backup, or fill it by hand"$'\n'
  done <<< "$INSTR_PLACEHOLDER_FILL"
fi
if [ -n "$INSTR_PLACEHOLDER_KEEP" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    LEFT="${LEFT}- ${role}: <factory-lead-bot-id> remains in ${file}; next: confirm replacing only the placeholder, with a backup, or fill it by hand"$'\n'
  done <<< "$INSTR_PLACEHOLDER_KEEP"
fi
if [ -n "$INSTR_PLACEHOLDER_NEXT" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    LEFT="${LEFT}- ${role}: <factory-lead-bot-id> remains in ${file}; next: make sure exactly one Factory Lead bot exists in Orca, then run setup again (or fill it by hand)"$'\n'
  done <<< "$INSTR_PLACEHOLDER_NEXT"
fi
if [ -n "$INSTR_CHANGED" ] && [ -z "$LEAD_ID" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file rendered <<< "$rec"
    [ "$slug" = "architect" ] || continue
    grep -qF '<factory-lead-bot-id>' "$file" 2>/dev/null || continue
    LEFT="${LEFT}- ${role}: <factory-lead-bot-id> remains in ${file}; next: resolve the changed Architect SOUL.md and make sure exactly one Factory Lead bot exists in Orca, then run setup again (or fill it by hand)"$'\n'
  done <<< "$INSTR_CHANGED"
fi
if [ -n "$INSTR_SYMLINK" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    IFS='|' read -r slug role folder file <<< "$rec"
    LEFT="${LEFT}- ${role}: SOUL.md is a symlink at ${file}; never written"$'\n'
  done <<< "$INSTR_SYMLINK"
fi
if [ -n "$DOCTOR_FAILS" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    LEFT="${LEFT}- doctor: ${rec}"$'\n'
  done <<< "$DOCTOR_FAILS"
fi
echo
echo "What is left:"
if [ -n "$LEFT" ]; then
  printf '%s' "$LEFT"
else
  echo "  nothing"
fi
if [ -n "$LEFT" ] || [ "$DOC_RC" != 0 ]; then exit 1; fi
exit 0
