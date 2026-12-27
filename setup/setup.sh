#!/bin/bash
# setup/setup.sh [--dry-run] [--yes] [--sf DIR] [--offline] [-h|--help]
# Guided first-time setup after orca-factory install: checks Linear labels, Orca bots and bot instructions,
# offers the optional dashboard plugin without approving or updating it, does the parts it can after a yes and reports what is left.
# It never sets enabled or turns on merging, never calls orca bot create or orca bot set, and never reads a token or Orca's private database.
#   --dry-run   print the steps and what it would do, prompt for nothing and write nothing
#   --yes       accept the yes/no prompts (never replaces changed bot instructions)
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
usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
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
    *) echo "setup: blocked orca call: $*" >&2; return 99;;
  esac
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
echo "4. Models: not done, see docs/guide/bot-setup.md"
echo "5. Automations: not done, see automations/README.md and docs/guide/how-it-runs.md"
echo "6. First dry run: not done, see setup/INSTALL.md section 7"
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
  [ "$DRY_LEFT" = 0 ] || exit 1
  # Steps 4 to 6 are always not done in part 1, so a dry run exits 1 just like a real run.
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
LEFT="${LEFT}- 4. Models: not done, see docs/guide/bot-setup.md"$'\n'
LEFT="${LEFT}- 5. Automations: not done, see automations/README.md and docs/guide/how-it-runs.md"$'\n'
LEFT="${LEFT}- 6. First dry run: not done, see setup/INSTALL.md section 7"$'\n'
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
