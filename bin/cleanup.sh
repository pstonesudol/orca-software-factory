#!/bin/bash
# cleanup.sh [--dry] [--pending]
# Remove finished factory workspaces (merged-done or canceled-clean) after backing up uncommitted files,
# and remove stale scoring leftovers whose scorer lock is not held and that are older than the age threshold.
# --dry prints the same decisions and changes nothing. --pending is the local-only read-only gate: exit 0 when a
# done claim workspace or an aged unlocked scoring leftover exists, 1 when nothing is pending, 2 on its own failure.
# Exit codes for the sweep: 0 ran (held items are normal), 1 a backup or removal failed, 2 a setup failure.
. "$(dirname "$0")/lib.sh"
# shellcheck disable=SC2034 # read by bin/forge.sh's cr_* functions at call time
FORGE_READONLY=1   # this script only reads the forge; workspace removal is local through orca

DRY=0; PENDING=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry) DRY=1;;
    --pending) PENDING=1;;
    *) echo "cleanup: unknown option: $1" >&2; exit 2;;
  esac
  shift
done
if [ "$DRY" = 1 ] && [ "$PENDING" = 1 ]; then
  echo "cleanup: --dry and --pending cannot be combined" >&2
  exit 2
fi

LOCK_BIN="$SF/bin/lock.sh"
BACKUP_BIN="$SF/bin/backup-worktree.sh"
[ -x "$LOCK_BIN" ] || { echo "cleanup: lock.sh not found or not executable: $LOCK_BIN" >&2; exit 2; }
[ -x "$BACKUP_BIN" ] || { echo "cleanup: backup-worktree.sh not found or not executable: $BACKUP_BIN" >&2; exit 2; }

WORKSPACES="$HOME/orca/workspaces/$REPO_NAME"
AGE_HOURS="${FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS:-24}"
case "$AGE_HOURS" in ""|*[!0-9]*|0) AGE_HOURS=24;; esac
MAX_AGE_SEC=$(( AGE_HOURS * 3600 ))

REMOVED_WS=0
REMOVED_SCORE=0
HELD=0
FAILED=0

is_checkout() { # PATH
  local a b
  [ -d "$1" ] || return 1
  a=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  b=$(cd "$CHECKOUT" 2>/dev/null && pwd -P) || b="$CHECKOUT"
  [ "$a" = "$b" ]
}

is_aged() { # PATH: 0 older than threshold, 1 younger, 2 age unreadable
  local m now
  m=$(stat -f '%m' "$1" 2>/dev/null) || m=$(stat -c '%Y' "$1" 2>/dev/null) || return 2
  [[ "$m" =~ ^[0-9]+$ ]] || return 2
  now=$(now_epoch)
  [ $(( now - m )) -gt "$MAX_AGE_SEC" ] && return 0
  return 1
}

hold_item() { # NAME REASON
  echo "hold $1: $2"
  HELD=$((HELD + 1))
}

score_workspace_pr() { # NAME -> sets SW_PR
  local rest
  case "$1" in
    "score-$PROJECT_SLUG-"*) rest=${1#"score-$PROJECT_SLUG-"} ;;
    *) return 1 ;;
  esac
  if [[ "$rest" =~ ^([0-9]+)-[0-9]+$ ]]; then
    SW_PR=${BASH_REMATCH[1]}
    return 0
  fi
  return 1
}

score_evidence_pr() { # NAME -> sets SE_PR
  if [[ "$1" =~ ^score-([0-9]+)\..+$ ]]; then
    SE_PR=${BASH_REMATCH[1]}
    return 0
  fi
  return 1
}

remove_workspace() { # NAME DIR KEY REASON
  local name=$1 W=$2 KEY=$3 reason=$4 BK_OUT BRC DETAIL
  if [ "$DRY" = 1 ]; then
    echo "removed $name ($reason)"
    REMOVED_WS=$((REMOVED_WS + 1))
    return 0
  fi
  BK_OUT=$("$BACKUP_BIN" "$W" "$KEY" 2>&1); BRC=$?
  if [ $BRC -ne 0 ]; then
    DETAIL=$(printf '%s' "$BK_OUT" | tr '\n' ' ' | cut -c1-300)
    echo "failed $name: backup failed${DETAIL:+: $DETAIL}"
    log "$KEY" cleanup "REMOVAL FAILED: backup failed for workspace $name${DETAIL:+: $DETAIL}"
    FAILED=$((FAILED + 1))
    return 0
  fi
  rm -f "$W/FACTORY_PLAN.md"
  orca worktree rm --worktree "path:$W" --force --delete-branch >/dev/null 2>&1
  git -C "$CHECKOUT" worktree prune >/dev/null 2>&1
  if [ -d "$W" ]; then
    echo "failed $name: workspace still exists after removal"
    log "$KEY" cleanup "REMOVAL FAILED: workspace $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name ($reason)"
  log "$KEY" cleanup "removed workspace $name ($reason)"
  REMOVED_WS=$((REMOVED_WS + 1))
  return 0
}

process_workspace() { # NAME DIR
  local name=$1 W=$2 base num KEY F STAGE CRS CRC OPEN LATEST_N LATEST_S VIEW VRC VSTATE
  local SRC COUNT TJ CANCELED
  if ! [[ "$name" =~ ^([a-z0-9]+)-([0-9]+)(-.*)?$ ]]; then
    hold_item "$name" "unrecognized workspace name"
    return 0
  fi
  base=${BASH_REMATCH[1]}; num=${BASH_REMATCH[2]}
  KEY=$(printf '%s-%s' "$base" "$num" | tr 'a-z' 'A-Z')

  F="$(claim_dir "$KEY")/state.json"
  STAGE=""
  if [ -e "$F" ]; then
    if [ ! -f "$F" ] || ! STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null); then
      hold_item "$name" "failed to read claim $KEY"
      return 0
    fi
    if [ -z "$STAGE" ]; then
      hold_item "$name" "claim $KEY has no stage"
      return 0
    fi
    if [ "$STAGE" != "done" ] && [ "$STAGE" != "released" ]; then
      hold_item "$name" "active claim (stage $STAGE)"
      return 0
    fi
  fi

  CRS=$(cr_list "$REPO_GH" number,state --head "factory/$KEY" --state all 2>/dev/null); CRC=$?
  if [ $CRC -ne 0 ] || ! printf '%s\n' "$CRS" | jq -e 'type == "array"' >/dev/null 2>&1; then
    hold_item "$name" "failed to read change requests for factory/$KEY"
    return 0
  fi
  OPEN=$(printf '%s\n' "$CRS" | jq -r '[.[] | select(((.state // "") | ascii_downcase) == "open")] | length' 2>/dev/null)
  if [ -z "$OPEN" ]; then
    hold_item "$name" "failed to parse change requests for factory/$KEY"
    return 0
  fi
  if [ "$OPEN" != "0" ]; then
    hold_item "$name" "open pull request on factory/$KEY"
    return 0
  fi
  if ! LATEST_N=$(printf '%s\n' "$CRS" | jq -r '.[0].number // empty' 2>/dev/null); then
    hold_item "$name" "failed to parse change requests for factory/$KEY"
    return 0
  fi
  LATEST_S=$(printf '%s\n' "$CRS" | jq -r '((.[0].state // "") | ascii_downcase)' 2>/dev/null)

  if [ "$STAGE" = "done" ] && [ -n "$LATEST_N" ] && [ "$LATEST_S" = "merged" ]; then
    VIEW=$(cr_view "$REPO_GH" "$LATEST_N" state 2>/dev/null); VRC=$?
    if [ $VRC -ne 0 ] || ! VSTATE=$(printf '%s\n' "$VIEW" | jq -r '((.state // "") | ascii_downcase)' 2>/dev/null) || [ -z "$VSTATE" ]; then
      hold_item "$name" "failed to read change request #$LATEST_N state for factory/$KEY"
      return 0
    fi
    if [ "$VSTATE" != "merged" ]; then
      hold_item "$name" "claim stage done but change request #$LATEST_N is $VSTATE, not merged"
      return 0
    fi
    remove_workspace "$name" "$W" "$KEY" merged-done
    return 0
  fi

  git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$KEY"; SRC=$?
  if [ $SRC -ne 0 ] && [ $SRC -ne 1 ]; then
    hold_item "$name" "failed to read branch factory/$KEY"
    return 0
  fi
  if [ $SRC -eq 0 ]; then
    COUNT=$(git -C "$CHECKOUT" rev-list --count "origin/$BASE_BRANCH..factory/$KEY" 2>/dev/null)
    if ! [[ "$COUNT" =~ ^[0-9]+$ ]]; then
      hold_item "$name" "failed to read unmerged commits of factory/$KEY"
      return 0
    fi
    if [ "$COUNT" -gt 0 ]; then
      hold_item "$name" "branch factory/$KEY has $COUNT unmerged commit(s)"
      return 0
    fi
  fi

  if ! TJ=$(orca linear issue "$KEY" --json 2>/dev/null); then
    hold_item "$name" "failed to read Linear ticket $KEY"
    return 0
  fi
  if ! printf '%s\n' "$TJ" | jq -e '.result.issue | type == "object"' >/dev/null 2>&1; then
    hold_item "$name" "failed to read Linear ticket $KEY"
    return 0
  fi
  CANCELED=$(printf '%s\n' "$TJ" | jq -r '((.result.issue.state.name // "") == "Canceled") or (((.result.issue.state.type? // "") | ascii_downcase) == "canceled")' 2>/dev/null)
  if [ "$CANCELED" != "true" ] && [ "$CANCELED" != "false" ]; then
    hold_item "$name" "failed to read Linear ticket $KEY state"
    return 0
  fi
  if [ "$CANCELED" != "true" ]; then
    case "$STAGE" in
      done) hold_item "$name" "claim stage done but no merged change request for factory/$KEY" ;;
      released) hold_item "$name" "claim stage released and ticket is not Canceled" ;;
      *) hold_item "$name" "no claim and ticket is not Canceled" ;;
    esac
    return 0
  fi
  remove_workspace "$name" "$W" "$KEY" canceled-clean
  return 0
}

process_scoring_workspace() { # NAME DIR
  local name=$1 W=$2 pr aged
  if ! score_workspace_pr "$name"; then
    hold_item "$name" "unrecognized scoring workspace name"
    return 0
  fi
  pr=$SW_PR
  if "$LOCK_BIN" show "score-$PROJECT_SLUG-$pr" >/dev/null 2>&1; then
    hold_item "$name" "scorer lock score-$PROJECT_SLUG-$pr held"
    return 0
  fi
  is_aged "$W"; aged=$?
  if [ $aged -eq 2 ]; then
    hold_item "$name" "failed to read folder age"
    return 0
  fi
  if [ $aged -eq 1 ]; then
    hold_item "$name" "younger than ${AGE_HOURS}h age threshold"
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "removed $name (scoring)"
    REMOVED_SCORE=$((REMOVED_SCORE + 1))
    return 0
  fi
  orca worktree rm --worktree "path:$W" --force --delete-branch >/dev/null 2>&1
  git -C "$CHECKOUT" worktree prune >/dev/null 2>&1
  if [ -d "$W" ]; then
    echo "failed $name: scoring workspace still exists after removal"
    log "" cleanup "REMOVAL FAILED: scoring workspace $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name (scoring)"
  log "" cleanup "removed scoring workspace $name"
  REMOVED_SCORE=$((REMOVED_SCORE + 1))
  return 0
}

process_evidence() { # NAME DIR
  local name=$1 P=$2 pr aged
  if ! score_evidence_pr "$name"; then
    hold_item "$name" "unrecognized scoring folder name"
    return 0
  fi
  pr=$SE_PR
  if "$LOCK_BIN" show "score-$PROJECT_SLUG-$pr" >/dev/null 2>&1; then
    hold_item "$name" "scorer lock score-$PROJECT_SLUG-$pr held"
    return 0
  fi
  is_aged "$P"; aged=$?
  if [ $aged -eq 2 ]; then
    hold_item "$name" "failed to read folder age"
    return 0
  fi
  if [ $aged -eq 1 ]; then
    hold_item "$name" "younger than ${AGE_HOURS}h age threshold"
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "removed $name (scoring)"
    REMOVED_SCORE=$((REMOVED_SCORE + 1))
    return 0
  fi
  rm -rf -- "$P"
  if [ -e "$P" ]; then
    echo "failed $name: scoring folder still exists after removal"
    log "" cleanup "REMOVAL FAILED: scoring folder $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name (scoring)"
  log "" cleanup "removed scoring evidence folder $name"
  REMOVED_SCORE=$((REMOVED_SCORE + 1))
  return 0
}

check_pending() {
  local W name base num key f stage rc aged P
  if [ -d "$WORKSPACES" ]; then
    for W in "$WORKSPACES"/*; do
      [ -d "$W" ] && [ ! -L "$W" ] || continue
      is_checkout "$W" && continue
      name=${W##*/}
      case "$name" in score-*) continue ;; esac
      if ! [[ "$name" =~ ^([a-z0-9]+)-([0-9]+)(-.*)?$ ]]; then
        continue
      fi
      base=${BASH_REMATCH[1]}; num=${BASH_REMATCH[2]}
      key=$(printf '%s-%s' "$base" "$num" | tr 'a-z' 'A-Z')
      f="$(claim_dir "$key")/state.json"
      [ -f "$f" ] || continue
      stage=$(jq -r '.stage // empty' "$f" 2>/dev/null); rc=$?
      if [ $rc -ne 0 ]; then
        echo "cleanup: cannot read claim $f" >&2
        return 2
      fi
      [ "$stage" = "done" ] && return 0
    done
    for W in "$WORKSPACES"/*; do
      [ -d "$W" ] && [ ! -L "$W" ] || continue
      is_checkout "$W" && continue
      name=${W##*/}
      case "$name" in score-*) ;; *) continue ;; esac
      score_workspace_pr "$name" || continue
      if "$LOCK_BIN" show "score-$PROJECT_SLUG-$SW_PR" >/dev/null 2>&1; then
        continue
      fi
      is_aged "$W"; aged=$?
      if [ $aged -eq 2 ]; then
        echo "cleanup: cannot read age of $W" >&2
        return 2
      fi
      [ $aged -eq 0 ] && return 0
    done
  fi
  if [ -d "$TMP" ]; then
    for P in "$TMP"/score-*; do
      [ -d "$P" ] && [ ! -L "$P" ] || continue
      name=${P##*/}
      score_evidence_pr "$name" || continue
      if "$LOCK_BIN" show "score-$PROJECT_SLUG-$SE_PR" >/dev/null 2>&1; then
        continue
      fi
      is_aged "$P"; aged=$?
      if [ $aged -eq 2 ]; then
        echo "cleanup: cannot read age of $P" >&2
        return 2
      fi
      [ $aged -eq 0 ] && return 0
    done
  fi
  return 1
}

if [ "$PENDING" = 1 ]; then
  check_pending
  exit $?
fi

if [ "$DRY" = 0 ]; then
  git -C "$CHECKOUT" fetch -q origin "$BASE_BRANCH" >/dev/null 2>&1 || true
fi

if [ -d "$WORKSPACES" ]; then
  for W in "$WORKSPACES"/*; do
    [ -d "$W" ] && [ ! -L "$W" ] || continue
    is_checkout "$W" && continue
    name=${W##*/}
    case "$name" in score-*) continue ;; esac
    process_workspace "$name" "$W"
  done
  for W in "$WORKSPACES"/*; do
    [ -d "$W" ] && [ ! -L "$W" ] || continue
    is_checkout "$W" && continue
    name=${W##*/}
    case "$name" in score-*) process_scoring_workspace "$name" "$W" ;; esac
  done
fi
if [ -d "$TMP" ]; then
  for P in "$TMP"/score-*; do
    [ -d "$P" ] && [ ! -L "$P" ] || continue
    process_evidence "${P##*/}" "$P"
  done
fi

SUMMARY="cleanup: removed $REMOVED_WS workspace(s), $REMOVED_SCORE scoring folder(s), held $HELD, failed $FAILED"
echo "$SUMMARY"
if [ "$DRY" = 0 ]; then
  log "" cleanup "$SUMMARY"
fi
[ "$FAILED" = 0 ] || exit 1
exit 0
