#!/bin/bash
# install-fix.sh <PR|commit> [TICKET]   install one owner-approved merged fix from this template into the live factory.
#
# Run from the template checkout at the merged commit. Target: SF_TARGET (default ~/.orca/software-factory).
# The approval ticket must be passed as [TICKET] or set in INSTALL_TICKET. For a PR only the branch name may supply it;
# PR titles, PR bodies and commit messages are never trusted for the approval ticket. A PR's ticket must be linked to the
# PR (the PR URL appears in the Linear issue's attachments). The approved head SHA is recorded under
# state/install-approvals/<TICKET>.json and a different head is refused.
# Safety gate: holds the atomic state/locks/install lock for the whole install and refuses while any implementation or
# idea claim is active, while any merge-queue-<slug> (or legacy merge-queue), e2e, settings or per-PR lock is held, or
# while any recorded factory script in state/running is running, even when a compatibility number changes and
# the scan falls back to strict mode. Also re-checks claims, locks and running scripts immediately before
# setup/init.sh upgrade. A running script refusal before any file changes exits 1, names the script,
# prints no failed upgrade or rollback, and leaves no install backup. claimctl.sh claim, the intake sweep and new
# pr-<N>, merge-queue, merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock acquisitions refuse while
# the install lock is held, and an acquire re-checks the install lock after creating its directory so it yields if an
# install started in between. The install lock is refreshed while the install runs, including while its template
# suites wait for check queue slots, so a long wait does not make it stale.
# Approval gate: the Linear ticket must carry install-approved and must not carry install-approval-required.
# The fix may change only files the installer owns (template files that install into the live factory and ofs/ docs).
# Every install backs up every changed live and snapshot file plus snapshot/manifest.json to backups/install-<UTC-stamp>/,
# re-renders only the fix through setup/init.sh upgrade, runs the template test suites and the local checks, dry-runs the
# sweeps and prechecks, and rolls back on any failure. The backup path and the one-line rollback command are printed.
set -u
HERE="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)"
TARGET="${SF_TARGET:-$HOME/.orca/software-factory}"
usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }
ARG="${1:-}"
case "$ARG" in
  -h|--help) usage; exit 0;;
  "") usage >&2; exit 2;;
esac
TICKET="${2:-${INSTALL_TICKET:-}}"

refuse() { echo "install-fix: refusing: $*" >&2; exit 1; }
die() { echo "install-fix: error: $*" >&2; exit 1; }
mkdir_lock() { # DIR
  mkdir "$1" 2>/dev/null || return 1
  ( set -C; : > "$1/token" ) 2>/dev/null || return 1
  return 0
}

for c in jq git gh orca sed; do command -v "$c" >/dev/null 2>&1 || die "missing required command: $c"; done
# shellcheck disable=SC2034 # read by bin/forge.sh
FORGE_READONLY=1
. "$HERE/bin/forge.sh" || die "cannot load bin/forge.sh"
. "$HERE/setup/lib-running.sh" || die "cannot load setup/lib-running.sh"
resolve_repo() {
  local url="" repo="${INSTALL_REPO:-}"
  if [ -z "$repo" ]; then
    url=$(git -C "$HERE" remote get-url origin 2>/dev/null || true)
    case "$url" in
      https://github.com/*/*) repo=${url#https://github.com/}; repo=${repo%.git};;
      git@github.com:*/*) repo=${url#git@github.com:}; repo=${repo%.git};;
      http://github.com/*/*) repo=${url#http://github.com/}; repo=${repo%.git};;
    esac
  fi
  [ -n "$repo" ] || repo="local/current"
  printf '%s\n' "$repo"
}
[ -d "$TARGET" ] || refuse "live factory target not found: $TARGET"
[ -f "$TARGET/intake-policy.json" ] || refuse "no live factory install at $TARGET (missing intake-policy.json)"
[ -f "$TARGET/snapshot/manifest.json" ] || refuse "no install snapshot at $TARGET/snapshot (run setup/init.sh upgrade or --force first)"
[ -x "$TARGET/bin/claimctl.sh" ] || refuse "missing executable: $TARGET/bin/claimctl.sh"

# ---- 0. Take the atomic install lock for the whole run ----
LOCK_BIN="$TARGET/bin/lock.sh"
INSTALL_LOCK_OWNER=""
INSTALL_LOCK_FALLBACK=0
INSTALL_LOCK_REFRESH_PID=""
INSTALLER_PID=$$
WORK=""
installer_process_start() { # PID
  LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
INSTALLER_START=$(installer_process_start "$$")
installer_alive() { # PID START
  local pid=$1 start=$2 live
  case "$pid" in ''|*[!0-9]*) return 1;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  [ -n "$start" ] || return 0
  live=$(installer_process_start "$pid")
  [ -n "$live" ] || return 0
  [ "$live" = "$start" ]
}
refresh_install_lock() {
  if [ "${INSTALL_LOCK_FALLBACK:-0}" = 1 ]; then
    local tmp
    [ -d "$TARGET/state/locks/install" ] || return 0
    tmp=$(mktemp "$TARGET/state/locks/install/.owner.XXXXXX" 2>/dev/null) || return 0
    if printf '{"owner":"%s","since":"%s"}\n' "$INSTALL_LOCK_OWNER" "$(date -u +%FT%TZ)" > "$tmp" 2>/dev/null; then
      mv -f "$tmp" "$TARGET/state/locks/install/owner.json" 2>/dev/null || rm -f "$tmp"
    else
      rm -f "$tmp"
    fi
  elif [ -n "${INSTALL_LOCK_OWNER:-}" ] && [ -x "${LOCK_BIN:-}" ]; then
    FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" refresh install "$INSTALL_LOCK_OWNER" >/dev/null 2>&1 || true
  fi
}
start_install_lock_refresh() {
  local interval="${FACTORY_INSTALL_LOCK_REFRESH_SECONDS:-60}"
  case "$interval" in ''|*[!0-9]*|0) interval=60;; esac
  (
    trap - EXIT
    trap 'kill "${SLEEP_PID:-}" 2>/dev/null || true; exit 0' TERM INT HUP
    SLEEP_PID=""
    while installer_alive "$INSTALLER_PID" "$INSTALLER_START"; do
      sleep "$interval" &
      SLEEP_PID=$!
      wait "$SLEEP_PID" 2>/dev/null || exit 0
      installer_alive "$INSTALLER_PID" "$INSTALLER_START" || exit 0
      refresh_install_lock
    done
    exit 0
  ) &
  INSTALL_LOCK_REFRESH_PID=$!
}
stop_install_lock_refresh() {
  local p="${INSTALL_LOCK_REFRESH_PID:-}" n=0
  [ -n "$p" ] || return 0
  kill -TERM "$p" 2>/dev/null || true
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 50 ]; do
    sleep 0.1
    n=$((n + 1))
  done
  kill -KILL "$p" 2>/dev/null || true
  wait "$p" 2>/dev/null || true
  INSTALL_LOCK_REFRESH_PID=""
}
cleanup() {
  stop_install_lock_refresh
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  if [ -n "${INSTALL_LOCK_OWNER:-}" ]; then
    if [ "${INSTALL_LOCK_FALLBACK:-0}" = 1 ]; then
      rm -rf "$TARGET/state/locks/install"
    elif [ -x "${LOCK_BIN:-}" ]; then
      FACTORY_SF="$TARGET" "$LOCK_BIN" release install "$INSTALL_LOCK_OWNER" >/dev/null 2>&1 || true
    fi
  fi
}
if [ -x "$LOCK_BIN" ]; then
  if HELD=$(FACTORY_SF="$TARGET" "$LOCK_BIN" show install 2>/dev/null); then
    refuse "lock install is held by ${HELD:-unknown}"
  fi
  INSTALL_LOCK_OWNER="install-fix:$$"
  if ! FACTORY_SF="$TARGET" "$LOCK_BIN" acquire install "$INSTALL_LOCK_OWNER" >/dev/null 2>&1; then
    HELD=$(FACTORY_SF="$TARGET" "$LOCK_BIN" show install 2>/dev/null || true)
    refuse "could not acquire the install lock (held by ${HELD:-unknown})"
  fi
else
  LOCKDIR="$TARGET/state/locks/install"
  mkdir -p "$TARGET/state/locks" || die "could not create $TARGET/state/locks"
  if mkdir_lock "$LOCKDIR"; then
    INSTALL_LOCK_OWNER="install-fix:$$"
    INSTALL_LOCK_FALLBACK=1
    printf '{"owner":"%s","since":"%s"}\n' "$INSTALL_LOCK_OWNER" "$(date -u +%FT%TZ)" > "$LOCKDIR/owner.json" 2>/dev/null || true
  else
    HELD=$(jq -r .owner "$LOCKDIR/owner.json" 2>/dev/null || true)
    refuse "lock install is held by ${HELD:-unknown}"
  fi
fi
trap cleanup EXIT
start_install_lock_refresh

# ---- 1. Safety gate: no active claim, no merge, e2e, settings or per-PR lock ----
# lock_show_on_disk NAME [MAX_AGE_MIN]: ask the target lock.sh about the on-disk lock directory NAME
# itself, with no project selected. Sets LOCK_SHOW_OWNER. Returns 0 when held or the state cannot be
# read, and 1 only when lock.sh reports the documented not-held exit 1.
lock_show_on_disk() { # NAME [MAX_AGE_MIN]
  local name=$1 max=${2:-} rc=0
  LOCK_SHOW_OWNER=""
  if [ -n "$max" ]; then
    LOCK_SHOW_OWNER=$(FACTORY_SF="$TARGET" "$TARGET/bin/lock.sh" show-dir "$name" "$max" 2>/dev/null) || rc=$?
  else
    LOCK_SHOW_OWNER=$(FACTORY_SF="$TARGET" "$TARGET/bin/lock.sh" show-dir "$name" 2>/dev/null) || rc=$?
  fi
  # An older installed lock.sh does not know show-dir and exits 0 with no output. A literal ./NAME path
  # makes show use the on-disk directory directly without selecting a project on both old and new lock.sh.
  if [ "$rc" = 0 ] && [ -z "$LOCK_SHOW_OWNER" ]; then
    rc=0
    if [ -n "$max" ]; then
      LOCK_SHOW_OWNER=$(FACTORY_SF="$TARGET" "$TARGET/bin/lock.sh" show "./$name" "$max" 2>/dev/null) || rc=$?
    else
      LOCK_SHOW_OWNER=$(FACTORY_SF="$TARGET" "$TARGET/bin/lock.sh" show "./$name" 2>/dev/null) || rc=$?
    fi
  fi
  case "$rc" in
    1) return 1;;
    *) return 0;;
  esac
}
safety_problem() {
  local active owner d name
  active=$("$TARGET/bin/claimctl.sh" active all 2>/dev/null) || { echo "could not read active claims from $TARGET/bin/claimctl.sh"; return 0; }
  active=$(printf '%s\n' "$active" | sed '/^$/d')
  if [ -n "$active" ]; then
    echo "active claim(s) present: $(printf '%s' "$active" | tr '\n' ' ')"
    return 0
  fi
  if [ -x "$TARGET/bin/lock.sh" ]; then
    if lock_show_on_disk e2e; then
      echo "lock e2e is held by ${LOCK_SHOW_OWNER:-unknown}"
      return 0
    fi
    if lock_show_on_disk settings 5; then
      echo "lock settings is held by ${LOCK_SHOW_OWNER:-unknown}"
      return 0
    fi
  elif [ -d "$TARGET/state/locks/e2e" ]; then
    echo "lock e2e is held"
    return 0
  elif [ -d "$TARGET/state/locks/settings" ]; then
    echo "lock settings is held"
    return 0
  fi
  shopt -s nullglob
  for d in "$TARGET"/state/locks/merge-queue*; do
    [ -d "$d" ] || continue
    name=${d##*/}
    if [ -x "$TARGET/bin/lock.sh" ]; then
      if lock_show_on_disk "$name"; then
        echo "lock $name is held by ${LOCK_SHOW_OWNER:-unknown}"
        return 0
      fi
    elif [ -d "$d" ]; then
      echo "lock $name is held"
      return 0
    fi
  done
  for d in "$TARGET"/state/locks/pr-*; do
    [ -d "$d" ] || continue
    name=${d##*/}
    if [[ "$name" =~ ^pr-[0-9]+$ ]]; then
      owner=$(jq -r .owner "$d/owner.json" 2>/dev/null || true)
      echo "lock $name is held by ${owner:-unknown}"
      return 0
    fi
    if [ -x "$TARGET/bin/lock.sh" ]; then
      if lock_show_on_disk "$name"; then
        echo "lock $name is held by ${LOCK_SHOW_OWNER:-unknown}"
        return 0
      fi
    elif [ -d "$d" ]; then
      echo "lock $name is held"
      return 0
    fi
  done
  return 1
}
if PROBLEM=$(safety_problem); then refuse "$PROBLEM"; fi

# ---- 2. Approval gate: owner added install-approved and removed install-approval-required ----
IS_PR=0
PR_JSON=""
REPO=""
HEAD_BRANCH=""
HEAD_SHA=""
PR_URL=""
BASE_BRANCH=""
MERGE_SHA=""
if [[ "$ARG" =~ ^[0-9]+$ ]]; then
  IS_PR=1
  REPO=$(resolve_repo)
  PR_JSON=$(cr_view "$REPO" "$ARG" baseBranch,headBranch,headSha,state,mergedAt,mergeCommitSha,url 2>/dev/null) || die "could not read PR $ARG with gh pr view"
  printf '%s\n' "$PR_JSON" | jq -e . >/dev/null 2>&1 || die "gh pr view $ARG returned invalid JSON"
  BASE_BRANCH=$(printf '%s\n' "$PR_JSON" | jq -r '.baseBranch // .baseRefName // "main"')
  HEAD_BRANCH=$(printf '%s\n' "$PR_JSON" | jq -r '.headBranch // .headRefName // ""')
  HEAD_SHA=$(printf '%s\n' "$PR_JSON" | jq -r '.headSha // .headRefOid // ""')
  PR_URL=$(printf '%s\n' "$PR_JSON" | jq -r '.url // empty')
  MERGE_SHA=$(printf '%s\n' "$PR_JSON" | jq -r '.mergeCommitSha // empty')
  if [ -z "$PR_URL" ]; then
    case "$REPO" in
      http://*|https://*) ;;
      *) PR_URL="https://github.com/$REPO/pull/$ARG";;
    esac
  fi
else
  git -C "$HERE" cat-file -e "${ARG}^{commit}" 2>/dev/null || die "commit not found in the template checkout: $ARG"
fi
if [ -z "$TICKET" ]; then
  if [ "$IS_PR" = 1 ] && [ -n "$HEAD_BRANCH" ]; then
    CANDIDATES=$(printf '%s\n' "$HEAD_BRANCH" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | sort -u || true)
    COUNT=$(printf '%s\n' "$CANDIDATES" | sed '/^$/d' | wc -l | tr -d ' ')
    if [ "$COUNT" = 1 ]; then TICKET="$CANDIDATES"; fi
  fi
fi
if [ -z "$TICKET" ]; then
  if [ "$IS_PR" = 1 ]; then
    refuse "owner approval needs a Linear ticket key; pass it as the second argument, set INSTALL_TICKET, or use a PR branch that names one ticket"
  else
    refuse "owner approval needs a Linear ticket key; pass it as the second argument or set INSTALL_TICKET (commit messages are not trusted)"
  fi
fi
[[ "$TICKET" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || refuse "invalid Linear ticket key: $TICKET"
ISSUE_JSON=$(orca linear issue "$TICKET" --attachments --json 2>/dev/null) || refuse "could not read Linear issue $TICKET for owner approval"
LABELS=$(printf '%s\n' "$ISSUE_JSON" | jq -r '.result.issue.labels // [] | map(if type=="object" then (.name // "") else . end) | .[]' 2>/dev/null) || refuse "could not parse labels of Linear issue $TICKET"
if printf '%s\n' "$LABELS" | grep -qx 'install-approval-required'; then
  refuse "Linear issue $TICKET has install-approval-required; the owner must remove it"
fi
printf '%s\n' "$LABELS" | grep -qx 'install-approved' || refuse "owner approval missing: add the Linear label install-approved to $TICKET"
if [ "$IS_PR" = 1 ]; then
  [ -n "$PR_URL" ] || die "could not read the URL of PR $ARG to verify the ticket link"
  ATTACHED=$(printf '%s\n' "$ISSUE_JSON" | jq -r --arg u "$PR_URL" '
    ((.result.attachments // .result.issue.attachments // []) | if type=="array" then . else [] end)
    | .[]? | (.url // empty) | select(. != "" and ((. | rtrimstr("/")) == ($u | rtrimstr("/"))))' 2>/dev/null) || refuse "could not read attachments of Linear issue $TICKET"
  [ -n "$ATTACHED" ] || refuse "Linear issue $TICKET is not linked to PR $ARG ($PR_URL) in its attachments"
fi

# ---- 3. Resolve the fix and keep only installer-owned files ----
resolve_pr_changed() { # BASE_REF HEAD_REF HEAD_FULL MERGE_SHA
  local base_ref="$1" head_ref="$2" head_full="$3" merge_sha="$4" out mb m files
  if [ -n "$merge_sha" ]; then
    if ! git -C "$HERE" cat-file -e "${merge_sha}^{commit}" 2>/dev/null; then
      git -C "$HERE" fetch -q origin "$merge_sha" 2>/dev/null || true
    fi
    if git -C "$HERE" cat-file -e "${merge_sha}^{commit}" 2>/dev/null && [ "$merge_sha" != "$head_full" ] \
      && git -C "$HERE" cat-file -e "${merge_sha}^" 2>/dev/null; then
      out=$(git -C "$HERE" diff --name-only "${merge_sha}^1" "$merge_sha" 2>/dev/null) || return 1
      if [ -n "$out" ]; then printf '%s\n' "$out"; return 0; fi
    fi
  fi
  mb=$(git -C "$HERE" merge-base "$base_ref" "$head_ref" 2>/dev/null) || mb=""
  if [ -n "$mb" ] && [ "$mb" != "$head_full" ]; then
    out=$(git -C "$HERE" diff --name-only "$mb" "$head_ref" 2>/dev/null) || return 1
    printf '%s\n' "$out"; return 0
  fi
  # The head is already an ancestor of the fetched base (merge commit or fast-forward). Find the merge commit whose
  # parent is the head and diff its first parent (the pre-merge base) against it.
  if git -C "$HERE" cat-file -e "${base_ref}^{commit}" 2>/dev/null; then
    m=$(git -C "$HERE" rev-list --merges --max-count=500 --parents "$base_ref" 2>/dev/null | awk -v h="$head_full" '{ for (i=2;i<=NF;i++) if ($i==h) { print $1; exit } }')
    if [ -n "$m" ] && git -C "$HERE" cat-file -e "${m}^" 2>/dev/null; then
      out=$(git -C "$HERE" diff --name-only "${m}^1" "$m" 2>/dev/null) || return 1
      if [ -n "$out" ]; then printf '%s\n' "$out"; return 0; fi
    fi
  fi
  # Fall back to the forge's changed file list, which stays valid after any merge style including fast-forward.
  files=$(cr_view "$REPO" "$ARG" files 2>/dev/null | jq -r '.files[]?.path // empty' 2>/dev/null) || files=""
  if [ -n "$files" ]; then printf '%s\n' "$files"; return 0; fi
  # Last resort for a single-commit fast-forward without forge file data.
  if git -C "$HERE" cat-file -e "${head_ref}^" 2>/dev/null; then
    out=$(git -C "$HERE" diff --name-only "${head_ref}^" "$head_ref" 2>/dev/null) || return 1
    if [ -n "$out" ]; then printf '%s\n' "$out"; return 0; fi
  fi
  return 0
}
if [ "$IS_PR" = 1 ]; then
  git -C "$HERE" fetch -q origin "$BASE_BRANCH" 2>/dev/null || true
  git -C "$HERE" fetch -q origin "pull/$ARG/head" 2>/dev/null || git -C "$HERE" fetch -q origin "$HEAD_BRANCH" 2>/dev/null || true
  HEAD_REF=""
  if [ -n "$HEAD_SHA" ] && git -C "$HERE" cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null; then
    HEAD_REF="$HEAD_SHA"
  elif git -C "$HERE" rev-parse -q --verify FETCH_HEAD >/dev/null 2>&1 && { [ -z "$HEAD_SHA" ] || [ "$(git -C "$HERE" rev-parse FETCH_HEAD)" = "$HEAD_SHA" ]; }; then
    HEAD_REF="FETCH_HEAD"
  elif [ -n "$HEAD_BRANCH" ] && git -C "$HERE" rev-parse -q --verify "origin/$HEAD_BRANCH" >/dev/null 2>&1 && { [ -z "$HEAD_SHA" ] || [ "$(git -C "$HERE" rev-parse "origin/$HEAD_BRANCH")" = "$HEAD_SHA" ]; }; then
    HEAD_REF="origin/$HEAD_BRANCH"
  elif [ -n "$HEAD_BRANCH" ] && git -C "$HERE" rev-parse -q --verify "$HEAD_BRANCH" >/dev/null 2>&1 && { [ -z "$HEAD_SHA" ] || [ "$(git -C "$HERE" rev-parse "$HEAD_BRANCH")" = "$HEAD_SHA" ]; }; then
    HEAD_REF="$HEAD_BRANCH"
  fi
  [ -n "$HEAD_REF" ] || die "could not resolve the head commit of PR $ARG"
  HEAD_FULL=$(git -C "$HERE" rev-parse "${HEAD_REF}^{commit}" 2>/dev/null) || die "could not resolve the head commit of PR $ARG"
  if [ -n "$HEAD_SHA" ] && [ "$HEAD_FULL" != "$HEAD_SHA" ]; then
    die "resolved head $HEAD_FULL does not match PR $ARG head $HEAD_SHA"
  fi
  BASE_REF="origin/$BASE_BRANCH"
  git -C "$HERE" cat-file -e "${BASE_REF}^{commit}" 2>/dev/null || BASE_REF="$BASE_BRANCH"
  CHANGED=$(resolve_pr_changed "$BASE_REF" "$HEAD_REF" "$HEAD_FULL" "$MERGE_SHA") || die "could not diff PR $ARG"
  SOURCE_ID="pr:$ARG"
else
  HEAD_FULL=$(git -C "$HERE" rev-parse "${ARG}^{commit}" 2>/dev/null) || die "commit not found in the template checkout: $ARG"
  if git -C "$HERE" cat-file -e "${HEAD_FULL}^" 2>/dev/null; then
    CHANGED=$(git -C "$HERE" diff --name-only "${HEAD_FULL}^" "$HEAD_FULL" 2>/dev/null) || die "could not diff commit $ARG"
  else
    CHANGED=$(git -C "$HERE" show --pretty=format: --name-only "$HEAD_FULL" 2>/dev/null) || die "could not show commit $ARG"
  fi
  SOURCE_ID="commit:$HEAD_FULL"
fi
CHANGED=$(printf '%s\n' "$CHANGED" | sed '/^$/d' | sort -u)
[ -n "$CHANGED" ] || refuse "the chosen fix changes no files"

SRC_ACTUAL_LIST=(); SRC_STAGE_LIST=(); DST_LIST=(); EXE_LIST=()
while IFS= read -r path; do
  [ -n "$path" ] || continue
  installable=1; src_actual=""; src_stage=""; dst=""; exe=0
  case "$path" in
    bin/*.sh) src_actual="$path"; src_stage="$path"; dst="$path"; exe=1;;
    shim/*)
      case "${path#shim/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="$path"; exe=1;;
    prechecks/*.sh)
      case "${path#prechecks/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="$(basename "$path")"; exe=1;;
    docs/PLAYBOOK.md) src_actual="$path"; src_stage="$path"; dst="PLAYBOOK.md"; exe=0;;
    docs/playbook/*.md)
      case "${path#docs/playbook/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="playbook/$(basename "$path")"; exe=0;;
    playbook/*.md)
      case "${path#playbook/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="docs/playbook/$(basename "$path")"; dst="$path"; exe=0;;
    automations/*.txt)
      case "${path#automations/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="prompts/$(basename "$path")"; exe=0;;
    automations/create-automations.sh) src_actual="$path"; src_stage="$path"; dst="prompts/create-automations.sh"; exe=1;;
    prompts/*.txt)
      case "${path#prompts/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="automations/$(basename "$path")"; dst="$path"; exe=0;;
    prompts/create-automations.sh) src_actual="$path"; src_stage="automations/create-automations.sh"; dst="$path"; exe=1;;
    ofs/scorers/*/scorer.md)
      n=${path#ofs/scorers/}; n=${n%/scorer.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="scorers/$n/scorer.md"; exe=0;;
    scorers/*/scorer.md)
      n=${path#scorers/}; n=${n%/scorer.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="ofs/scorers/$n/scorer.md"; dst="$path"; exe=0;;
    bots/*/SOUL.md)
      n=${path#bots/}; n=${n%/SOUL.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="bots-rendered/$n/SOUL.md"; exe=0;;
    bots-rendered/*/SOUL.md)
      n=${path#bots-rendered/}; n=${n%/SOUL.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="bots/$n/SOUL.md"; dst="$path"; exe=0;;
    changelog.d/*) installable=0;;
    ofs/*) installable=0;;
    *) refuse "changed file is outside the installer's ownership: $path";;
  esac
  if [ "$installable" = 1 ]; then
    [ -f "$HERE/$src_actual" ] || refuse "changed template file is missing from this checkout: $src_actual"
    SRC_ACTUAL_LIST+=("$src_actual"); SRC_STAGE_LIST+=("$src_stage"); DST_LIST+=("$dst"); EXE_LIST+=("$exe")
  fi
done <<< "$CHANGED"
[ "${#DST_LIST[@]}" -gt 0 ] || refuse "the fix changes no installable template files"

# ---- Running script gate: refuse while any recorded factory script is running, before the first write ----
scan_root="$TARGET/snapshot"
for dst in "${DST_LIST[@]}"; do
  if [ "$dst" = "bin/lib.sh" ]; then scan_root="$HERE"; break; fi
done
scan_running_work "$TARGET" "$scan_root" 0 1
if [ -n "${RUNNING_NAMES:-}" ]; then
  refuse "running work found: $RUNNING_NAMES; nothing was changed, run the install again when it has finished"
fi

# ---- Approval record: bind the approved ticket and PR/commit to one head SHA ----
APPR_DIR="$TARGET/state/install-approvals"
APPR_FILE="$APPR_DIR/$TICKET.json"
mkdir -p "$APPR_DIR" || die "could not create approval record directory $APPR_DIR"
if [ -f "$APPR_FILE" ]; then
  printf '%s\n' "$(cat "$APPR_FILE" 2>/dev/null)" | jq -e . >/dev/null 2>&1 || refuse "approval record $APPR_FILE is not valid JSON"
  REC_SHA=$(jq -r '.headSha // empty' "$APPR_FILE" 2>/dev/null)
  REC_SOURCE=$(jq -r '.source // empty' "$APPR_FILE" 2>/dev/null)
  [ -n "$REC_SHA" ] || refuse "approval record $APPR_FILE does not name a head SHA"
  if [ "$REC_SHA" != "$HEAD_FULL" ]; then
    refuse "recorded approved head $REC_SHA for $TICKET differs from the head to install ($HEAD_FULL); the owner must approve the new head (remove $APPR_FILE and re-approve)"
  fi
  if [ -n "$REC_SOURCE" ] && [ "$REC_SOURCE" != "$SOURCE_ID" ]; then
    refuse "approval record for $TICKET names $REC_SOURCE, not $SOURCE_ID; the owner must approve this PR or commit (remove $APPR_FILE and re-approve)"
  fi
else
  APPR_TMP=$(mktemp "$APPR_DIR/.$TICKET.tmp.XXXXXX") || die "could not write approval record"
  if ! jq -n --arg t "$TICKET" --arg s "$SOURCE_ID" --arg h "$HEAD_FULL" --arg u "$PR_URL" --arg n "$(date -u +%FT%TZ)" \
    '{ticket:$t,source:$s,headSha:$h,prUrl:(if $u=="" then null else $u end),recordedAt:$n}' > "$APPR_TMP" \
    || ! mv -f "$APPR_TMP" "$APPR_FILE"; then
    rm -f "$APPR_TMP"
    die "could not record the approved head SHA in $APPR_FILE"
  fi
fi

# ---- 4. Backup every changed live and snapshot file plus the prior manifest ----
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BK="$TARGET/backups/install-$STAMP"
base_bk="$BK"; n=1
while [ -e "$BK" ]; do BK="$base_bk-$n"; n=$((n+1)); done
mkdir -p "$BK" || die "could not create backup directory $BK"
ADDED=()
backup_rel() { # REL
  local rel=$1
  if [ -f "$TARGET/$rel" ]; then
    mkdir -p "$BK/$(dirname "$rel")" || die "could not create backup folder for $rel"
    cp -p "$TARGET/$rel" "$BK/$rel" || die "could not back up $rel"
  else
    ADDED+=("$rel")
  fi
}
for dst in "${DST_LIST[@]}"; do
  backup_rel "$dst"
  backup_rel "snapshot/$dst"
done
mkdir -p "$BK/snapshot" || die "could not create backup folder for snapshot/manifest.json"
cp -p "$TARGET/snapshot/manifest.json" "$BK/snapshot/manifest.json" || die "could not back up snapshot/manifest.json"

ROLLBACK_CMD="cp -pR $(printf '%q' "$BK")/. $(printf '%q' "$TARGET")/"
if [ "${#ADDED[@]}" -gt 0 ]; then
  ADDED_CMD="rm -f"
  for p in "${ADDED[@]}"; do ADDED_CMD="$ADDED_CMD $(printf '%q' "$TARGET/$p")"; done
  ROLLBACK_CMD="$ROLLBACK_CMD && $ADDED_CMD"
fi
restore_backup() {
  cp -pR "$BK"/. "$TARGET"/ 2>/dev/null || return 1
  local p
  if [ "${#ADDED[@]}" -gt 0 ]; then
    for p in "${ADDED[@]}"; do rm -f "$TARGET/$p" || return 1; done
  fi
  return 0
}
fail_install() { # REASON
  echo "install-fix: FAILED: $1" >&2
  if restore_backup; then echo "install-fix: restored the live factory from $BK" >&2
  else echo "install-fix: automatic restore failed; run the rollback command below" >&2; fi
  echo "Backup: $BK"
  echo "Rollback: $ROLLBACK_CMD"
  exit 1
}
refuse_unchanged() { # REASON: delete only this run's backup and refuse with no rollback
  if [ -n "${BK:-}" ]; then rm -rf "$BK" 2>/dev/null || true; fi
  refuse "$1; no factory file was changed, run the install again when it has finished"
}

# ---- 5. Apply only the chosen files through the DEV-195 upgrade path ----
WORK=$(mktemp -d "${TMPDIR:-/tmp}/sf-install-fix.XXXXXX") || fail_install "could not create a temp folder"
STAGE="$WORK/template"
mkdir -p "$STAGE/setup" "$STAGE/bin" || fail_install "could not stage setup and bin"
cp "$HERE/setup/init.sh" "$STAGE/setup/init.sh" || fail_install "missing setup/init.sh in template checkout"
cp "$HERE/setup/lib-version.sh" "$STAGE/setup/lib-version.sh" || fail_install "missing setup/lib-version.sh in template checkout"
cp "$HERE/setup/lib-running.sh" "$STAGE/setup/lib-running.sh" || fail_install "missing setup/lib-running.sh in template checkout"
cp "$HERE/setup/lib-secret.sh" "$STAGE/setup/lib-secret.sh" || fail_install "missing setup/lib-secret.sh in template checkout"
# These four helpers are only needed to execute the staged setup/init.sh. SF_UPGRADE_ALLOW keeps them out of the
# upgrade file set unless they are part of the chosen fix.
for f in forge.sh forge-github.sh forge-gitlab.sh; do
  cp "$HERE/bin/$f" "$STAGE/bin/$f" || fail_install "missing bin/$f in template checkout"
done
GDIR=$(git -C "$HERE" rev-parse --absolute-git-dir 2>/dev/null || true)
if [ -z "$GDIR" ]; then
  GDIR=$(git -C "$HERE" rev-parse --git-dir 2>/dev/null || true)
  case "$GDIR" in ""|/*) ;; *) GDIR="$HERE/$GDIR";; esac
fi
if [ -n "$GDIR" ] && [ -d "$GDIR" ]; then printf 'gitdir: %s\n' "$GDIR" > "$STAGE/.git"; fi
# Mirror the current installed snapshot into the stage first, so setup/init.sh upgrade sees every file it loops over.
# Those files render to the same bytes as their snapshot base and stay untouched; only the chosen fix is re-rendered.
shopt -s nullglob
for f in "$TARGET"/snapshot/bin/*.sh; do
  b=$(basename "$f"); mkdir -p "$STAGE/bin"; cp "$f" "$STAGE/bin/$b" || fail_install "could not stage snapshot bin/$b"
done
for f in "$TARGET"/snapshot/shim/*; do
  [ -f "$f" ] || continue
  b=$(basename "$f"); mkdir -p "$STAGE/shim"; cp "$f" "$STAGE/shim/$b" || fail_install "could not stage snapshot shim/$b"
done
for f in "$TARGET"/snapshot/precheck-*.sh; do
  b=$(basename "$f"); mkdir -p "$STAGE/prechecks"; cp "$f" "$STAGE/prechecks/$b" || fail_install "could not stage snapshot $b"
done
if [ -f "$TARGET/snapshot/PLAYBOOK.md" ]; then mkdir -p "$STAGE/docs"; cp "$TARGET/snapshot/PLAYBOOK.md" "$STAGE/docs/PLAYBOOK.md" || fail_install "could not stage snapshot PLAYBOOK.md"; fi
for f in "$TARGET"/snapshot/playbook/*.md; do
  [ -f "$f" ] || continue
  b=$(basename "$f"); mkdir -p "$STAGE/docs/playbook"; cp "$f" "$STAGE/docs/playbook/$b" || fail_install "could not stage snapshot playbook/$b"
done
for f in "$TARGET"/snapshot/prompts/*.txt; do
  b=$(basename "$f"); mkdir -p "$STAGE/automations"; cp "$f" "$STAGE/automations/$b" || fail_install "could not stage snapshot prompts/$b"
done
if [ -f "$TARGET/snapshot/prompts/create-automations.sh" ]; then
  mkdir -p "$STAGE/automations"
  cp "$TARGET/snapshot/prompts/create-automations.sh" "$STAGE/automations/create-automations.sh" || fail_install "could not stage snapshot create-automations.sh"
fi
for f in "$TARGET"/snapshot/scorers/*/scorer.md; do
  n=${f%/scorer.md}; n=${n##*/}
  mkdir -p "$STAGE/ofs/scorers/$n"
  cp "$f" "$STAGE/ofs/scorers/$n/scorer.md" || fail_install "could not stage snapshot scorer $n"
done
for f in "$TARGET"/snapshot/bots-rendered/*/SOUL.md; do
  n=${f%/SOUL.md}; n=${n##*/}
  mkdir -p "$STAGE/bots/$n"
  cp "$f" "$STAGE/bots/$n/SOUL.md" || fail_install "could not stage snapshot bot $n"
done
for i in "${!DST_LIST[@]}"; do
  src_stage="${SRC_STAGE_LIST[$i]}"
  src_actual="${SRC_ACTUAL_LIST[$i]}"
  mkdir -p "$STAGE/$(dirname "$src_stage")" || fail_install "could not stage $(dirname "$src_stage")"
  cp "$HERE/$src_actual" "$STAGE/$src_stage" || fail_install "could not stage $src_actual"
  if [ "${EXE_LIST[$i]}" = 1 ]; then chmod +x "$STAGE/$src_stage"; else chmod 644 "$STAGE/$src_stage"; fi
done
UPGRADE_ALLOW=$(printf '%s\n' "${DST_LIST[@]}")
if PROBLEM=$(safety_problem); then refuse_unchanged "$PROBLEM"; fi
# Re-check the script records just before the upgrade, whatever scan mode the compatibility numbers choose.
scan_running_work "$TARGET" "$scan_root" 0 1
if [ -n "${RUNNING_NAMES:-}" ]; then
  refuse_unchanged "running work found: $RUNNING_NAMES"
fi
ls -d "$TARGET"/backups/upgrade-* 2>/dev/null | sort > "$WORK/up-before" || true
UP_OUT=$(SF_UPGRADE_CHECK_RECORDS=1 SF_TARGET="$TARGET" SF_UPGRADE_ALLOW="$UPGRADE_ALLOW" SF_UPGRADE_INSTALL_LOCK_OWNER="$INSTALL_LOCK_OWNER" bash "$STAGE/setup/init.sh" upgrade 2>&1)
UP_RC=$?
ls -d "$TARGET"/backups/upgrade-* 2>/dev/null | sort > "$WORK/up-after" || true
while IFS= read -r d; do
  [ -n "$d" ] || continue
  grep -qxF "$d" "$WORK/up-before" || rm -rf "$d"
done < "$WORK/up-after"
if [ "$UP_RC" != 0 ]; then
  printf '%s\n' "$UP_OUT" >&2
  if [ "$UP_RC" = 3 ] && printf '%s\n' "$UP_OUT" | grep -q 'refusing: running work found'; then
    RUN_NAMES=$(printf '%s\n' "$UP_OUT" | sed -n 's/^refusing: running work found; upgrade will not run while work is running: //p' | tail -n 1)
    refuse_unchanged "running work found: ${RUN_NAMES:-unknown}"
  fi
  fail_install "upgrade failed (exit $UP_RC)"
fi
printf '%s\n' "$UP_OUT" | sed '/^$/d'

# ---- 6 and 7. Template tests, local checks, dry-run sweeps and prechecks ----
run_checks() {
  local f s p rc out log
  for f in "$TARGET"/bin/*.sh "$TARGET"/precheck-*.sh "$TARGET"/prompts/create-automations.sh "$TARGET"/shim/*; do
    [ -e "$f" ] || continue
    bash -n "$f" 2>/dev/null || { echo "install-fix: syntax error: $f" >&2; return 1; }
  done
  local suites=("$HERE"/tests/*-suite.sh)
  if [ -e "${suites[0]}" ]; then
    for s in "${suites[@]}"; do
      [ "$(basename "$s")" = "install-fix-suite.sh" ] && continue
      if grep -q '^# suite-parts:' "$s"; then
        continue
      fi
      echo "install-fix: running $(basename "$s")"
      log="$WORK/suite-$(basename "$s").log"
      if ! FACTORY_SF="$TARGET" "$HERE/bin/with-check.sh" -- bash -c 'env -u FACTORY_SF bash "$1" "$2" >"$3" 2>&1' _ "$s" "$HERE" "$log"; then
        echo "install-fix: test suite failed: $s" >&2
        [ -f "$log" ] && tail -n 20 "$log" >&2
        return 1
      fi
    done
  fi
  for s in watchdog recover approvals release-holds remediate; do
    [ -x "$TARGET/bin/$s.sh" ] || continue
    if ! out=$("$TARGET/bin/$s.sh" --dry 2>&1); then
      echo "install-fix: dry-run sweep failed: $s --dry" >&2
      printf '%s\n' "$out" | tail -20 >&2
      return 1
    fi
  done
  shopt -s nullglob
  for p in "$TARGET"/precheck-*.sh; do
    rc=0
    out=$("$p" 2>&1) || rc=$?
    case "$rc" in
      0|1) ;;
      2) echo "install-fix: precheck broken (exit 2): $p" >&2; printf '%s\n' "$out" >&2; return 1;;
      *) echo "install-fix: precheck unexpected exit $rc: $p" >&2; printf '%s\n' "$out" >&2; return 1;;
    esac
  done
  return 0
}
if ! run_checks; then fail_install "checks failed"; fi

# ---- 9. Success: leave the backup and the rollback command ----
echo "Backup: $BK"
echo "Rollback: $ROLLBACK_CMD"
echo "install-fix: installed $ARG into $TARGET ($(printf '%s' "${#DST_LIST[@]}") file(s))"
exit 0
