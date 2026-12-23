#!/bin/bash
# setup/lib-running.sh: shared running work scan for setup/init.sh upgrade and setup/update.sh.
# shellcheck disable=SC2034 # RUNNING_NAMES and PARKED_NAMES are read by the caller after sourcing
# scan_running_work TARGET sets RUNNING_NAMES and PARKED_NAMES, space separated.
# A claim is running when it is active and either not parked (onHold or awaiting-approval) or has a
# live worker: a current dispatchId not recorded stopped, or any pending staleDispatchIds or
# staleDispatchId entry. Lock directories use lock.sh show when installed so stale locks do not
# block; directory existence is only the fallback for an install without lock.sh. Legacy literal
# pr-N directories use the same 90 minute owner age and 10 second ownerless grace as lock.sh show.

_scan_iso_to_epoch() { # ISO -> epoch
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null && return 0
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  date -u -d "$1" +%s 2>/dev/null
}

_scan_dir_mtime() {
  local v
  v=$(stat -f '%m' "$1" 2>/dev/null) || v=""
  case "$v" in ''|*[!0-9]*) v=$(stat -c '%Y' "$1" 2>/dev/null) || v="";; esac
  printf '%s' "$v"
}

_scan_literal_pr_held() { # DIR: lock.sh show rules for a legacy literal pr-<N> directory
  local d=$1 owner_file since ep now age m
  owner_file="$d/owner.json"
  if [ -f "$owner_file" ]; then
    since=$(jq -r '.since // empty' "$owner_file" 2>/dev/null) || since=""
    if [ -n "$since" ]; then
      ep=$(_scan_iso_to_epoch "$since" 2>/dev/null) || ep=""
      if [ -n "$ep" ]; then
        now=$(date -u +%s)
        age=$(( (now - ep) / 60 ))
        [ "$age" -lt 90 ]
        return $?
      fi
    fi
  fi
  m=$(_scan_dir_mtime "$d")
  [ -n "$m" ] || return 1
  now=$(date -u +%s)
  [ $(( now - m )) -lt 10 ]
}

_scan_lock_held() { # TARGET NAME [DIR]
  local target=$1 name=$2 dir=${3:-}
  if [ -x "$target/bin/lock.sh" ]; then
    if [ "$name" = capacity ]; then
      if "$target/bin/lock.sh" show "$name" 5 >/dev/null 2>&1; then return 0; fi
    elif "$target/bin/lock.sh" show "$name" >/dev/null 2>&1; then
      return 0
    fi
    if [ -n "$dir" ] && [[ "$name" =~ ^pr-[0-9]+$ ]]; then
      _scan_literal_pr_held "$dir"
      return $?
    fi
    return 1
  fi
  [ -d "$target/state/locks/$name" ]
}

scan_running_work() { # TARGET
  local target=$1 f stage onhold dispatch stopped stale parked live_worker d name l names skipped
  names=""; skipped=""
  if [ -d "$target/state/claims" ]; then
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      stage=$(jq -r '.stage // ""' "$f" 2>/dev/null) || continue
      case "$stage" in done|released|"") continue;; esac
      onhold=$(jq -r '.onHold == true' "$f" 2>/dev/null) || onhold=false
      dispatch=$(jq -r '.dispatchId // ""' "$f" 2>/dev/null) || dispatch=""
      stopped=$(jq -r '.stoppedDispatchId // ""' "$f" 2>/dev/null) || stopped=""
      stale=$(jq -r '(((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end)) | map(select(type == "string" and length > 0)) | length) > 0' "$f" 2>/dev/null) || stale=false
      parked=0
      if [ "$onhold" = true ] || [ "$stage" = awaiting-approval ]; then parked=1; fi
      live_worker=0
      if [ -n "$dispatch" ] && [ "$stopped" != "$dispatch" ]; then live_worker=1; fi
      if [ "$stale" = true ]; then live_worker=1; fi
      d=${f%/state.json}
      name=${d##*/}
      if [ "$parked" = 0 ] || [ "$live_worker" = 1 ]; then
        names+="$name"$'\n'
      else
        skipped+="$name"$'\n'
      fi
    done < <(find "$target/state/claims" -type f -name state.json -print 2>/dev/null | sort)
  fi
  for l in merge-queue e2e; do
    if _scan_lock_held "$target" "$l"; then names+="$l"$'\n'; fi
  done
  shopt -s nullglob
  for d in "$target"/state/locks/pr-*; do
    [ -d "$d" ] || continue
    name=${d##*/}
    if _scan_lock_held "$target" "$name" "$d"; then names+="$name"$'\n'; fi
  done
  for d in "$target"/state/locks/claim-* "$target"/state/locks/start-* "$target"/state/locks/capacity; do
    [ -d "$d" ] || continue
    name=${d##*/}
    if _scan_lock_held "$target" "$name"; then names+="$name"$'\n'; fi
  done
  RUNNING_NAMES=$(printf '%s' "$names" | tr '\n' ' ' | sed 's/ *$//')
  PARKED_NAMES=$(printf '%s' "$skipped" | tr '\n' ' ' | sed 's/ *$//')
}
