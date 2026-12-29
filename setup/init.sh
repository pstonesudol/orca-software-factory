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
#   PRE_MERGE_STATUS  optional, commit status of an extra Mac or Windows test run before each merge (most projects do not need one)
#   PRE_MERGE_STATUS_LABEL  optional, pull request label that starts that test (default: ci: macos)
# add-repo: append one project in the same workspace to an existing policy.
# upgrade: refresh an existing install from this template using snapshot/ as the three-way merge base.
#          Replaced files are backed up to backups/upgrade-<timestamp>/ first. Local edits that merge cleanly
#          are kept; conflicting files are left unchanged and reported. The policy is never changed, and
#          upgrade waits only for running factory scripts recorded in state/running and for held merge-queue,
#          merge-queue-<slug>, per-PR, e2e, settings, claim, start and capacity locks, not for workers in claims.
#          An older installed bin/lib.sh or different compatibility numbers uses the old full wait and says why.
#          A short state/replacing.json marker with its owner is set for the file replacement and refreshed while replacing or restoring;
#          a script starting then waits and restarts. An interrupted or partially failed standalone upgrade restores only the files it had
#          already replaced, using complete checked safety copies written outside the restore set, and only then removes the marker;
#          conflicts at a normal finish keep the clean upgrades. A failed restore keeps the marker, says scripts ignore it after 10 minutes
#          and prints the rollback command which removes the marker as its last step. Before starting it writes and removes a test record
#          in state/running and refuses if that fails. The install lock is held from the scan through replacement. With no snapshot it
#          only reports differences and exits nonzero. Exit code 3 means it refused before replacing anything because running work was found.
# Options: --dry-run (print the plan, write nothing), --force (replace an existing install, old files go to backups/).
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${SF_TARGET:-$HOME/.orca/software-factory}"
SNAP="$TARGET/snapshot"
POLICY="$TARGET/intake-policy.json"
DRY=0; FORCE=0; ADD=0; UPGRADE=0
usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    add-repo) ADD=1;;
    upgrade) UPGRADE=1;;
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
. "$HERE/setup/lib-version.sh" || { echo "missing setup/lib-version.sh next to setup/init.sh" >&2; exit 1; }
. "$HERE/setup/lib-running.sh" || { echo "missing setup/lib-running.sh next to setup/init.sh" >&2; exit 1; }
. "$HERE/setup/lib-secret.sh" || { echo "missing setup/lib-secret.sh next to setup/init.sh" >&2; exit 1; }
write_manifest() { # rebuild SNAP/manifest.json from the current snapshot files; $1 is the installed version, $2 the incomplete upgrade version (optional)
  local tc mf tmp v="${1:-}" inc="${2:-}"
  tc=$(template_commit)
  mf=$(mktemp "${TMPDIR:-/tmp}/sf-manifest.XXXXXX") || return 1
  tmp="$SNAP/manifest.json.tmp.$$"
  ( set -o pipefail
    cd "$SNAP" || exit 1
    find . -type f ! -name manifest.json -print0 \
      | sort -z | while IFS= read -r -d '' f; do
          h=$($SHA "$f") || exit 1
          h=${h%% *}
          case "$h" in ""|*[!0-9a-f]*) echo "invalid checksum for $f" >&2; exit 1;; esac
          [ ${#h} -eq 64 ] || { echo "invalid checksum for $f" >&2; exit 1; }
          printf '%s\t%s\n' "$h" "${f#./}"
        done ) > "$mf" || { rm -f "$mf"; return 1; }
  if jq -Rn --arg c "$tc" --arg v "$v" --arg i "$inc" '
    [inputs | select(length>0) | split("\t") | {key:.[1], value:.[0]}]
    | {templateCommit:$c, version:$v, incompleteVersion:$i, files:(from_entries)}
  ' "$mf" > "$tmp" && mv "$tmp" "$SNAP/manifest.json"; then
    rm -f "$mf"
    return 0
  fi
  rm -f "$mf" "$tmp"
  return 1
}
# Forge layer (bin/forge.sh): only this call, forge-github.sh, the gh shim and nodash.sh run gh.
. "$HERE/bin/forge.sh"
cr_auth_check >/dev/null 2>&1 || echo "note: gh is not signed in. Run 'gh auth login' yourself before you enable the factory; this script never handles tokens." >&2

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

# ---- upgrade an existing install (reads values from its policy, never prompts) ----
if [ "$UPGRADE" = 1 ]; then
  [ "$ADD" = 0 ] || { echo "upgrade cannot be combined with add-repo" >&2; exit 2; }
  [ "$FORCE" = 0 ] || { echo "upgrade does not accept --force; run setup/init.sh --force to reinstall" >&2; exit 2; }
  [ -f "$POLICY" ] || { echo "no existing install at $TARGET (missing intake-policy.json); run setup/init.sh first" >&2; exit 1; }
  jq -e . "$POLICY" >/dev/null 2>&1 || { echo "installed policy is not valid JSON: $POLICY" >&2; exit 1; }
  jq -e '.repositories|type=="object" and length>0' "$POLICY" >/dev/null 2>&1 || { echo "installed policy has no repositories: $POLICY" >&2; exit 1; }

  SELECTED=""
  if [ -n "${FACTORY_PROJECT:-}" ] && jq -e --arg p "$FACTORY_PROJECT" '.repositories[$p]|type=="object"' "$POLICY" >/dev/null 2>&1; then
    SELECTED="$FACTORY_PROJECT"
  else
    SELECTED=$(jq -r '.linear.projects[0] // empty' "$POLICY") || exit 1
    if [ -z "$SELECTED" ] || ! jq -e --arg p "$SELECTED" '.repositories[$p]|type=="object"' "$POLICY" >/dev/null 2>&1; then
      SELECTED=$(jq -r '.repositories | keys_unsorted[0] // empty' "$POLICY") || exit 1
    fi
  fi
  [ -n "$SELECTED" ] || { echo "installed policy has no repositories: $POLICY" >&2; exit 1; }
  PROJECT_NAME="$SELECTED"
  FORGE_KIND=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].forge // "github"' "$POLICY") || exit 1
  if [ "$FORGE_KIND" = gitlab ]; then
    GITHUB_REPO=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].project // .repositories[$p].github // empty' "$POLICY") || exit 1
  else
    GITHUB_REPO=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].github // empty' "$POLICY") || exit 1
  fi
  TEAM=$(jq -r --arg p "$PROJECT_NAME" '. as $pol | $pol.repositories[$p].team // $pol.linear.teams[0] // empty' "$POLICY") || exit 1
  CHECKOUT_PATH=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].path // empty' "$POLICY") || exit 1
  LINEAR_WORKSPACE=$(jq -r '.linear.workspace // empty' "$POLICY") || exit 1
  CHECKS_RE=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].checksRe // empty' "$POLICY") || exit 1
  PROJECT_SLUG=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p] as $r
    | $r.slug // (if ($r.forge // "github") == "gitlab"
        then (($r.project // "") | split("/")[-1] | ascii_downcase)
        else (($r.github // "") | split("/")[-1] | ascii_downcase) end)' "$POLICY") || exit 1
  [ -n "$GITHUB_REPO" ] && [ -n "$TEAM" ] && [ -n "$CHECKOUT_PATH" ] && [ -n "$LINEAR_WORKSPACE" ] && [ -n "$CHECKS_RE" ] && [ -n "$PROJECT_SLUG" ] \
    || { echo "could not read all upgrade values from $POLICY" >&2; exit 1; }
  OWNER="${GITHUB_REPO%%/*}"; REPO="${GITHUB_REPO##*/}"
  if [ -z "${FACTORY_LEAD_BOT_ID:-}" ]; then
    FACTORY_LEAD_BOT_ID=$(sed -n 's/.*bot:\([^[:space:])]*\).*/\1/p' "$TARGET/bots-rendered/architect/SOUL.md" 2>/dev/null | head -1)
  fi
  FACTORY_LEAD_BOT_ID="${FACTORY_LEAD_BOT_ID:-<factory-lead-bot-id>}"
  [[ "$PROJECT_SLUG" =~ ^[a-z0-9_][a-z0-9_.-]*$ ]] || { echo "invalid PROJECT_SLUG in policy: $PROJECT_SLUG" >&2; exit 1; }

  # Hold the install lock from the running work scan through every replacement, so no new work can
  # start while shared scripts are swapped. A caller that already holds the lock (setup/update.sh or
  # bin/install-fix.sh) passes its owner in SF_UPGRADE_INSTALL_LOCK_OWNER and keeps the lock itself.
  WORK=""
  INSTALL_LOCK_HELD_BY_US=0
  INSTALL_LOCK_OWNER="orca-factory-upgrade:$$"
  LOCK_BIN="$TARGET/bin/lock.sh"
  REPLACING_MARKER="$TARGET/state/replacing.json"
  MARKER_OWNER="${SF_UPGRADE_MARKER_OWNER:-orca-factory-upgrade:$$}"
  MARKER_FROM_PARENT=0
  if [ -n "${SF_UPGRADE_MARKER_OWNER:-}" ]; then MARKER_FROM_PARENT=1; fi
  STANDALONE_RESTORE=1
  if [ "$MARKER_FROM_PARENT" = 1 ]; then STANDALONE_RESTORE=0; fi
  UPGRADE_NORMAL=0
  REPLACE_STARTED=0
  RESTORE_FILES=""
  RESTORE_ADDED=""
  RESTORE_REPLACED=""
  ROLLBACK_BACKUP=""
  ROLLBACK_CMD=""
  ACTIVE_TMP=""
  KEEP_WORK=0
  refresh_replacing_marker() {
    replacing_marker_refresh "$TARGET" "$MARKER_OWNER" >/dev/null 2>&1 || true
  }
  remove_replacing_marker_own() {
    [ "$MARKER_FROM_PARENT" = 0 ] || return 0
    if replacing_marker_remove_own "$TARGET" "$MARKER_OWNER"; then
          return 0
    fi
    return 1
  }
  restore_track() { # REL relative to TARGET, before any change to it
    [ "$STANDALONE_RESTORE" = 1 ] || return 0
    local rel=$1 src="$TARGET/$1" dst="$RESTORE_FILES/$1" tmp
    if [ -f "$src" ]; then
      [ -f "$dst" ] && return 0
      mkdir -p "$(dirname "$dst")" || return 1
      # Copy outside the restore set, compare with the source, then rename into the restore set.
      # A failed or partial copy therefore never enters the set and never overwrites a live file.
      tmp=$(mktemp "$WORK/.restore-files.$(basename "$rel").XXXXXX") || return 1
      if cp -p "$src" "$tmp" && cmp -s "$src" "$tmp" && mv -f "$tmp" "$dst"; then
        return 0
      fi
      rm -f "$tmp" 2>/dev/null || true
      return 1
    else
      grep -qxF "$rel" "$RESTORE_ADDED" 2>/dev/null && return 0
      printf '%s\n' "$rel" >> "$RESTORE_ADDED" || return 1
    fi
  }
  restore_mark_replaced() { # REL: record the path just before it is replaced
    [ "$STANDALONE_RESTORE" = 1 ] || return 0
    grep -qxF "$1" "$RESTORE_REPLACED" 2>/dev/null && return 0
    printf '%s\n' "$1" >> "$RESTORE_REPLACED" || return 1
  }
  restore_standalone_changes() {
    [ "$STANDALONE_RESTORE" = 1 ] || return 0
    local rel rc=0 dir tmp src
    if [ -n "${RESTORE_REPLACED:-}" ] && [ -f "$RESTORE_REPLACED" ]; then
      (
        while IFS= read -r rel; do
          [ -n "$rel" ] || continue
          refresh_replacing_marker
          src="$RESTORE_FILES/$rel"
          if [ -f "$src" ]; then
            dir=$(dirname "$TARGET/$rel")
            mkdir -p "$dir" || exit 1
            tmp=$(mktemp "$dir/.$(basename "$rel").restore.XXXXXX") || exit 1
            if cp -p "$src" "$tmp" && cmp -s "$src" "$tmp" && mv -f "$tmp" "$TARGET/$rel"; then :; else rm -f "$tmp"; exit 1; fi
          else
            rm -f "$TARGET/$rel" || exit 1
          fi
        done < "$RESTORE_REPLACED"
      ) || rc=1
    fi
    return "$rc"
  }
  make_restore_rollback() {
    local stamp base dest n=1 added_delete="" rel
    stamp=${STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}
    base="$TARGET/backups/upgrade-$stamp-restore"
    dest="$base"
    while [ -e "$dest" ]; do dest="$base-$n"; n=$((n+1)); done
    mkdir -p "$dest/files" || return 1
    if [ -d "${RESTORE_FILES:-}" ]; then cp -pR "$RESTORE_FILES"/. "$dest/files"/ || return 1; fi
    : > "$dest/added.txt" || return 1
    if [ -f "${RESTORE_ADDED:-}" ]; then cp -p "$RESTORE_ADDED" "$dest/added.txt" || return 1; fi
    ROLLBACK_BACKUP=$dest
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      added_delete="$added_delete $(printf '%q' "$TARGET/$rel")"
    done < "$dest/added.txt"
    ROLLBACK_CMD="cp -pR $(printf '%q' "$dest/files")/. $(printf '%q' "$TARGET")/"
    if [ -n "$added_delete" ]; then ROLLBACK_CMD="$ROLLBACK_CMD && rm -f$added_delete"; fi
    ROLLBACK_CMD="$ROLLBACK_CMD && $(replacing_generation_bump_command "$TARGET") && rm -f $(printf '%q' "$REPLACING_MARKER")"
    return 0
  }
  release_install_lock() {
    [ "$INSTALL_LOCK_HELD_BY_US" = 1 ] || return 0
    if [ -x "$LOCK_BIN" ] && [ ! -f "$REPLACING_MARKER" ]; then
      FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" release install "$INSTALL_LOCK_OWNER" >/dev/null 2>&1 || true
    else
      rm -rf "$TARGET/state/locks/install" 2>/dev/null || true
    fi
    INSTALL_LOCK_HELD_BY_US=0
  }
  cleanup_upgrade() {
    local rc=$?
    trap - EXIT INT TERM HUP
    trap '' INT TERM HUP
    if [ "$UPGRADE_NORMAL" = 1 ]; then
      remove_replacing_marker_own || true
    elif [ "$MARKER_FROM_PARENT" = 0 ]; then
      if [ "$REPLACE_STARTED" = 1 ] && [ -n "${RESTORE_FILES:-}" ]; then
        if restore_standalone_changes; then
          echo "upgrade: restored the files replaced before the interruption" >&2
          remove_replacing_marker_own || true
        else
          echo "upgrade: automatic restore failed; run the rollback command below" >&2
          echo "upgrade: the replacement marker stays at $REPLACING_MARKER; scripts ignore it after 10 minutes, so run the rollback command now" >&2
          if make_restore_rollback; then
            echo "Backup: $ROLLBACK_BACKUP"
            echo "Rollback: $ROLLBACK_CMD"
          else
            echo "Backup: ${RESTORE_FILES:-none}"
            echo "Rollback: restore the files in ${RESTORE_FILES:-the restore folder} into $TARGET by hand"
            KEEP_WORK=1
          fi
          # Keep the replacement marker so no script starts while the files are partly restored.
        fi
      else
        remove_replacing_marker_own || true
      fi
    fi
    [ -n "${ACTIVE_TMP:-}" ] && rm -f "$ACTIVE_TMP" 2>/dev/null
    if [ "${KEEP_WORK:-0}" != 1 ]; then [ -z "${WORK:-}" ] || rm -rf "$WORK"; fi
    release_install_lock
    exit "$rc"
  }
  acquire_install_lock() {
    local held=""
    if [ -n "${SF_UPGRADE_INSTALL_LOCK_OWNER:-}" ]; then
      if [ -x "$LOCK_BIN" ]; then
        held=$(FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" show install 2>/dev/null) || { echo "refusing: caller does not hold the install lock" >&2; return 1; }
      else
        held=$(jq -r '.owner // empty' "$TARGET/state/locks/install/owner.json" 2>/dev/null || true)
      fi
      [ "$held" = "$SF_UPGRADE_INSTALL_LOCK_OWNER" ] || { echo "refusing: caller does not hold the install lock (held by ${held:-unknown})" >&2; return 1; }
      return 0
    fi
    if [ -x "$LOCK_BIN" ]; then
      if FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" acquire install "$INSTALL_LOCK_OWNER" >/dev/null 2>&1; then
        INSTALL_LOCK_HELD_BY_US=1
        return 0
      fi
      held=$(FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" show install 2>/dev/null || true)
      echo "refusing: lock install is held by ${held:-unknown}" >&2
      return 1
    fi
    mkdir -p "$TARGET/state/locks" || return 1
    if mkdir "$TARGET/state/locks/install" 2>/dev/null; then
      printf '{"owner":"%s","since":"%s"}\n' "$INSTALL_LOCK_OWNER" "$(date -u +%FT%TZ)" > "$TARGET/state/locks/install/owner.json" 2>/dev/null || true
      INSTALL_LOCK_HELD_BY_US=1
      return 0
    fi
    held=$(jq -r '.owner // empty' "$TARGET/state/locks/install/owner.json" 2>/dev/null || true)
    echo "refusing: lock install is held by ${held:-unknown}" >&2
    return 1
  }
  trap cleanup_upgrade EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [ "$DRY" = 0 ]; then
    acquire_install_lock || exit 1
  fi

  # Scan every claim directory directly instead of going through claimctl.sh: its "active" sweep
  # skips repositories listed in linear.excludedProjects. This template checkout is the second
  # argument so matching compatibility numbers select the scripts mode that waits only for running
  # factory scripts and locks; otherwise the scan keeps the old full wait and prints why.
  if [ "$DRY" = 1 ]; then SCAN_PRUNE=0; else SCAN_PRUNE=1; fi
  SCAN_FORCE_RECORDS="${SF_UPGRADE_CHECK_RECORDS:-0}"
  scan_running_work "$TARGET" "$HERE" "$SCAN_PRUNE" "$SCAN_FORCE_RECORDS"
  echo "upgrade: running work scan mode: ${RUNNING_MODE:-strict}"
  if [ -n "${RUNNING_FALLBACK_REASON:-}" ]; then
    echo "upgrade: fallback reason: $RUNNING_FALLBACK_REASON"
  fi
  RUNNING="$RUNNING_NAMES"
  WORKERS="${WORKER_NAMES:-}"
  PARKED_SKIPPED="$PARKED_NAMES"
  if [ -n "$WORKERS" ]; then
    echo "note: active claim(s) not waited for: $WORKERS"
  fi
  if [ -n "$RUNNING" ] && ! { [ "${SF_UPGRADE_IGNORE_RUNNING:-0}" = 1 ] && [ "$DRY" = 1 ]; }; then
    echo "refusing: running work found; upgrade will not run while work is running: $RUNNING" >&2
    exit 3
  fi
  if [ -n "$PARKED_SKIPPED" ]; then
    echo "note: parked claim(s) skipped (no live worker): $PARKED_SKIPPED" >&2
  fi

  MISSING_SNAP=0
  if [ ! -d "$SNAP" ] || [ ! -f "$SNAP/manifest.json" ]; then MISSING_SNAP=1; fi

  # Set the replacement marker only for the real file replacement, then scan again: a script that
  # recorded itself before the marker is caught here and the marker is withdrawn before any file moves.
  # Under setup/update.sh the parent owns the marker; this child refreshes it and never removes it.
  if [ "$DRY" = 0 ] && [ "$MISSING_SNAP" = 0 ]; then
    if ! running_record_selftest "$TARGET"; then
      echo "upgrade: refusing: cannot write and remove a test running record in $TARGET/state/running; running scripts could not record themselves and an install would not wait for them" >&2
      exit 1
    fi
    if [ "$MARKER_FROM_PARENT" = 1 ]; then
      if ! replacing_marker_refresh "$TARGET" "$MARKER_OWNER"; then
        echo "refusing: parent replacement marker at $REPLACING_MARKER is missing or unreadable" >&2
        exit 1
      fi
    else
      if ! replacing_marker_set "$TARGET" "$MARKER_OWNER"; then
        echo "refusing: could not set the replacement marker at $REPLACING_MARKER" >&2
        exit 1
      fi
    fi
    scan_running_work "$TARGET" "$HERE" "$SCAN_PRUNE" "$SCAN_FORCE_RECORDS"
    if [ -n "$RUNNING_NAMES" ]; then
      remove_replacing_marker_own || true
      echo "refusing: running work found; upgrade will not run while work is running: $RUNNING_NAMES" >&2
      exit 3
    fi
  fi

  WORK=$(mktemp -d "${TMPDIR:-/tmp}/sf-upgrade.XXXXXX") || exit 1
  CAND="$WORK/candidate"; MERGED="$WORK/merged"; EMPTY="$WORK/empty"
  RESTORE_FILES="$WORK/restore-files"; RESTORE_ADDED="$WORK/restore-added.txt"; RESTORE_REPLACED="$WORK/restore-replaced.txt"
  mkdir -p "$RESTORE_FILES" || exit 1
  : > "$RESTORE_ADDED" || exit 1
  : > "$RESTORE_REPLACED" || exit 1
  : > "$EMPTY"
  STAMP=$(date -u +%Y%m%dT%H%M%SZ); BKUP="$TARGET/backups/upgrade-$STAMP"; BKUP_READY=0
  CHANGED=0; REFRESHED=0; CONFLICTS=0; DIFFS=0; BAD=0

  replace_atomic() { # SRC DST MODE (write a temp file beside DST, then rename it over DST)
    local src="$1" dst="$2" mode="$3" dir tmp
    dir=$(dirname "$dst")
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "$dir/.$(basename "$dst").tmp.XXXXXX") || return 1
    ACTIVE_TMP=$tmp
    if cp "$src" "$tmp" && chmod "$mode" "$tmp" && mv "$tmp" "$dst"; then ACTIVE_TMP=""; return 0; fi
    rm -f "$tmp"; ACTIVE_TMP=""; return 1
  }

  upgrade_one() { # SRC REL [exe]
    local src="$1" rel="$2" exe="${3:-}" local_f="$TARGET/$2" base_f="$SNAP/$2" in_local in_base rc summary had_local base_bk n mode
    # SF_UPGRADE_ALLOW is set only by bin/install-fix.sh: process just the selected rows of the staged template.
    if [ -n "${SF_UPGRADE_ALLOW+x}" ] && ! printf '%s\n' "$SF_UPGRADE_ALLOW" | grep -qxF "$rel"; then return 0; fi
    refresh_replacing_marker
    had_local=0
    rm -f "$CAND" || exit 1
    if [ "$exe" = exe ]; then
      cp "$HERE/$src" "$CAND" || exit 1
      chmod +x "$CAND"
    else
      render "$HERE/$src" "$CAND" || exit 1
    fi
    if [ "$MISSING_SNAP" = 1 ]; then
      if [ ! -f "$local_f" ]; then
        echo "DIFF    $rel (not installed; new template has it; nothing written)"
        DIFFS=$((DIFFS+1))
      elif cmp -s "$local_f" "$CAND"; then
        :
      else
        summary=$(diff -u "$local_f" "$CAND" | awk '/^\+[^+]/{a++} /^-[^-]/{d++} END{printf "+%d -%d", a+0, d+0}')
        echo "DIFF    $rel ($summary lines; nothing overwritten)"
        DIFFS=$((DIFFS+1))
      fi
      return 0
    fi
    in_local="$local_f"; [ -f "$in_local" ] || in_local="$EMPTY"
    in_base="$base_f"; [ -f "$in_base" ] || in_base="$EMPTY"
    git merge-file -p "$in_local" "$in_base" "$CAND" > "$MERGED"
    rc=$?
    if [ "$rc" -ge 128 ]; then
      echo "ERROR   $rel (git merge-file failed with status $rc; left unchanged)" >&2
      BAD=1
      return 0
    fi
    if [ "$rc" -ne 0 ]; then
      echo "CONFLICT $rel (local edits overlap the new template; left unchanged)"
      CONFLICTS=$((CONFLICTS+1)); BAD=1
      return 0
    fi
    if [ "$exe" = exe ]; then mode=755; else mode=644; fi
    if [ -f "$local_f" ] && cmp -s "$local_f" "$MERGED"; then
      # The installed file already matches the new template (for example the template adopted a local edit).
      # Advance the snapshot base anyway so the next upgrade does not misread it as a local customisation.
      if [ -f "$base_f" ] && cmp -s "$base_f" "$CAND"; then return 0; fi
      if [ "$DRY" = 1 ]; then
        echo "WOULD REFRESH SNAPSHOT $rel (installed file already matches the new template)"
        REFRESHED=$((REFRESHED+1))
        return 0
      fi
      restore_track "snapshot/$rel" || exit 1
      restore_mark_replaced "snapshot/$rel" || exit 1
      REPLACE_STARTED=1
      refresh_replacing_marker
      replace_atomic "$CAND" "$SNAP/$rel" "$mode" || exit 1
      REFRESHED=$((REFRESHED+1))
      echo "SNAPSHOT $rel (installed file already matches the new template; snapshot refreshed)"
      return 0
    fi
    if [ ! -f "$local_f" ] && [ ! -s "$MERGED" ]; then return 0; fi
    if [ "$DRY" = 1 ]; then
      if [ -f "$local_f" ]; then echo "WOULD UPGRADE $rel (clean three-way merge)"; else echo "WOULD ADD     $rel (new template file)"; fi
      CHANGED=$((CHANGED+1))
      return 0
    fi
    if [ -f "$local_f" ]; then
      had_local=1
      if [ "$BKUP_READY" = 0 ]; then
        base_bk="$BKUP"; n=1
        while [ -e "$BKUP" ]; do BKUP="$base_bk-$n"; n=$((n+1)); done
        BKUP_READY=1
      fi
      mkdir -p "$BKUP/$(dirname "$rel")" || exit 1
      cp -p "$local_f" "$BKUP/$rel" || exit 1
    fi
    restore_track "$rel" || exit 1
    restore_track "snapshot/$rel" || exit 1
    restore_mark_replaced "$rel" || exit 1
    REPLACE_STARTED=1
    refresh_replacing_marker
    replace_atomic "$MERGED" "$TARGET/$rel" "$mode" || exit 1
    restore_mark_replaced "snapshot/$rel" || exit 1
    refresh_replacing_marker
    replace_atomic "$CAND" "$SNAP/$rel" "$mode" || exit 1
    CHANGED=$((CHANGED+1))
    if [ "$had_local" = 1 ]; then
      echo "UPGRADED $rel (backup: ${BKUP#"$TARGET"/}/$rel)"
    else
      echo "UPGRADED $rel (new file)"
    fi
  }

  PREV_VERSION=$(jq -r '.version // empty' "$SNAP/manifest.json" 2>/dev/null)
  PREV_INCOMPLETE=$(jq -r '.incompleteVersion // empty' "$SNAP/manifest.json" 2>/dev/null)
  for f in "$HERE"/bin/*.sh; do [ -e "$f" ] || continue; upgrade_one "bin/$(basename "$f")" "bin/$(basename "$f")" exe; done
  for f in "$HERE"/shim/*; do [ -e "$f" ] || continue; upgrade_one "shim/$(basename "$f")" "shim/$(basename "$f")" exe; done
  for f in "$HERE"/prechecks/*.sh; do [ -e "$f" ] || continue; upgrade_one "prechecks/$(basename "$f")" "$(basename "$f")" exe; done
  upgrade_one docs/PLAYBOOK.md PLAYBOOK.md
  for f in "$HERE"/docs/playbook/*.md; do [ -e "$f" ] || continue; upgrade_one "docs/playbook/$(basename "$f")" "playbook/$(basename "$f")"; done
  for f in "$HERE"/automations/*.txt; do [ -e "$f" ] || continue; upgrade_one "automations/$(basename "$f")" "prompts/$(basename "$f")"; done
  upgrade_one automations/create-automations.sh prompts/create-automations.sh exe
  for d in "$HERE"/ofs/scorers/*/; do [ -d "$d" ] || continue; n=$(basename "$d"); upgrade_one "ofs/scorers/$n/scorer.md" "scorers/$n/scorer.md"; done
  for d in "$HERE"/bots/*/; do [ -d "$d" ] || continue; n=$(basename "$d"); upgrade_one "bots/$n/SOUL.md" "bots-rendered/$n/SOUL.md"; done

  if [ "$MISSING_SNAP" = 1 ]; then
    echo "No install snapshot at $SNAP: nothing was overwritten ($DIFFS differing file(s) reported)."
    echo "Run setup/init.sh --force to reinstall from this template (back up your policy first)." >&2
    UPGRADE_NORMAL=1
    exit 1
  fi
  if [ "$DRY" = 1 ]; then
    echo "dry run: $CHANGED file(s) would change, $REFRESHED snapshot(s) would refresh, $CONFLICTS conflict(s); nothing written."
    UPGRADE_NORMAL=1
    [ "$BAD" = 0 ] || exit 1
    exit 0
  fi
  for f in "$TARGET"/bin/*.sh "$TARGET"/precheck-*.sh "$TARGET"/prompts/create-automations.sh; do
    [ -e "$f" ] || continue
    bash -n "$f" 2>/dev/null || { echo "syntax error: $f" >&2; BAD=1; }
  done
  LEFT=$(grep -rhoE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' "$TARGET/bin" "$TARGET"/precheck-*.sh "$TARGET/PLAYBOOK.md" "$TARGET/playbook" "$TARGET/prompts" "$TARGET/scorers" "$TARGET/bots-rendered" 2>/dev/null | sort -u | tr '\n' ' ')
  [ -z "$LEFT" ] || { echo "unreplaced placeholders: $LEFT" >&2; BAD=1; }
  NEW_VERSION=$(template_version)
  RECORD_VERSION="$PREV_VERSION"
  INCOMPLETE_VERSION="$PREV_INCOMPLETE"
  if [ -n "${SF_UPGRADE_ALLOW+x}" ]; then
    # A selected-subset apply (bin/install-fix.sh) leaves the version fields exactly as they were.
    INCOMPLETE_VERSION="$PREV_INCOMPLETE"
  elif [ "$CONFLICTS" = 0 ] && [ "$BAD" = 0 ]; then
    RECORD_VERSION="$NEW_VERSION"
    INCOMPLETE_VERSION=""
  elif [ -n "$NEW_VERSION" ] && [ "$NEW_VERSION" != "$PREV_VERSION" ]; then
    INCOMPLETE_VERSION="$NEW_VERSION"
  fi
  if [ "$CHANGED" -gt 0 ] || [ "$REFRESHED" -gt 0 ] || [ "$RECORD_VERSION" != "$PREV_VERSION" ] || [ "$INCOMPLETE_VERSION" != "$PREV_INCOMPLETE" ]; then
    restore_track "snapshot/manifest.json" || exit 1
    restore_mark_replaced "snapshot/manifest.json" || exit 1
    write_manifest "$RECORD_VERSION" "$INCOMPLETE_VERSION" || { echo "failed to rebuild $SNAP/manifest.json" >&2; exit 1; }
  fi
  echo "Upgrade summary: $CHANGED file(s) upgraded, $REFRESHED snapshot(s) refreshed, $CONFLICTS conflict(s). The policy was not changed."
  if [ -n "$NEW_VERSION" ] && [ "$RECORD_VERSION" != "$NEW_VERSION" ]; then
    if [ "$CONFLICTS" -gt 0 ]; then
      if [ "$INCOMPLETE_VERSION" = "$NEW_VERSION" ]; then
        echo "Version not advanced: $CONFLICTS conflict(s) left; the install still records ${PREV_VERSION:-unknown} and marks $NEW_VERSION incomplete."
      else
        echo "Version not advanced: $CONFLICTS conflict(s) left; the install still records ${PREV_VERSION:-unknown}."
      fi
    elif [ -n "${SF_UPGRADE_ALLOW+x}" ]; then
      echo "Version not advanced: partial upgrade applied only selected files; the install still records ${PREV_VERSION:-unknown}."
    elif [ "$INCOMPLETE_VERSION" = "$NEW_VERSION" ]; then
      echo "Version not advanced: the upgrade finished with problems; the install still records ${PREV_VERSION:-unknown} and marks $NEW_VERSION incomplete."
    else
      echo "Version not advanced: the upgrade finished with problems; the install still records ${PREV_VERSION:-unknown}."
    fi
  fi
  UPGRADE_NORMAL=1
  [ "$BAD" = 0 ] || { echo "upgrade finished with problems, see above" >&2; exit 1; }
  exit 0
fi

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
for v in "$PROJECT_NAME" "$GITHUB_REPO" "$TEAM" "$CHECKOUT_PATH" "$LINEAR_WORKSPACE" "$CHECKS_RE" "${PROJECT_SLUG:-}" "${FACTORY_LEAD_BOT_ID:-}"; do
  if looks_like_secret "$v"; then echo "refusing: a value looks like a secret. This script never needs a token." >&2; exit 1; fi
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

# ---- optional extra test on a Mac or Windows computer before merging ----
PM_DEFAULT_LABEL="ci: macos"
PM_DEFAULT_WAIT=180
PM_CHOSEN=0; PM_STATUS=""; PM_LABEL="$PM_DEFAULT_LABEL"; PM_WAIT="$PM_DEFAULT_WAIT"; PM_WRITE_WAIT=0; PM_WAIT_NOTE=" by default"
trim_pm() { local v="$1"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"; printf '%s' "$v"; }
valid_pm_value() { # VALUE DESCRIPTION MAX_LENGTH
  local v="$1" desc="$2" max="$3"
  [ -n "$v" ] || { echo "refusing: the $desc must not be empty" >&2; return 1; }
  case "$v" in *[[:cntrl:]]*) echo "refusing: the $desc contains a control character" >&2; return 1;; esac
  [ "${#v}" -le "$max" ] || { echo "refusing: the $desc is longer than $max characters" >&2; return 1; }
  looks_like_secret "$v" && { echo "refusing: the $desc looks like a secret" >&2; return 1; }
  return 0
}
ask_pm_value() { # VAR PROMPT DESCRIPTION MAX_LENGTH [DEFAULT]
  local var="$1" prompt="$2" desc="$3" max="$4" def="${5:-}" ans try
  for try in 1 2 3; do
    ans=""
    read -r -p "$prompt" ans || ans=""
    ans=$(trim_pm "$ans")
    [ -n "$ans" ] || ans="$def"
    if valid_pm_value "$ans" "$desc" "$max"; then
      printf -v "$var" '%s' "$ans"
      return 0
    fi
    [ "$try" = 3 ] || echo "Please try again." >&2
  done
  return 1
}
EXISTING_PM=""; EXISTING_PML=""; EXISTING_PMW=""
read_existing_pm() { # read the same project's setting from an existing policy; return 1 when unreadable
  local out
  EXISTING_PM=""; EXISTING_PML=""; EXISTING_PMW=""
  out=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].preMergeStatus // empty' "$POLICY" 2>/dev/null) || return 1
  EXISTING_PM="$out"
  if [ -n "$EXISTING_PM" ]; then
    out=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].preMergeStatusLabel // empty' "$POLICY" 2>/dev/null) || return 1
    EXISTING_PML="$out"
    out=$(jq -r --arg p "$PROJECT_NAME" '.repositories[$p].preMergeStatusWaitMinutes // empty' "$POLICY" 2>/dev/null) || return 1
    EXISTING_PMW="$out"
  fi
  return 0
}
PM_HAS_EXISTING=0
if [ "$FORCE" = 1 ] && [ "$ADD" = 0 ] && [ -f "$POLICY" ]; then
  if read_existing_pm; then
    [ -n "$EXISTING_PM" ] && PM_HAS_EXISTING=1
  elif [ -z "${PRE_MERGE_STATUS+x}" ]; then
    echo "refusing: the extra test setting in $POLICY could not be read. Fix that file, or set PRE_MERGE_STATUS (empty for no extra test) and run again." >&2
    exit 1
  fi
fi
PM_LABEL_GIVEN=0
if [ -n "${PRE_MERGE_STATUS_LABEL+x}" ] && [ -n "$PRE_MERGE_STATUS_LABEL" ]; then PM_LABEL_GIVEN=1; fi
if [ -n "${PRE_MERGE_STATUS+x}" ] && [ -z "$PRE_MERGE_STATUS" ] && [ "$PM_LABEL_GIVEN" = 1 ]; then
  echo "refusing: PRE_MERGE_STATUS_LABEL was given together with an empty PRE_MERGE_STATUS; a label cannot be kept without a commit status. Set a commit status or unset the label." >&2
  exit 1
fi
if [ -n "${PRE_MERGE_STATUS+x}" ]; then
  if [ -z "$PRE_MERGE_STATUS" ]; then
    if [ "$PM_HAS_EXISTING" = 1 ]; then
      echo "removing the extra test setting already in the policy for $PROJECT_NAME: $EXISTING_PM (removed because PRE_MERGE_STATUS is empty)"
    fi
  else
    PM_STATUS=$(trim_pm "$PRE_MERGE_STATUS")
    valid_pm_value "$PM_STATUS" "commit status name" 255 || exit 1
    if [ "$PM_LABEL_GIVEN" = 1 ]; then
      PM_LABEL=$(trim_pm "$PRE_MERGE_STATUS_LABEL")
      valid_pm_value "$PM_LABEL" "pull request label" 50 || exit 1
    elif [ "$PM_HAS_EXISTING" = 1 ]; then
      PM_LABEL="${EXISTING_PML:-$PM_DEFAULT_LABEL}"
    else
      PM_LABEL="$PM_DEFAULT_LABEL"
    fi
    if [ "$PM_HAS_EXISTING" = 1 ]; then
      OLD_LABEL="${EXISTING_PML:-$PM_DEFAULT_LABEL}"
      if [ "$PM_LABEL_GIVEN" = 1 ]; then
        echo "replacing the extra test setting already in the policy for $PROJECT_NAME: $EXISTING_PM (replaced by $PM_STATUS), pull request label $OLD_LABEL (replaced by $PM_LABEL)"
      else
        echo "replacing the extra test setting already in the policy for $PROJECT_NAME: $EXISTING_PM (replaced by $PM_STATUS), keeping the pull request label $OLD_LABEL"
      fi
      if [ -n "$EXISTING_PMW" ]; then
        PM_WAIT="$EXISTING_PMW"
        PM_WRITE_WAIT=1
        PM_WAIT_NOTE=""
      fi
    fi
    PM_CHOSEN=1
  fi
elif [ "$PM_LABEL_GIVEN" = 1 ]; then
  if [ "$PM_HAS_EXISTING" = 1 ]; then
    OLD_LABEL="${EXISTING_PML:-$PM_DEFAULT_LABEL}"
    PM_LABEL=$(trim_pm "$PRE_MERGE_STATUS_LABEL")
    valid_pm_value "$PM_LABEL" "pull request label" 50 || exit 1
    PM_STATUS="$EXISTING_PM"
    if [ -n "$EXISTING_PMW" ]; then
      PM_WAIT="$EXISTING_PMW"
      PM_WRITE_WAIT=1
      PM_WAIT_NOTE=""
    fi
    PM_CHOSEN=1
    echo "changing the pull request label of the extra test setting already in the policy for $PROJECT_NAME: $OLD_LABEL (changed to $PM_LABEL); keeping the commit status $PM_STATUS"
  else
    echo "refusing: PRE_MERGE_STATUS_LABEL was given without PRE_MERGE_STATUS; PRE_MERGE_STATUS is needed too. Set PRE_MERGE_STATUS, or unset PRE_MERGE_STATUS_LABEL." >&2
    exit 1
  fi
elif [ "$PM_HAS_EXISTING" = 1 ]; then
  PM_STATUS="$EXISTING_PM"
  PM_LABEL="${EXISTING_PML:-$PM_DEFAULT_LABEL}"
  if [ -n "$EXISTING_PMW" ]; then
    PM_WAIT="$EXISTING_PMW"
    PM_WRITE_WAIT=1
    PM_WAIT_NOTE=""
  fi
  PM_CHOSEN=1
  echo "keeping the extra test setting already in the policy for $PROJECT_NAME: $PM_STATUS"
elif [ -t 0 ]; then
  PM_ANSWER=""
  read -r -p "Optional: one more test run on a Mac or Windows computer, right before each merge.
Most websites do not need this, and it makes every merge slower: the factory waits for that test run before it merges.
Your project must already have such a test in its GitHub or GitLab project. The factory never creates one.
Short guide with a small example workflow for macOS and for Windows: docs/guide/pre-merge-test.md
Does this project need an extra test on a Mac or Windows computer before merging? [y/N] " PM_ANSWER || PM_ANSWER=""
  case "$PM_ANSWER" in
    y|Y|yes|YES)
      ask_pm_value PM_STATUS "Name of the commit status that test posts (for example: tests macOS): " "commit status name" 255 || exit 1
      ask_pm_value PM_LABEL "Pull request label that starts that test [ci: macos]: " "pull request label" 50 "$PM_DEFAULT_LABEL" || exit 1
      PM_CHOSEN=1;;
  esac
fi

# Pass data as JSON arguments, including regex backslashes and quoted names.
block=$(jq -nc --arg path "$CHECKOUT_PATH" --arg github "$GITHUB_REPO" --arg slug "$PROJECT_SLUG" \
  --arg team "$TEAM" --arg checksRe "$CHECKS_RE" \
  '{ $path, $github, $slug, $team, $checksRe, baseBranch:"main", requiredCheckCount:2 }') || exit 1
if [ "$PM_CHOSEN" = 1 ]; then
  block=$(printf '%s' "$block" | jq -c --arg pms "$PM_STATUS" --arg pml "$PM_LABEL" \
    '. + {preMergeStatus:$pms, preMergeStatusLabel:$pml}') || exit 1
  if [ "$PM_WRITE_WAIT" = 1 ]; then
    block=$(printf '%s' "$block" | jq -c --argjson pmw "$PM_WAIT" \
      '. + {preMergeStatusWaitMinutes:$pmw}') || exit 1
  fi
fi
write_policy() {
  local file
  file=$(mktemp "$TARGET/.policy.XXXXXX") || return 1
  printf '%s\n' "$1" > "$file" && mv "$file" "$POLICY" || { rm -f "$file"; return 1; }
}

# ---- plan ----
echo "Target:           $TARGET"
echo "Project:          $PROJECT_NAME ($GITHUB_REPO, Linear team $TEAM, workspace $LINEAR_WORKSPACE)"
echo "Checkout:         $CHECKOUT_PATH"
echo "Required checks:  $CHECKS_RE"
if [ "$PM_CHOSEN" = 1 ]; then
  echo "Extra test before merging: $PM_STATUS, started by the pull request label $PM_LABEL (wait $PM_WAIT minutes$PM_WAIT_NOTE)"
else
  echo "Extra test before merging: none (most projects)"
fi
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
    echo "dry run: an install exists. --force would move its files into $TARGET/backups/init-<timestamp>/ and install bin/ shim/ prechecks, PLAYBOOK.md, playbook/, intake-policy.json (enabled false), prompts/, scorers/ and bots-rendered/. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  elif [ -f "$TARGET/intake-policy.json" ]; then
    echo "dry run: an install already exists, so a real run would refuse without --force. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  else
    echo "dry run: would install bin/ shim/ prechecks, PLAYBOOK.md, playbook/, intake-policy.json (enabled false), prompts/, scorers/ and bots-rendered/ into $TARGET. A real install writes snapshot/ with rendered copies and snapshot/manifest.json. Nothing written."
  fi
  exit 0
fi
if [ -f "$TARGET/intake-policy.json" ] && [ $FORCE = 0 ]; then
  echo "refusing: $TARGET/intake-policy.json already exists. Use --force to replace it (old files are moved to $TARGET/backups/)." >&2; exit 1
fi

# ---- install ----
STAMP=$(date -u +%Y%m%dT%H%M%SZ); BK="$TARGET/backups/init-$STAMP"
mkdir -p "$TARGET"/{bin,shim,state/claims,state/locks,state/running,logs,tmp,prompts,scorers,bots-rendered,backups}
keep() { [ -e "$1" ] && { mkdir -p "$BK/$(dirname "${1#$TARGET/}")"; mv "$1" "$BK/${1#$TARGET/}"; }; return 0; }
keep "$SNAP"
snap() { # REL_PATH - mirror the just-installed file into the snapshot
  mkdir -p "$SNAP/$(dirname "$1")"
  cp "$TARGET/$1" "$SNAP/$1" || exit 1
}
inst() { # SRC DST_RELATIVE_TO_TARGET [exe]
  keep "$TARGET/$2"; mkdir -p "$(dirname "$TARGET/$2")"
  if [ "${3:-}" = exe ]; then
    cp "$HERE/$1" "$TARGET/$2" && chmod u+w,+x "$TARGET/$2" || exit 1
  else
    render "$HERE/$1" "$TARGET/$2" || exit 1
  fi
  snap "$2"
}
for f in "$HERE"/bin/*.sh; do [ -e "$f" ] || continue; inst "bin/$(basename "$f")" "bin/$(basename "$f")" exe; done
for f in "$HERE"/shim/*; do [ -e "$f" ] || continue; inst "shim/$(basename "$f")" "shim/$(basename "$f")" exe; done
for f in "$HERE"/prechecks/*.sh; do [ -e "$f" ] || continue; inst "prechecks/$(basename "$f")" "$(basename "$f")" exe; done
inst docs/PLAYBOOK.md PLAYBOOK.md
for f in "$HERE"/docs/playbook/*.md; do [ -e "$f" ] || continue; inst "docs/playbook/$(basename "$f")" "playbook/$(basename "$f")"; done
initial=$(jq --arg p "$PROJECT_NAME" --arg w "$LINEAR_WORKSPACE" --argjson b "$block" '
  .linear.workspace=$w | .linear.projects=[$p] | .linear.teams=[$b.team] | .repositories={($p):$b}
' "$HERE/policy/intake-policy.example.json") || exit 1
keep "$POLICY"
write_policy "$initial" || exit 1
for f in "$HERE"/automations/*.txt; do [ -e "$f" ] || continue; inst "automations/$(basename "$f")" "prompts/$(basename "$f")"; done
inst automations/create-automations.sh prompts/create-automations.sh exe
for d in "$HERE"/ofs/scorers/*/; do [ -d "$d" ] || continue; n=$(basename "$d"); inst "ofs/scorers/$n/scorer.md" "scorers/$n/scorer.md"; done
for d in "$HERE"/bots/*/; do [ -d "$d" ] || continue; n=$(basename "$d"); inst "bots/$n/SOUL.md" "bots-rendered/$n/SOUL.md"; done

write_manifest "$(template_version)" || exit 1

# ---- checks on what was installed ----
BAD=0
jq -e . "$TARGET/intake-policy.json" >/dev/null 2>&1 || { echo "installed policy is not valid JSON" >&2; BAD=1; }
for f in "$TARGET"/bin/*.sh "$TARGET"/precheck-*.sh "$TARGET"/prompts/create-automations.sh; do
  [ -e "$f" ] || continue
  bash -n "$f" 2>/dev/null || { echo "syntax error: $f" >&2; BAD=1; }
done
LEFT=$(grep -rhoE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' "$TARGET/bin" "$TARGET"/precheck-*.sh "$TARGET/intake-policy.json" "$TARGET/PLAYBOOK.md" "$TARGET/playbook" "$TARGET/prompts" "$TARGET/scorers" "$TARGET/bots-rendered" 2>/dev/null | sort -u | tr '\n' ' ')
[ -z "$LEFT" ] || { echo "unreplaced placeholders: $LEFT" >&2; BAD=1; }
echo "policy: enabled=$(jq -r .enabled "$TARGET/intake-policy.json"), merge.mode=$(jq -r .merge.mode "$TARGET/intake-policy.json"), allowBotMerge=$(jq -r .merge.allowBotMerge "$TARGET/intake-policy.json")"
echo "Remaining placeholders in the policy you must fill by hand (models, the owner approval date, excluded projects):"
grep -n '"<' "$TARGET/intake-policy.json" | sed 's/^/  /'
[ "$FACTORY_LEAD_BOT_ID" != "<factory-lead-bot-id>" ] || echo "Reminder: after you create the Factory Lead bot, put its Orca bot id where the Architect SOUL.md says <factory-lead-bot-id> ($TARGET/bots-rendered/architect/SOUL.md)."
cat <<EOF

Installed into $TARGET. The master switch is OFF. Next, in order (details in setup/INSTALL.md):
  1. Edit $TARGET/intake-policy.json: models (exact OpenCode ids from 'opencode models', or claude/<model> for Claude Code), excludedProjects, limits.
  2. Create the Linear labels listed in INSTALL.md and the ten Orca bots; copy each $TARGET/bots-rendered/<name>/SOUL.md into its bot folder.
  3. cd $TARGET && review and run prompts/create-automations.sh (it only creates Orca automations).
  4. Dry run: bin/watchdog.sh --dry, bin/recover.sh --dry, bin/approvals.sh --dry, bin/release-holds.sh --dry, bin/remediate.sh --dry; run each precheck and read its exit code.
  5. Only then set "enabled": true, with merge.mode onApproval and allowBotMerge false, and drive one low-risk ticket.
EOF
[ $BAD = 0 ] || { echo "install finished with problems, see above" >&2; exit 1; }
exit 0
