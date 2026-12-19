#!/bin/bash
# backup-worktree.sh <worktree-path> <ticket-key>
# Copy uncommitted files from a worktree into a unique backups/workspace-<UTC-stamp>.<rand>/ directory
# with relative paths preserved, then keep only the newest FACTORY_WORKSPACE_BACKUP_KEEP workspace
# backups (default 10). Backup root: SF_TARGET (default $HOME/.orca/software-factory). No-op with
# exit 0 when the worktree is missing or clean. Exits 1 (after a warning on stderr) if a file git
# lists cannot be found or copied, so a caller can keep the worktree instead of losing data.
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

FILES=()
while IFS= read -r -d '' entry; do
  [ -n "$entry" ] || continue
  status=${entry:0:2}
  path=${entry:3}
  case "$status" in
    # -z mode follows a rename/copy entry with a second NUL-terminated field holding the
    # original path; consume it so it is not mistaken for the next status entry.
    R*|C*) IFS= read -r -d '' _orig || true ;;
  esac
  [ -n "$path" ] || continue
  if [ ! -e "$WORKTREE/$path" ]; then
    echo "backup-worktree: $path listed by git status but not found in worktree" >&2
    exit 1
  fi
  FILES+=("$path")
done < <(git -C "$WORKTREE" status --porcelain=v1 -z --untracked-files=all 2>/dev/null)

[ "${#FILES[@]}" -gt 0 ] || nothing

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

DIRS=()
while IFS= read -r dir; do
  [ -n "$dir" ] && DIRS+=("$dir")
done < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'workspace-*' -print 2>/dev/null | sort)
REMOVE=$(( ${#DIRS[@]} - KEEP ))
i=0
while [ "$i" -lt "$REMOVE" ]; do
  rm -rf "${DIRS[$i]}"
  i=$((i + 1))
done

echo "$DEST"
log "$TICKET" backup "backed up $COUNT file(s) to $DEST"
exit 0
