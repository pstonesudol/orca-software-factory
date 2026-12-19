#!/bin/bash
# backup-worktree.sh <worktree-path> <ticket-key>
# Copy uncommitted files from a worktree into backups/workspace-<UTC-stamp>/ with relative paths preserved,
# then keep only the newest FACTORY_WORKSPACE_BACKUP_KEEP workspace backups (default 10).
# Backup root: SF_TARGET (default $HOME/.orca/software-factory). No-op with exit 0 when the worktree is
# missing or clean.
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
while IFS= read -r line; do
  [ -n "$line" ] || continue
  status=${line:0:2}
  path=${line:3}
  case "$status" in
    R*|C*) path=${path#* -> } ;;
  esac
  case "$path" in
    '"'*'"') path=${path#\"}; path=${path%\"} ;;
  esac
  [ -n "$path" ] || continue
  [ -e "$WORKTREE/$path" ] || continue
  FILES+=("$path")
done < <(git -C "$WORKTREE" -c core.quotePath=false status --porcelain=v1 --untracked-files=all 2>/dev/null)

[ "${#FILES[@]}" -gt 0 ] || nothing

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
DEST="$BACKUP_ROOT/workspace-$STAMP"
mkdir -p "$DEST" || { echo "backup-worktree: could not create $DEST" >&2; exit 1; }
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
