#!/bin/bash
# setup/lib-running.sh: shared running work scan for setup/init.sh upgrade and setup/update.sh.
# shellcheck disable=SC2034 # RUNNING_NAMES, WORKER_NAMES, PARKED_NAMES, RUNNING_MODE and RUNNING_FALLBACK_REASON are read by the caller after sourcing
# scan_running_work TARGET [TEMPLATE_ROOT] sets:
#   RUNNING_MODE           scripts or strict
#   RUNNING_FALLBACK_REASON why strict mode was chosen (empty in scripts mode)
#   RUNNING_NAMES          what the install waits for, space separated
#   WORKER_NAMES           active claims the scripts mode does not wait for, space separated
#   PARKED_NAMES           parked claims, space separated
# replacing_marker_set and replacing_marker_remove_own bump state/replacing-generation as well as writing
# or removing state/replacing.json, so a script whose record publication overlapped a completed
# replacement sees the changed generation after its record and restarts.
#
# scan_running_work TARGET [TEMPLATE_ROOT] [PRUNE] [FORCE_RECORDS] takes a third argument PRUNE
# (default 1); 0 never deletes dead records, which dry runs use. A fourth argument FORCE_RECORDS
# (default 0) of 1 also checks the script records in strict mode, which install-fix uses so a
# compatibility change cannot hide a running script. A scan lists records first and then reads
# processes with one ps call. A failed or empty ps removes nothing and blocks a record while kill -0
# still finds its pid or refuses; a pid missing from a partial ps reply is not proof of death and blocks
# while kill -0 finds it.
#
# Scripts mode needs readable bin/lib.sh in TARGET and TEMPLATE_ROOT with equal FACTORY_COMPAT_CHAT and
# FACTORY_COMPAT_RECORDS numbers, read with grep and sed and never by sourcing either file. In scripts mode
# RUNNING_NAMES holds live recorded scripts from state/running plus every lock checked below, and active
# claims are only reported in WORKER_NAMES. A record is pruned only when ps succeeded and either ps lists
# its pid with another start time (a reused pid) or ps has no row and kill -0 clearly reports no such
# process; a missing pid in a partial ps reply counts as alive. A record written without a start time
# blocks while kill -0 finds its pid and is pruned once kill -0 clearly reports no such process. A
# record that is gone when it is read is skipped, while a record that exists but cannot be read or is
# malformed blocks and is named with its path, and a state/running folder that cannot be listed or
# searched blocks and is named with its path. running_record_selftest writes and removes a test record
# in state/running for installers.
#
# Strict mode is today's full wait: a claim is running when it is active and either not parked (onHold or
# awaiting-approval) or has a live worker: a current dispatchId not recorded stopped whose worker-show state
# is not settled, or any pending staleDispatchIds or staleDispatchId entry whose worker is not settled. A
# finished worker does not block, but an unreadable or unknown worker state counts as live so the scan fails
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
  # FACTORY_READONLY=1 keeps this read-only query from recording itself or waiting on a replacement marker.
  if [ -n "$max" ]; then
    out=$(FACTORY_READONLY=1 FACTORY_SF="$target" "$target/bin/lock.sh" show-dir "$name" "$max" 2>/dev/null) || rc=$?
  else
    out=$(FACTORY_READONLY=1 FACTORY_SF="$target" "$target/bin/lock.sh" show-dir "$name" 2>/dev/null) || rc=$?
  fi
  # An older installed lock.sh does not know show-dir and exits 0 with no output. A literal ./NAME path
  # makes show use the on-disk directory directly without selecting a project on both old and new lock.sh.
  if [ "$rc" = 0 ] && [ -z "$out" ]; then
    rc=0
    if [ -n "$max" ]; then
      out=$(FACTORY_READONLY=1 FACTORY_SF="$target" "$target/bin/lock.sh" show "./$name" "$max" 2>/dev/null) || rc=$?
    else
      out=$(FACTORY_READONLY=1 FACTORY_SF="$target" "$target/bin/lock.sh" show "./$name" 2>/dev/null) || rc=$?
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

_scan_compat_value() { # FILE NAME: print the number; 1 when missing, 2 when not a whole number
  local file=$1 name=$2 value
  if ! grep -qE "^${name}=[0-9]+\$" "$file" 2>/dev/null; then
    if grep -qE "^${name}=" "$file" 2>/dev/null; then return 2; fi
    return 1
  fi
  value=$(grep -m1 -E "^${name}=[0-9]+\$" "$file" 2>/dev/null | sed "s/^${name}=//")
  [ -n "$value" ] || return 2
  printf '%s\n' "$value"
}

_scan_choose_mode() { # TARGET TEMPLATE_ROOT: sets RUNNING_MODE and RUNNING_FALLBACK_REASON
  local target=$1 tpl=$2 tlib tlib2 tc cc tr cr rc
  RUNNING_MODE=strict
  RUNNING_FALLBACK_REASON=""
  if [ -z "$tpl" ]; then RUNNING_FALLBACK_REASON="no template root given"; return 0; fi
  tlib="$target/bin/lib.sh"
  tlib2="$tpl/bin/lib.sh"
  if [ ! -f "$tlib" ] || [ ! -r "$tlib" ]; then
    RUNNING_FALLBACK_REASON="installed bin/lib.sh is missing or unreadable"
    return 0
  fi
  if [ ! -f "$tlib2" ] || [ ! -r "$tlib2" ]; then
    RUNNING_FALLBACK_REASON="template root $tpl has no readable bin/lib.sh"
    return 0
  fi
  tc=$(_scan_compat_value "$tlib" FACTORY_COMPAT_CHAT); rc=$?
  if [ "$rc" = 1 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_CHAT is missing in installed bin/lib.sh"; return 0; fi
  if [ "$rc" != 0 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_CHAT is not a whole number in installed bin/lib.sh"; return 0; fi
  cc=$(_scan_compat_value "$tlib2" FACTORY_COMPAT_CHAT); rc=$?
  if [ "$rc" = 1 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_CHAT is missing in template bin/lib.sh"; return 0; fi
  if [ "$rc" != 0 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_CHAT is not a whole number in template bin/lib.sh"; return 0; fi
  if [ "$tc" != "$cc" ]; then
    RUNNING_FALLBACK_REASON="FACTORY_COMPAT_CHAT differs (installed $tc, template $cc)"
    return 0
  fi
  tr=$(_scan_compat_value "$tlib" FACTORY_COMPAT_RECORDS); rc=$?
  if [ "$rc" = 1 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_RECORDS is missing in installed bin/lib.sh"; return 0; fi
  if [ "$rc" != 0 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_RECORDS is not a whole number in installed bin/lib.sh"; return 0; fi
  cr=$(_scan_compat_value "$tlib2" FACTORY_COMPAT_RECORDS); rc=$?
  if [ "$rc" = 1 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_RECORDS is missing in template bin/lib.sh"; return 0; fi
  if [ "$rc" != 0 ]; then RUNNING_FALLBACK_REASON="FACTORY_COMPAT_RECORDS is not a whole number in template bin/lib.sh"; return 0; fi
  if [ "$tr" != "$cr" ]; then
    RUNNING_FALLBACK_REASON="FACTORY_COMPAT_RECORDS differs (installed $tr, template $cr)"
    return 0
  fi
  RUNNING_MODE=scripts
}

# Shared liveness rule for running script records, kept word for word identical in bin/lib.sh and setup/lib-running.sh.
# A record is proven dead only when ps succeeded and either ps clearly lists the pid with another start
# time (a reused pid), or ps has no row for the pid and kill -0 clearly reports no such process; a record
# written without a start time is proven dead only when kill -0 clearly reports no such process. A pid
# missing from a partial ps reply, a failed or empty ps, a refused kill -0 and any unclear answer all
# count as alive so a record is never deleted without proof. Accept only plain digits as a pid before
# using it in a variable name.
_factory_running_pid_plain() { # VALUE: 0 when VALUE is plain digits only
  case "$1" in ''|*[!0-9]*) return 1;; esac
  return 0
}
_factory_running_pid_gone() { # PID: 0 only when kill -0 clearly says there is no such process
  local err rc=0
  _factory_running_pid_plain "$1" || return 1
  err=$(LC_ALL=C kill -0 "$1" 2>&1) || rc=$?
  [ "$rc" = 0 ] && return 1
  case "$err" in
    *"No such process"*|*"no such process"*) return 0;;
  esac
  return 1
}
_factory_running_record_dead() { # PID REC_START PS_OK LIVE_START: 0 only when proven dead; empty REC_START uses kill -0 only
  _factory_running_pid_plain "$1" || return 1
  if [ -z "${2:-}" ]; then
    _factory_running_pid_gone "$1"
    return $?
  fi
  [ "${3:-0}" = 1 ] || return 1
  if [ -n "$4" ]; then
    [ "$4" != "$2" ] && return 0
    return 1
  fi
  _factory_running_pid_gone "$1"
}
_scan_ps_load() { # one ps call for the whole scan; sets SCAN_PS_OK and SCAN_PSTART_<pid>
  local raw rc=0 line pid start v
  # Clear the previous load's start times before the ps call, even when this ps call fails or is empty,
  # so a pid that ended between two scans in one shell never keeps its old start time.
  for v in "${!SCAN_PSTART_@}"; do unset "$v"; done
  SCAN_PS_OK=0
  raw=$(LC_ALL=C TZ=UTC0 ps -eo pid=,lstart= 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] && [ -n "$raw" ] || return 0
  SCAN_PS_OK=1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    line=${line#"${line%%[![:space:]]*}"}
    pid=${line%%[[:space:]]*}
    start=${line#"$pid"}
    start=${start#"${start%%[![:space:]]*}"}
    while :; do
      case "$start" in *[[:space:]]) start=${start%[[:space:]]};; *) break;; esac
    done
    _factory_running_pid_plain "$pid" || continue
    [ -n "$start" ] || continue
    eval "SCAN_PSTART_${pid}=\$start"
  done <<< "$raw"
  return 0
}

_scan_record_gone() { # FILE: 0 only when FILE is gone and its parent folder is still searchable
  [ ! -e "$1" ] && [ ! -L "$1" ] && [ -x "${1%/*}" ]
}

_scan_running_records() { # TARGET PRUNE: appends live script names and blocks unreadable records
  local target=$1 prune=${2:-1} dir f fpath parsed kind file rec_pid rec_start rec_script live_start
  local names="" nullglob_was=0 nread=0 i=0 out ndead=0 batch_rc=0 nfiles=0
  local filter dead=()
  dir="$target/state/running"
  if [ ! -d "$dir" ]; then
    if [ -e "$dir" ]; then
      names+="$dir"$'\n'
      _SCAN_RECORD_NAMES="$names"
    fi
    return 0
  fi
  # A folder that exists but cannot be listed or searched must fail closed, never look empty.
  if [ ! -x "$dir" ] || ! ls -A "$dir" >/dev/null 2>&1; then
    names+="$dir"$'\n'
    _SCAN_RECORD_NAMES="$names"
    return 0
  fi
  if shopt -q nullglob; then nullglob_was=1; fi
  shopt -s nullglob
  local readable=()
  for f in "$dir"/*.json; do
    _scan_record_gone "$f" && continue
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then
      _scan_record_gone "$f" || names+="$f"$'\n'
      continue
    fi
    readable[$nread]="$f"
    nread=$((nread+1))
  done
  filter='
    if (type == "object"
        and (.pid | type) == "number" and .pid == (.pid | floor) and .pid > 0
        and (((.startedAt | type) == "string" and (.startedAt | length) > 0) or (has("startedAt") | not))
        and (.script | type) == "string" and (.script | length) > 0
        and (.at | type) == "string") then
      ["F", input_filename, (.pid | tostring), (if (.startedAt | type) == "string" then .startedAt else "-" end), .script] | @tsv
    else
      ["B", input_filename] | @tsv
    end
  '
  parsed=""
  if [ "$nread" -gt 0 ]; then
    _scan_ps_load
    parsed=$(jq -r "$filter" "${readable[@]}" 2>/dev/null)
    batch_rc=$?
    nfiles=0
    if [ "$batch_rc" = 0 ]; then
      nfiles=$(printf '%s\n' "$parsed" | awk -F'\t' 'NF { seen[$2] = 1 } END { n = 0; for (k in seen) n++; print n }')
    fi
    if [ "$batch_rc" != 0 ] || [ "$nfiles" != "$nread" ]; then
      parsed=""
      while [ "$i" -lt "$nread" ]; do
        fpath=${readable[$i]}
        out=$(jq -r "$filter" "$fpath" 2>/dev/null) || out=""
        if [ -z "$out" ] && _scan_record_gone "$fpath"; then
          i=$((i+1))
          continue
        fi
        [ -n "$out" ] || out=$(printf 'B\t%s' "$fpath")
        parsed+="$out"$'\n'
        i=$((i+1))
      done
    fi
  fi
  while IFS=$'\t' read -r kind file rec_pid rec_start rec_script; do
    [ -n "$kind" ] || continue
    if [ "$kind" = B ]; then
      _scan_record_gone "$file" || names+="$file"$'\n'
      continue
    fi
    if ! _factory_running_pid_plain "$rec_pid"; then
      names+="$file"$'\n'
      continue
    fi
    if [ "$rec_start" = "-" ]; then rec_start=""; fi
    eval "live_start=\${SCAN_PSTART_${rec_pid}:-}"
    if _factory_running_record_dead "$rec_pid" "$rec_start" "${SCAN_PS_OK:-0}" "$live_start"; then
      if [ "$prune" = 1 ]; then
        dead[$ndead]="$file"
        ndead=$((ndead+1))
      fi
      continue
    fi
    if [ -z "$rec_start" ]; then
      # A record written without a start time blocks while its pid is alive and is named with its path.
      names+="$file"$'\n'
      continue
    fi
    if [ "$SCAN_PS_OK" != 1 ]; then
      # A failed or empty ps removes nothing; a pid kill -0 clearly reports gone is not alive either,
      # and any other answer blocks and names the record path.
      if _factory_running_pid_gone "$rec_pid"; then continue; fi
      names+="$file"$'\n'
      continue
    fi
    names+="$rec_script"$'\n'
  done <<< "$parsed"
  if [ "$ndead" -gt 0 ]; then rm -f "${dead[@]}" 2>/dev/null || true; fi
  if [ "$nullglob_was" = 0 ]; then shopt -u nullglob; fi
  _SCAN_RECORD_NAMES="$names"
}

_marker_owner_of() { # FILE
  jq -r 'if (.owner | type) == "string" then .owner elif (.owner | type) == "number" then (.owner | tostring) else "" end' "$1" 2>/dev/null
}
# The replacement generation persists after the short marker is removed, so a script whose start
# overlapped a completed replacement restarts instead of continuing with the library it loaded first.
replacing_generation_bump() { # TARGET
  local target=$1 file="$1/state/replacing-generation" tmp cur next
  mkdir -p "$target/state" || return 1
  cur=$(cat "$file" 2>/dev/null) || cur=0
  case "$cur" in ''|*[!0-9]*) cur=0;; esac
  next=$((cur + 1))
  tmp=$(mktemp "$target/state/.replacing-generation.XXXXXX") || return 1
  if printf '%s\n' "$next" > "$tmp" && mv -f "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}
replacing_generation_bump_command() { # TARGET: shell snippet for a printed rollback command
  local file="$1/state/replacing-generation"
  printf '%s' "{ _sf_gen=\$(cat $(printf '%q' "$file") 2>/dev/null || printf 0); case \"\$_sf_gen\" in ''|*[!0-9]*) _sf_gen=0;; esac; printf '%s\\n' \$((_sf_gen + 1)) > $(printf '%q' "$file"); }"
}
replacing_marker_set() { # TARGET OWNER
  local target=$1 owner=$2 tmp
  mkdir -p "$target/state" || return 1
  tmp=$(mktemp "$target/state/.replacing.json.XXXXXX") || return 1
  if jq -nc --arg owner "$owner" --arg setAt "$(date -u +%FT%TZ)" --arg target "$target" \
    '{owner:$owner,setAt:$setAt,target:$target}' > "$tmp" && mv -f "$tmp" "$target/state/replacing.json"; then
    if replacing_generation_bump "$target"; then return 0; fi
    rm -f "$target/state/replacing.json" 2>/dev/null || true
    return 1
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}
replacing_marker_refresh() { # TARGET OWNER: rewrite setAt for the owner's own live marker
  local target=$1 owner=$2 file current tmp
  file="$target/state/replacing.json"
  [ -f "$file" ] || return 1
  current=$(_marker_owner_of "$file") || return 1
  [ -n "$current" ] || return 1
  if [ -n "$owner" ] && [ "$current" != "$owner" ]; then return 1; fi
  tmp=$(mktemp "$target/state/.replacing.json.XXXXXX") || return 1
  if jq -nc --arg owner "$current" --arg setAt "$(date -u +%FT%TZ)" --arg target "$target" \
    '{owner:$owner,setAt:$setAt,target:$target}' > "$tmp" && mv -f "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}
replacing_marker_remove_own() { # TARGET OWNER: remove the marker only when it names this owner
  local target=$1 owner=$2 file current
  file="$target/state/replacing.json"
  [ -e "$file" ] || return 0
  current=$(_marker_owner_of "$file") || current=""
  if [ -n "$owner" ] && [ "$current" != "$owner" ]; then return 1; fi
  # Bump before removing the marker: a script that reads the new value still sees the live marker,
  # and a script that sees no marker also sees the changed value and restarts.
  replacing_generation_bump "$target" || return 1
  rm -f "$file" 2>/dev/null || return 1
  return 0
}

running_record_selftest() { # TARGET: 0 when a test record can be written and removed in state/running
  local target=$1 dir="$1/state/running" tmp final
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp="$dir/.write-test.$$.tmp"
  final="$dir/.write-test.$$.json"
  if printf '{"pid":%s,"startedAt":"test","script":".write-test","at":"%s"}\n' "$$" "$(date -u +%FT%TZ)" > "$tmp" 2>/dev/null \
    && mv -f "$tmp" "$final" 2>/dev/null \
    && rm -f "$final" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" "$final" 2>/dev/null || true
  return 1
}

scan_running_work() { # TARGET [TEMPLATE_ROOT] [PRUNE] [FORCE_RECORDS]
  local target=$1 template_root=${2:-} prune=${3:-1} force_records=${4:-0} f stage onhold dispatch stopped stale_ids sid parked live_worker d name names workers skipped
  local nullglob_was=0
  names=""; workers=""; skipped=""
  _SCAN_RECORD_NAMES=""
  RUNNING_NAMES=""; WORKER_NAMES=""; PARKED_NAMES=""
  _scan_choose_mode "$target" "$template_root"
  if shopt -q nullglob; then nullglob_was=1; fi
  if [ -d "$target/state/claims" ]; then
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      d=${f%/state.json}
      name=${d##*/}
      if ! stage=$(jq -r '.stage // ""' "$f" 2>/dev/null); then
        if [ "$RUNNING_MODE" = scripts ]; then workers+="$name"$'\n'; else names+="$name"$'\n'; fi
        continue
      fi
      case "$stage" in done|released|"") continue;; esac
      onhold=$(jq -r '.onHold == true' "$f" 2>/dev/null) || onhold=false
      parked=0
      if [ "$onhold" = true ] || [ "$stage" = awaiting-approval ]; then parked=1; fi
      if [ "$RUNNING_MODE" = scripts ]; then
        if [ "$parked" = 0 ]; then workers+="$name"$'\n'; else skipped+="$name"$'\n'; fi
        continue
      fi
      dispatch=$(jq -r '.dispatchId // ""' "$f" 2>/dev/null) || dispatch=""
      stopped=$(jq -r '.stoppedDispatchId // ""' "$f" 2>/dev/null) || stopped=""
      stale_ids=$(jq -r '(((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end)) | map(select(type == "string" and length > 0)) | unique) | .[]' "$f" 2>/dev/null) || stale_ids=""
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
  if [ "$RUNNING_MODE" = scripts ] || [ "$force_records" = 1 ]; then
    _scan_running_records "$target" "$prune"
    names+="$_SCAN_RECORD_NAMES"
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
  WORKER_NAMES=$(printf '%s' "$workers" | tr '\n' ' ' | sed 's/ *$//')
  PARKED_NAMES=$(printf '%s' "$skipped" | tr '\n' ' ' | sed 's/ *$//')
}
