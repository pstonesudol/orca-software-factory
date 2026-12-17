#!/bin/bash
# setup/init.sh: install this template into ~/.orca/software-factory with your project values filled in.
#
# It never asks for a token or password, and it refuses any value that looks like one: gh and orca keep their own sign-ins.
# It does not touch your Orca bot folders; rendered SOUL.md files go to <target>/bots-rendered/ for you to copy.
# The installed scripts assume the target is $HOME/.orca/software-factory. SF_TARGET exists for tests only.
#
# Values (environment variables, or answer the prompts when run in a terminal):
#   PROJECT_NAME      display name of the project, also the key in intake-policy.json     e.g. "My App"
#   GITHUB_REPO       owner/repo of the code repository                                    e.g. acme/my-app
#   TEAM              Linear team key                                                      e.g. ENG
#   CHECKOUT_PATH     absolute path of the local checkout of the repository
#   LINEAR_WORKSPACE  Linear workspace slug (the part of your Linear URL)
#   CHECKS_RE         REQUIRED. Regex of the CI check names the merge queue waits for, e.g. '^(build|test)'.
#                     List your check names with: gh pr checks <a recent PR number>
#   PROJECT_SLUG      optional, lowercase name used in file names (default: the repo name)
#   FACTORY_LEAD_BOT_ID  optional, the Orca bot id of your Factory Lead (used in the Architect template)
# add-repo: append one project in the same workspace to an existing policy.
# Options: --dry-run (print the plan, write nothing), --force (replace an existing install, old files go to backups/).
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${SF_TARGET:-$HOME/.orca/software-factory}"
SNAP="$TARGET/snapshot"
DRY=0; FORCE=0; ADD=0
usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    add-repo) ADD=1;;
    --dry-run) DRY=1;; --force) FORCE=1;; -h|--help) usage; exit 0;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2;;
  esac; shift
done

# ---- required tools (presence only; nothing is signed in or configured here) ----
MISSING=0
for c in jq git gh orca sed; do command -v "$c" >/dev/null 2>&1 || { echo "missing required command: $c" >&2; MISSING=1; }; done
if command -v shasum >/dev/null 2>&1; then SHA="shasum -a 256"
elif command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"
else echo "missing required command: shasum or sha256sum" >&2; MISSING=1
fi
[ $MISSING = 0 ] || exit 1
# Forge layer (bin/forge.sh): only this call, forge-github.sh, the gh shim and nodash.sh run gh.
. "$HERE/bin/forge.sh"
cr_auth_check >/dev/null 2>&1 || echo "note: gh is not signed in. Run 'gh auth login' yourself before you enable the factory; this script never handles tokens." >&2

# ---- values ----
ask() { # VAR "prompt" [default]
  local v="${!1:-}"
  if [ -z "$v" ] && [ -t 0 ]; then read -r -p "$2${3:+ [$3]}: " v; v="${v:-${3:-}}"; fi
  [ -n "$v" ] || { echo "missing value: $1 ($2)" >&2; MISSINGV=1; return; }
  printf -v "$1" '%s' "$v"
}
MISSINGV=0
ask PROJECT_NAME "Project name (display name)"
ask GITHUB_REPO "GitHub repository (owner/repo)"
ask TEAM "Linear team key"
ask CHECKOUT_PATH "Absolute path of the local checkout"
ask LINEAR_WORKSPACE "Linear workspace slug"
ask CHECKS_RE "Regex of the CI check names the merge queue must wait for (list them with: gh pr checks <recent PR number>)"
[ $MISSINGV = 0 ] || exit 1

# refuse anything that looks like a credential, in any value
# Only real secret SHAPES are refused (long token bodies, private key headers), never ordinary names such as task-manager or desk-app.
SECRET_RE='(^|[^A-Za-z0-9])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|lin_(api|oauth)_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,})|-----BEGIN [A-Z ]*PRIVATE KEY-----|[Bb]earer [A-Za-z0-9._~+/=-]{16,}'
for v in "$PROJECT_NAME" "$GITHUB_REPO" "$TEAM" "$CHECKOUT_PATH" "$LINEAR_WORKSPACE" "$CHECKS_RE" "${PROJECT_SLUG:-}" "${FACTORY_LEAD_BOT_ID:-}"; do
  if printf '%s' "$v" | grep -Eq "$SECRET_RE"; then echo "refusing: a value looks like a secret. This script never needs a token." >&2; exit 1; fi
done
echo "$GITHUB_REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || { echo "GITHUB_REPO must look like owner/repo" >&2; exit 1; }
echo "$TEAM" | grep -Eq '^[A-Za-z0-9]+$' || { echo "TEAM must be a Linear team key such as ENG" >&2; exit 1; }
case "$CHECKOUT_PATH" in /*) ;; *) echo "CHECKOUT_PATH must be an absolute path" >&2; exit 1;; esac
[ -d "$CHECKOUT_PATH" ] || [ "${SF_SKIP_CHECKS:-0}" = 1 ] || { echo "CHECKOUT_PATH is not a directory: $CHECKOUT_PATH" >&2; exit 1; }
OWNER="${GITHUB_REPO%%/*}"; REPO="${GITHUB_REPO##*/}"
PROJECT_SLUG="${PROJECT_SLUG:-$(echo "$REPO" | tr 'A-Z' 'a-z')}"
FACTORY_LEAD_BOT_ID="${FACTORY_LEAD_BOT_ID:-<factory-lead-bot-id>}"

[[ "$PROJECT_SLUG" =~ ^[a-z0-9_][a-z0-9_.-]*$ ]] || { echo "invalid PROJECT_SLUG" >&2; exit 1; }
jq -en --arg name "$PROJECT_NAME" --arg re "$CHECKS_RE" '
  ($name|test("[[:cntrl:]]")|not) and ($re|length>0) and (""|test($re)|type=="boolean")
' >/dev/null || { echo "invalid PROJECT_NAME or CHECKS_RE" >&2; exit 1; }

# Pass data as JSON arguments, including regex backslashes and quoted names.
POLICY="$TARGET/intake-policy.json"
block=$(jq -nc --arg path "$CHECKOUT_PATH" --arg github "$GITHUB_REPO" --arg slug "$PROJECT_SLUG" \
  --arg team "$TEAM" --arg checksRe "$CHECKS_RE" \
  '{ $path, $github, $slug, $team, $checksRe, baseBranch:"main", requiredCheckCount:2 }') || exit 1
write_policy() {
  local file
  file=$(mktemp "$TARGET/.policy.XXXXXX") || return 1
  printf '%s\n' "$1" > "$file" && mv "$file" "$POLICY" || { rm -f "$file"; return 1; }
}

# ---- placeholder substitution (longest tokens first) ----
esc() { printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'; }
render() { # SRC DST
  sed -e "s|~/Code/<repo-checkout>|$(esc "$CHECKOUT_PATH")|g" \
      -e "s|<path-to-checkout>|$(esc "$CHECKOUT_PATH")|g" \
      -e "s|<github-owner>/<repo>|$(esc "$GITHUB_REPO")|g" \
      -e "s|<github-owner>|$(esc "$OWNER")|g" \
      -e "s|<project-slug>|$(esc "$PROJECT_SLUG")|g" \
      -e "s|<repo>|$(esc "$REPO")|g" \
      -e "s|<Project Name>|$(esc "$PROJECT_NAME")|g" \
      -e "s|<TEAM>|$(esc "$TEAM")|g" \
      -e "s|<linear-workspace-slug>|$(esc "$LINEAR_WORKSPACE")|g" \
      -e "s|<linear-workspace>|$(esc "$LINEAR_WORKSPACE")|g" \
      -e "s|<factory-lead-bot-id>|$(esc "$FACTORY_LEAD_BOT_ID")|g" \
      "$1" > "$2"
}

# ---- plan ----
echo "Target:           $TARGET"
echo "Project:          $PROJECT_NAME ($GITHUB_REPO, Linear team $TEAM, workspace $LINEAR_WORKSPACE)"
echo "Checkout:         $CHECKOUT_PATH"
echo "Required checks:  $CHECKS_RE"
if [ "$ADD" = 1 ]; then
  [ "$FORCE" = 0 ] || { echo "add-repo does not accept --force" >&2; exit 2; }
  [ -f "$POLICY" ] || { echo "run setup/init.sh first" >&2; exit 1; }
  updated=$(jq -e --arg p "$PROJECT_NAME" --arg w "$LINEAR_WORKSPACE" --argjson b "$block" '
    if .linear.workspace != $w then error("Linear workspace does not match")
    elif (.repositories|type!="object" or length==0) then error("invalid repositories")
    elif (.repositories|has($p)) or (.linear.projects|index($p)) or (.linear.excludedProjects|index($p))
      then error("project already exists or is excluded")
    elif any(.repositories[]; (.slug // (if (.forge//"github")=="gitlab" then (.project|split("/")[-1]|ascii_downcase) else (.github|split("/")[-1]|ascii_downcase) end)) == $b.slug
      or ((.forge//"github")=="github" and (.github|ascii_downcase) == ($b.github|ascii_downcase))) then error("duplicate repository or slug")
    else .repositories[$p]=$b | .linear.projects += [$p]
      | .linear.teams |= (if index($b.team) then . else . + [$b.team] end)
    end' "$POLICY") || exit 1
  if [ "$DRY" = 1 ]; then echo "dry run: would append to $POLICY. Nothing written."; exit 0; fi
  write_policy "$updated" || exit 1
  echo "Added $PROJECT_NAME to $POLICY"
  exit 0
fi
if [ $DRY = 1 ]; then   # a dry run changes nothing at all, also when an install already exists
  if [ -f "$TARGET/intake-policy.json" ] && [ $FORCE = 1 ]; then
    echo "dry run: an install exists. --force would move its files into $TARGET/backups/init-<timestamp>/ and install bin/ shim/ prechecks, PLAYBOOK.md, intake-policy.json (enabled false), prompts/, scorers/ and bots-rendered/. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  elif [ -f "$TARGET/intake-policy.json" ]; then
    echo "dry run: an install already exists, so a real run would refuse without --force. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  else
    echo "dry run: would install bin/ shim/ prechecks, PLAYBOOK.md, intake-policy.json (enabled false), prompts/, scorers/ and bots-rendered/ into $TARGET. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  fi
  exit 0
fi
if [ -f "$TARGET/intake-policy.json" ] && [ $FORCE = 0 ]; then
  echo "refusing: $TARGET/intake-policy.json already exists. Use --force to replace it (old files are moved to $TARGET/backups/)." >&2; exit 1
fi

# ---- install ----
STAMP=$(date -u +%Y%m%dT%H%M%SZ); BK="$TARGET/backups/init-$STAMP"
mkdir -p "$TARGET"/{bin,shim,state/claims,state/locks,logs,tmp,prompts,scorers,bots-rendered,backups}
keep() { [ -e "$1" ] && { mkdir -p "$BK/$(dirname "${1#$TARGET/}")"; mv "$1" "$BK/${1#$TARGET/}"; }; return 0; }
keep "$SNAP"
snap() { # REL_PATH - mirror the just-installed file into the snapshot
  mkdir -p "$SNAP/$(dirname "$1")"
  cp "$TARGET/$1" "$SNAP/$1" || exit 1
}
inst() { # SRC DST_RELATIVE_TO_TARGET [exe]
  keep "$TARGET/$2"; mkdir -p "$(dirname "$TARGET/$2")"
  if [ "${3:-}" = exe ]; then
    cp "$HERE/$1" "$TARGET/$2" && chmod +x "$TARGET/$2" || exit 1
  else
    render "$HERE/$1" "$TARGET/$2" || exit 1
  fi
  snap "$2"
}
for f in "$HERE"/bin/*.sh; do inst "bin/$(basename "$f")" "bin/$(basename "$f")" exe; done
for f in "$HERE"/shim/*; do inst "shim/$(basename "$f")" "shim/$(basename "$f")" exe; done
for f in "$HERE"/prechecks/*.sh; do inst "prechecks/$(basename "$f")" "$(basename "$f")" exe; done
inst docs/PLAYBOOK.md PLAYBOOK.md
initial=$(jq --arg p "$PROJECT_NAME" --arg w "$LINEAR_WORKSPACE" --argjson b "$block" '
  .linear.workspace=$w | .linear.projects=[$p] | .linear.teams=[$b.team] | .repositories={($p):$b}
' "$HERE/policy/intake-policy.example.json") || exit 1
keep "$POLICY"
write_policy "$initial" || exit 1
for f in "$HERE"/automations/*.txt; do inst "automations/$(basename "$f")" "prompts/$(basename "$f")"; done
inst automations/create-automations.sh prompts/create-automations.sh exe
for d in "$HERE"/ofs/scorers/*/; do n=$(basename "$d"); inst "ofs/scorers/$n/scorer.md" "scorers/$n/scorer.md"; done
for d in "$HERE"/bots/*/; do n=$(basename "$d"); inst "bots/$n/SOUL.md" "bots-rendered/$n/SOUL.md"; done

TC=$(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)
MF=$(mktemp "${TMPDIR:-/tmp}/sf-manifest.XXXXXX") || exit 1
( set -o pipefail
  cd "$SNAP" || exit 1
  find . -type f ! -name manifest.json -print0 \
    | sort -z | while IFS= read -r -d '' f; do
        h=$($SHA "$f") || exit 1
        h=${h%% *}
        case "$h" in ""|*[!0-9a-f]*) echo "invalid checksum for $f" >&2; exit 1;; esac
        [ ${#h} -eq 64 ] || { echo "invalid checksum for $f" >&2; exit 1; }
        printf '%s\t%s\n' "$h" "${f#./}"
      done ) > "$MF" || { rm -f "$MF"; exit 1; }
jq -Rn --arg c "$TC" '
  [inputs | select(length>0) | split("\t") | {key:.[1], value:.[0]}]
  | {templateCommit:$c, files:(from_entries)}
' "$MF" > "$SNAP/manifest.json" || { rm -f "$MF"; exit 1; }
rm -f "$MF"

# ---- checks on what was installed ----
BAD=0
jq -e . "$TARGET/intake-policy.json" >/dev/null 2>&1 || { echo "installed policy is not valid JSON" >&2; BAD=1; }
for f in "$TARGET"/bin/*.sh "$TARGET"/precheck-*.sh "$TARGET"/prompts/create-automations.sh; do bash -n "$f" 2>/dev/null || { echo "syntax error: $f" >&2; BAD=1; }; done
LEFT=$(grep -rhoE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' "$TARGET/bin" "$TARGET"/precheck-*.sh "$TARGET/intake-policy.json" "$TARGET/PLAYBOOK.md" "$TARGET/prompts" "$TARGET/scorers" "$TARGET/bots-rendered" 2>/dev/null | sort -u | tr '\n' ' ')
[ -z "$LEFT" ] || { echo "unreplaced placeholders: $LEFT" >&2; BAD=1; }
echo "policy: enabled=$(jq -r .enabled "$TARGET/intake-policy.json"), merge.mode=$(jq -r .merge.mode "$TARGET/intake-policy.json"), allowBotMerge=$(jq -r .merge.allowBotMerge "$TARGET/intake-policy.json")"
echo "Remaining placeholders in the policy you must fill by hand (models, the owner approval date, excluded projects):"
grep -n '"<' "$TARGET/intake-policy.json" | sed 's/^/  /'
[ "$FACTORY_LEAD_BOT_ID" != "<factory-lead-bot-id>" ] || echo "Reminder: after you create the Factory Lead bot, put its Orca bot id where the Architect SOUL.md says <factory-lead-bot-id> ($TARGET/bots-rendered/architect/SOUL.md)."
cat <<EOF

Installed into $TARGET. The master switch is OFF. Next, in order (details in setup/INSTALL.md):
  1. Edit $TARGET/intake-policy.json: models (exact ids from 'opencode models'), excludedProjects, limits.
  2. Create the Linear labels listed in INSTALL.md and the nine Orca bots; copy each $TARGET/bots-rendered/<name>/SOUL.md into its bot folder.
  3. cd $TARGET && review and run prompts/create-automations.sh (it only creates Orca automations).
  4. Dry run: bin/watchdog.sh --dry, bin/recover.sh --dry, bin/approvals.sh --dry; run each precheck and read its exit code.
  5. Only then set "enabled": true, with merge.mode onApproval and allowBotMerge false, and drive one low-risk ticket.
EOF
[ $BAD = 0 ] || { echo "install finished with problems, see above" >&2; exit 1; }
exit 0
