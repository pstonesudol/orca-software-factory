#!/bin/bash
# setup/lib-running.sh: shared running work scan for setup/init.sh upgrade and setup/update.sh.
# shellcheck disable=SC2034 # RUNNING_NAMES and PARKED_NAMES are read by the caller after sourcing
# scan_running_work TARGET sets RUNNING_NAMES and PARKED_NAMES, space separated.
# A claim is running when it is active and either not parked (onHold or awaiting-approval) or has a
# live worker: a current dispatchId not recorded stopped whose worker-show state is not settled, or
# any pending staleDispatchIds or staleDispatchId entry whose worker is not settled. A finished
# worker does not block, but an unreadable or unknown worker state counts as live so the scan fails
# closed. Lock directories use lock.sh show-dir when installed so each on-disk name is judged
# directly without selecting a project and stale locks do not block; directory existence is only the
# fallback for an install without lock.sh. Any lock.sh exit other than 0 held or 1 not held counts as
# held, because an unreadable lock state must refuse rather than look free. The short-lived capacity
# and settings locks use their 5 minute max age, like bin/lock.sh show 5. Legacy literal pr-N
# directories use the same 90 minute owner age and 10 second ownerless grace as lock.sh show.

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

_scan_lock_show() { # TARGET NAME [MAX_AGE_MIN]: 0 held or unreadable, 1 only when lock.sh says not held
  local target=$1 name=$2 max=${3:-} out rc=0
  if [ -n "$max" ]; then
    out=$(FACTORY_SF="$target" "$target/bin/lock.sh" show-dir "$name" "$max" 2>/dev/null) || rc=$?
  else
    out=$(FACTORY_SF="$target" "$target/bin/lock.sh" show-dir "$name" 2>/dev/null) || rc=$?
  fi
  # An older installed lock.sh does not know show-dir and exits 0 with no output. A literal ./NAME path
  # makes show use the on-disk directory directly without selecting a project on both old and new lock.sh.
  if [ "$rc" = 0 ] && [ -z "$out" ]; then
    rc=0
    if [ -n "$max" ]; then
      out=$(FACTORY_SF="$target" "$target/bin/lock.sh" show "./$name" "$max" 2>/dev/null) || rc=$?
    else
      out=$(FACTORY_SF="$target" "$target/bin/lock.sh" show "./$name" 2>/dev/null) || rc=$?
    fi
  fi
  case "$rc" in
    0) return 0;;
    1) return 1;;
    *) return 0;;
  esac
}

_scan_lock_held() { # TARGET NAME [DIR]
  local target=$1 name=$2 dir=${3:-}
  if [ -x "$target/bin/lock.sh" ]; then
    if [ "$name" = capacity ] || [ "$name" = settings ]; then
      if _scan_lock_show "$target" "$name" 5; then return 0; fi
    elif _scan_lock_show "$target" "$name"; then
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

_scan_worker_settled() { # DISPATCH: 0 only when worker-show confirms a settled worker, else 1
  local d=$1 o line state stage detail
  [ -n "$d" ] || return 1
  command -v orca >/dev/null 2>&1 || return 1
  o=$(orca orchestration worker-show --dispatch "$d" --json --full 2>/dev/null) || return 1
  [ -n "$o" ] || return 1
  printf '%s' "$o" | jq -e '.ok == true and (.result | type == "object")' >/dev/null 2>&1 || return 1
  line=$(printf '%s' "$o" | jq -r '
    [ (.result.worker.state // .result.state // ""),
      (.result.worker.stage // .result.stage // ""),
      (.result.projection.stage.detail // .result.stage // "")
    ] | map(if . == null then "" else tostring end) | join("|")' 2>/dev/null) || return 1
  IFS='|' read -r state stage detail <<< "$line"
  case "$state" in succeeded|failed|stopped|abandoned) return 0;; esac
  case "$stage" in settled|process_stopped|released) return 0;; esac
  case "$detail" in settled|process_stopped|released) return 0;; esac
  return 1
}

scan_running_work() { # TARGET
  local target=$1 f stage onhold dispatch stopped stale_ids sid parked live_worker d name names skipped
  local nullglob_was=0
  names=""; skipped=""
  if shopt -q nullglob; then nullglob_was=1; fi
  if [ -d "$target/state/claims" ]; then
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      d=${f%/state.json}
      name=${d##*/}
      if ! stage=$(jq -r '.stage // ""' "$f" 2>/dev/null); then
        names+="$name"$'\n'
        continue
      fi
      case "$stage" in done|released|"") continue;; esac
      onhold=$(jq -r '.onHold == true' "$f" 2>/dev/null) || onhold=false
      dispatch=$(jq -r '.dispatchId // ""' "$f" 2>/dev/null) || dispatch=""
      stopped=$(jq -r '.stoppedDispatchId // ""' "$f" 2>/dev/null) || stopped=""
      stale_ids=$(jq -r '(((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end)) | map(select(type == "string" and length > 0)) | unique) | .[]' "$f" 2>/dev/null) || stale_ids=""
      parked=0
      if [ "$onhold" = true ] || [ "$stage" = awaiting-approval ]; then parked=1; fi
      live_worker=0
      if [ -n "$dispatch" ] && [ "$stopped" != "$dispatch" ]; then
        if ! _scan_worker_settled "$dispatch"; then live_worker=1; fi
      fi
      if [ -n "$stale_ids" ]; then
        while IFS= read -r sid; do
          [ -n "$sid" ] || continue
          if ! _scan_worker_settled "$sid"; then live_worker=1; break; fi
        done <<< "$stale_ids"
      fi
      if [ "$parked" = 0 ] || [ "$live_worker" = 1 ]; then
        names+="$name"$'\n'
      else
        skipped+="$name"$'\n'
      fi
    done < <(find "$target/state/claims" -type f -name state.json -print 2>/dev/null | sort)
  fi
  if _scan_lock_held "$target" e2e; then names+="e2e"$'\n'; fi
  if _scan_lock_held "$target" settings; then names+="settings"$'\n'; fi
  shopt -s nullglob
  for d in "$target"/state/locks/merge-queue*; do
    [ -d "$d" ] || continue
    name=${d##*/}
    if _scan_lock_held "$target" "$name"; then names+="$name"$'\n'; fi
  done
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
  if [ "$nullglob_was" = 0 ]; then shopt -u nullglob; fi

  RUNNING_NAMES=$(printf '%s' "$names" | tr '\n' ' ' | sed 's/ *$//')
  PARKED_NAMES=$(printf '%s' "$skipped" | tr '\n' ' ' | sed 's/ *$//')
}
