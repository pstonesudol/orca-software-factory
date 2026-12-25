#!/bin/bash
# setup/setup.sh [--dry-run] [--yes] [--sf DIR] [--offline] [-h|--help]
# Guided first-time setup after orca-factory install: checks Linear labels, Orca bots and bot instructions,
# does the parts it can after a yes, and reports what is left. It never sets enabled or turns on merging,
# never calls orca bot create or orca bot set, and never reads a token or Orca's private database.
#   --dry-run   print the steps and what it would do, prompt for nothing and write nothing
#   --yes       accept the yes/no prompts (never replaces changed bot instructions)
#   --sf DIR    use another install folder (default ~/.orca/software-factory)
#   --offline   pass --offline to setup/doctor.sh at the end
# Exit 0 = every step is done, 1 = anything is left (including a doctor FAIL), 2 = usage or read error.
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

# ---- read-only Orca allow-list: the only two reads this command can make ----
ro_orca() {
  case "$*" in
    "bot list"|"bot list --json") orca "$@";;
    "linear team labels --team "*" --json") orca "$@";;
    *) echo "setup: blocked orca call: $*" >&2; return 99;;
  esac
}

TEAMS=""
BOTS_JSON=""; BOTS_OK=0; BOT_ROWS=""
LEAD_ID=""; LEAD_ESC=""
STAMP=""
LABEL_STATUS=""; LABEL_NEXT=""; LABEL_DETAIL=""
BOTS_STATUS=""; BOTS_NEXT=""; BOT_MISSING=""; BOT_DUP_ALL=""
INSTR_STATUS=""; INSTR_NEXT=""; INSTR_MISSING=""; INSTR_EMPTY=""; INSTR_CHANGED=""
INSTR_UNKNOWN=""; INSTR_OK=""; INSTR_NOFOLDER=""; PLACEHOLDER_REMAINS=""; INSTR_SYMLINK=""
MATCHED=""; FOLDER_NOTES=""; AMBIG_ROLES=""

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
  out=$(ro_orca bot list --json 2>/dev/null); rc=$?
  if [ "$rc" != 0 ] || ! printf '%s' "$out" | jq -e '.result.bots | type == "array"' >/dev/null 2>&1; then
    BOTS_JSON=""; BOTS_OK=0
    return 1
  fi
  BOTS_JSON="$out"; BOTS_OK=1
  return 0
}
resolve_lead() { # fill LEAD_ID only when exactly one Factory Lead bot exists
  local count id
  LEAD_ID=""; LEAD_ESC=""
  [ "$BOTS_OK" = 1 ] || return 0
  count=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 == "Factory Lead" { c++ } END { print c + 0 }')
  [ "$count" = 1 ] || return 0
  id=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 == "Factory Lead" { print $1; exit }')
  [ -n "$id" ] || return 0
  LEAD_ID="$id"
  LEAD_ESC=$(printf '%s' "$LEAD_ID" | sed -e 's/[\\|&]/\\&/g')
}
render_expected() { # RENDERED_FILE -> rendered content with the Factory Lead id filled when resolved
  if [ -n "$LEAD_ESC" ]; then
    sed "s|<factory-lead-bot-id>|$LEAD_ESC|g" "$1"
  else
    cat "$1"
  fi
}
file_mode() { # FILE -> octal mode, empty when stat fails
  stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null || true
}
write_soul_atomic() { # DEST RENDERED fill|placeholder -> write temp in same folder, keep mode, then mv
  local dest=$1 rendered=$2 mode=$3 dir base tmp oldmode
  dir=$(dirname "$dest"); base=$(basename "$dest")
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
  if [ -e "$dest" ] && [ ! -L "$dest" ]; then
    oldmode=$(file_mode "$dest")
    if [ -n "$oldmode" ]; then chmod "$oldmode" "$tmp" 2>/dev/null || true; fi
  fi
  if ! mv -f "$tmp" "$dest"; then rm -f -- "$tmp"; TMP_FILE=""; return 1; fi
  TMP_FILE=""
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
  while IFS= read -r team; do
    [ -n "$team" ] || continue
    LABEL_TEAM_COUNT=$((LABEL_TEAM_COUNT + 1))
    out=$(ro_orca linear team labels --team "$team" --json 2>/dev/null); rc=$?
    if [ "$rc" != 0 ] || ! printf '%s' "$out" | jq -e '.result.labels | type == "array"' >/dev/null 2>&1; then
      LABEL_ANY_UNKNOWN=1; LABEL_ALL_DONE=0
      LABEL_DETAIL="${LABEL_DETAIL}   team ${team}: unknown (could not read labels with orca)"$'\n'
      continue
    fi
    labels=$(printf '%s' "$out" | jq -r '.result.labels[]? | select(type == "object") | (.name // empty)')
    miss=""
    for l in agent-ready needs-human plan-approval-required aspirational security idea spec-ready approve-split approve-project merge-approval-required auto-merge-ok install-approved install-approval-required; do
      printf '%s\n' "$labels" | grep -qxF -- "$l" || miss="${miss} $l"
    done
    if [ -z "$miss" ]; then
      LABEL_DETAIL="${LABEL_DETAIL}   all thirteen labels exist in team ${team}"$'\n'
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
  local b c
  BOT_MISSING=""; BOT_DUP_ALL=""; BOT_DUP_REQUIRED=0
  if [ "$BOTS_OK" != 1 ]; then
    BOTS_STATUS="unknown"; BOTS_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  BOT_ROWS=$(bot_rows)
  for b in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation" "Installer"; do
    c=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v n="$b" '$2 == n { c++ } END { print c + 0 }')
    if [ "$c" = 0 ]; then BOT_MISSING="${BOT_MISSING}${b}"$'\n'; fi
    if [ "$c" -gt 1 ]; then BOT_DUP_REQUIRED=1; fi
  done
  BOT_DUP_ALL=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' '$2 != "" { c[$2]++ } END { for (n in c) if (c[n] > 1) print n "\t" c[n] }' | LC_ALL=C sort)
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
    echo "   unknown: could not read bots from orca bot list --json"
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
      name=$(printf '%s' "$rec" | awk -F '\t' '{ print $1 }')
      count=$(printf '%s' "$rec" | awk -F '\t' '{ print $2 }')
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
      if [ "$BOTS_OK" = 1 ]; then resolve_lead; else LEAD_ID=""; LEAD_ESC=""; fi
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
matched_folder() { printf '%s' "$MATCHED" | awk -F '|' -v r="$1" '$1 == r { print $2; exit }'; }
matched_dir() { printf '%s' "$MATCHED" | awk -F '|' -v r="$1" '$1 == r { print $3; exit }'; }
is_ambig_role() { printf '%s\n' "$AMBIG_ROLES" | grep -qxF -- "$1"; }

eval_instructions() {
  local b slug rendered folder d file id name idcount existing dir
  INSTR_STATUS=""; INSTR_NEXT=""; INSTR_MISSING=""; INSTR_EMPTY=""; INSTR_CHANGED=""
  INSTR_UNKNOWN=""; INSTR_OK=""; INSTR_NOFOLDER=""; PLACEHOLDER_REMAINS=""; INSTR_SYMLINK=""
  INSTR_BAD_JSON=0
  MATCHED=""; FOLDER_NOTES=""; AMBIG_ROLES=""
  if [ "$BOTS_OK" != 1 ]; then
    INSTR_STATUS="unknown"; INSTR_NEXT="check the Orca CLI and bot list, then run setup again"
    return 0
  fi
  BOT_ROWS=$(bot_rows)
  for dir in "$HOME"/.orca/bots/*; do
    [ -d "$dir" ] || [ -L "$dir" ] || continue
    d="${dir%/}"
    folder=$(basename "$d")
    if [ -L "$d" ]; then
      FOLDER_NOTES="${FOLDER_NOTES}unmatched|${folder}|unknown (bot folder is a symlink; never written)"$'\n'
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
    name=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v id="$id" '$1 == id { print $2; exit }')
    idcount=$(printf '%s\n' "$BOT_ROWS" | awk -F '\t' -v id="$id" '$1 == id { c++ } END { print c + 0 }')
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
    existing=$(matched_folder "$slug")
    if [ -n "$existing" ] && [ "$existing" != "$folder" ]; then
      MATCHED=$(printf '%s\n' "$MATCHED" | awk -F '|' -v r="$slug" '$1 != r { print }')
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
    folder=$(matched_folder "$slug"); d=$(matched_dir "$slug")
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
    if cmp -s "$rendered" "$file" || cmp -s <(render_expected "$rendered") "$file"; then
      INSTR_OK="${INSTR_OK}${slug}|${b}|${folder}|${file}"$'\n'
    else
      INSTR_CHANGED="${INSTR_CHANGED}${slug}|${b}|${folder}|${file}|${rendered}"$'\n'
    fi
  done
  d=$(matched_dir architect)
  if [ -n "$d" ] && [ -f "${d}/SOUL.md" ]; then
    if grep -qF '<factory-lead-bot-id>' "${d}/SOUL.md" 2>/dev/null; then
      PLACEHOLDER_REMAINS="${PLACEHOLDER_REMAINS}Architect SOUL.md still holds <factory-lead-bot-id>: ${d}/SOUL.md"$'\n'
    elif printf '%s' "$INSTR_CHANGED" | grep -q '^architect|'; then
      PLACEHOLDER_REMAINS="${PLACEHOLDER_REMAINS}Architect SOUL.md has changed content that setup did not replace; <factory-lead-bot-id> is left for you: ${d}/SOUL.md"$'\n'
    fi
  fi
  if [ -n "$INSTR_UNKNOWN" ] || [ -n "$AMBIG_ROLES" ] || [ "$INSTR_BAD_JSON" = 1 ]; then
    INSTR_STATUS="unknown"; INSTR_NEXT="check the files and Orca bot list, then run setup again"
  elif [ -n "$INSTR_MISSING" ] || [ -n "$INSTR_EMPTY" ] || [ -n "$INSTR_CHANGED" ] || [ -n "$INSTR_NOFOLDER" ] || [ -n "$INSTR_SYMLINK" ]; then
    INSTR_STATUS="not done"; INSTR_NEXT="confirm the bot instruction changes (or run setup again), then fix the remaining files"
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
    IFS='|' read -r kind folder msg <<< "$rec"
    echo "   bot folder ${folder}: ${msg}"
  done <<< "$FOLDER_NOTES"
}

run_step_instructions() {
  local n_miss n_chg fill_ok=0 rec list slug role folder file rendered bdir timestamp
  eval_instructions
  echo "3. Bot instructions: ${INSTR_STATUS}"
  echo "   next: ${INSTR_NEXT}"
  if [ "$BOTS_OK" != 1 ]; then
    echo "   unknown: could not read orca bot list --json, so no bot folder can be matched and nothing is written"
    return 0
  fi
  print_instructions_detail
  n_miss=$(printf '%s' "${INSTR_MISSING}${INSTR_EMPTY}" | grep -c . || true)
  n_chg=$(printf '%s' "$INSTR_CHANGED" | grep -c . || true)
  if [ "$DRY" = 1 ]; then
    [ "$n_miss" = 0 ] || echo "   dry run: would fill ${n_miss} missing or empty SOUL.md file(s) from bots-rendered/ after confirmation"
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
    echo "   diff for ${role} (first 40 lines):"
    diff -u -L "bots-rendered/${slug}/SOUL.md" -L "${HOME}/.orca/bots/${folder}/SOUL.md" <(render_expected "$rendered") "$file" 2>/dev/null | head -n 40 || true
    if [ "$YES" = 1 ]; then
      echo "   leaving changed ${role} unchanged: --yes never replaces changed bot instructions"
    elif can_prompt; then
      if ask_yes_no "   Replace changed ${role} SOUL.md with the rendered file? A backup of the old file is kept first."; then
        if [ -z "$STAMP" ]; then STAMP=$(date -u +%Y%m%dT%H%M%SZ); fi
        timestamp="$STAMP"
        bdir="${SF}/backups/setup-${timestamp}/${folder}"
        if mkdir -p "$bdir" && cp "$file" "${bdir}/SOUL.md"; then
          if write_soul_atomic "$file" "$rendered" fill; then
            echo "   replaced ${role}: ${file} (backup: ${bdir}/SOUL.md)"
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

echo "orca-factory setup: $SF"
TEAMS=$(jq -r '[.repositories[]? | .team | select(type == "string" and length > 0)] | unique[]' "$P" 2>/dev/null)
if read_bots; then BOT_ROWS=$(bot_rows); resolve_lead; fi
run_step_labels
run_step_bots
run_step_instructions
echo "4. Models: not done, see docs/guide/bot-setup.md"
echo "5. Automations: not done, see automations/README.md and docs/guide/how-it-runs.md"
echo "6. First dry run: not done, see setup/INSTALL.md section 7"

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
    IFS='|' read -r kind folder msg <<< "$rec"
    LEFT="${LEFT}- bot folder ${folder}: ${msg}"$'\n'
  done <<< "$FOLDER_NOTES"
fi
if [ -n "$BOT_DUP_ALL" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    name=$(printf '%s' "$rec" | awk -F '\t' '{ print $1 }')
    count=$(printf '%s' "$rec" | awk -F '\t' '{ print $2 }')
    LEFT="${LEFT}- duplicate bot name: ${name} (${count} bots)"$'\n'
  done <<< "$BOT_DUP_ALL"
fi
if [ -n "$PLACEHOLDER_REMAINS" ]; then
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    LEFT="${LEFT}- ${rec}"$'\n'
  done <<< "$PLACEHOLDER_REMAINS"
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
