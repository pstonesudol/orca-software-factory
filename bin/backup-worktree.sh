#!/bin/bash
# backup-worktree.sh <worktree-path> <ticket-key>
# Copy uncommitted files from a worktree into a unique backups/workspace-<UTC-stamp>.<rand>/ directory
# with relative paths preserved, then keep only the newest FACTORY_WORKSPACE_BACKUP_KEEP workspace
# backups (default 10). Backup root: SF_TARGET (default $HOME/.orca/software-factory). No-op with
# exit 0 when the worktree is missing or clean. Exits 1 (after a warning on stderr) if a file git
# lists cannot be found or copied, so a caller can keep the worktree instead of losing data.
# Destination creation, copying and retention pruning run under the shared "workspace-backup"
# lock (bin/lock.sh), so two overlapping calls never prune each other's in-flight backup.
set -u
. "$(dirname "$0")/lib.sh"
WORKTREE="${1:-}"
TICKET="${2:-}"
TARGET="${SF_TARGET:-$SF}"
BACKUP_ROOT="$TARGET/backups"
KEEP="${FACTORY_WORKSPACE_BACKUP_KEEP:-10}"
case "$KEEP" in ""|*[!0-9]*|0) KEEP=10;; esac

nothing() {
  echo "nothing to back up"
  log "$TICKET" backup "nothing to back up"
  exit 0
}

if [ -z "$WORKTREE" ] || [ ! -d "$WORKTREE" ]; then nothing; fi

STATUS_FILE=$(mktemp "$TMP/backup-worktree-status.XXXXXX") || { echo "backup-worktree: could not create a status temp file" >&2; exit 1; }
trap 'rm -f "$STATUS_FILE"' EXIT
if ! git -C "$WORKTREE" status --porcelain=v1 -z --untracked-files=all > "$STATUS_FILE" 2>/dev/null; then
  echo "backup-worktree: git status failed in $WORKTREE" >&2
  exit 1
fi

FILES=()
while IFS= read -r -d '' entry; do
  [ -n "$entry" ] || continue
  status=${entry:0:2}
  path=${entry:3}
  case "$status" in
    # -z mode follows a rename/copy entry with a second NUL-terminated field holding the
    # original path; consume it so it is not mistaken for the next status entry. R/C can
    # appear in either status column (e.g. " R" for an unstaged rename after `git add -N`).
    *R*|*C*) IFS= read -r -d '' _orig || true ;;
  esac
  [ -n "$path" ] || continue
  # A deletion is correctly reported by git status; there is nothing left in
  # the worktree to back up for it, so it is not a failure.
  case "$status" in *D*) continue;; esac
  if [ ! -e "$WORKTREE/$path" ] && [ ! -L "$WORKTREE/$path" ]; then
    echo "backup-worktree: $path listed by git status but not found in worktree" >&2
    exit 1
  fi
  FILES+=("$path")
done < "$STATUS_FILE"

[ "${#FILES[@]}" -gt 0 ] || nothing

# A shared lock serializes destination creation, copying and retention pruning across
# concurrent invocations (e.g. two worktrees finishing at the same time). Without it, two
# overlapping backups each exclude only their own destination from retention, so one can
# prune the other's still-copying destination and, with a tight KEEP, neither survives.
LOCK_BIN="$(dirname "$0")/lock.sh"
LOCK_NAME=workspace-backup
LOCK_OWNER="backup-worktree.$$"
LOCK_MAX_AGE_MIN="${FACTORY_WORKSPACE_BACKUP_LOCK_MAX_AGE_MIN:-10}"
LOCK_WAIT_SEC="${FACTORY_WORKSPACE_BACKUP_LOCK_WAIT_SEC:-120}"
lock_release() { "$LOCK_BIN" release "$LOCK_NAME" "$LOCK_OWNER" >/dev/null 2>&1; }
lock_end=$(( $(now_epoch) + LOCK_WAIT_SEC ))
until "$LOCK_BIN" acquire "$LOCK_NAME" "$LOCK_OWNER" "$LOCK_MAX_AGE_MIN"; do
  if [ "$(now_epoch)" -ge "$lock_end" ]; then
    echo "backup-worktree: timed out waiting for the $LOCK_NAME lock" >&2
    exit 1
  fi
  sleep 0.2
done
trap 'lock_release; rm -f "$STATUS_FILE"' EXIT

mkdir -p "$BACKUP_ROOT" || { echo "backup-worktree: could not create $BACKUP_ROOT" >&2; exit 1; }
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
DEST=$(mktemp -d "$BACKUP_ROOT/workspace-$STAMP.XXXXXX") || { echo "backup-worktree: could not create a backup directory under $BACKUP_ROOT" >&2; exit 1; }
COUNT=0
for path in "${FILES[@]}"; do
  src="$WORKTREE/$path"
  dst="$DEST/$path"
  mkdir -p "$(dirname "$dst")" || { echo "backup-worktree: could not create directory for $path" >&2; exit 1; }
  cp -pR "$src" "$dst" || { echo "backup-worktree: could not copy $path" >&2; exit 1; }
  COUNT=$((COUNT + 1))
done

# Order candidates by birth time, oldest first, so two backups stamped the same
# second are pruned by creation order rather than by how their random mktemp
# suffix happens to sort. The backup just created (DEST) is excluded from the
# candidate list so retention pruning can never remove it.
DIRS=()
while IFS= read -r line; do
  dir=${line#* }
  [ -n "$dir" ] && [ "$dir" != "$DEST" ] && DIRS+=("$dir")
done < <(
  for d in "$BACKUP_ROOT"/workspace-*/; do
    [ -d "$d" ] || continue
    d=${d%/}
    [ "$d" = "$DEST" ] && continue
    bt=$(stat -f '%B' "$d" 2>/dev/null) || bt=$(stat -c '%W' "$d" 2>/dev/null) || continue
    printf '%s %s\n' "$bt" "$d"
  done | sort -n
)
# One extra slot is reserved for DEST, which was excluded above but still
# counts toward KEEP.
REMOVE=$(( ${#DIRS[@]} + 1 - KEEP ))
i=0
while [ "$i" -lt "$REMOVE" ]; do
  rm -rf "${DIRS[$i]}"
  i=$((i + 1))
done

echo "$DEST"
log "$TICKET" backup "backed up $COUNT file(s) to $DEST"
exit 0
