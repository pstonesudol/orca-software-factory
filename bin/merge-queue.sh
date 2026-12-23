#!/bin/bash
# merge-queue.sh: advisory ordering for the global merge queue, shared by bin/merge.sh and unit-tested directly.
# The merge-queue lock is still the only thing that grants a merge: entries here only tell waiting processes which
# waiter should try that lock next. Every function is side-effect free at source time.

# mq_dir: print the queue state directory and create it unless FACTORY_READONLY=1.
mq_dir() {
  local d="$SF/state/merge-queue"
  [ "${FACTORY_READONLY:-0}" = 1 ] || mkdir -p "$d" 2>/dev/null
  printf '%s\n' "$d"
}

# mq_id KEY PR: the stable entry id (<slug>-<PR>) used as the JSON file name.
mq_id() {
  local key=$1 pr=$2 slug=${PROJECT_SLUG:-}
  [ -n "$slug" ] || slug=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')
  printf '%s-%s\n' "$slug" "$pr"
}

# _mq_file KEY PR: the entry file path for this waiter.
_mq_file() {
  printf '%s/%s.json\n' "$(mq_dir)" "$(mq_id "$1" "$2")"
}

# _mq_entry_file ID: the entry file path for an entry id.
_mq_entry_file() {
  printf '%s/%s.json\n' "$(mq_dir)" "$1"
}

# _mq_write ID JSON: replace this waiter's entry atomically.
_mq_write() {
  local id=$1 json=$2 dir tmp
  dir=$(mq_dir)
  tmp=$(mktemp "$dir/.$id.XXXXXX") || return 1
  if printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$dir/$id.json"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_mq_now() {
  if declare -F now_epoch >/dev/null 2>&1; then now_epoch; else date -u +%s; fi
}

_mq_iso_epoch() {
  if declare -F iso_to_epoch >/dev/null 2>&1; then
    iso_to_epoch "$1" 2>/dev/null
  elif declare -F ts_to_epoch >/dev/null 2>&1; then
    ts_to_epoch "$1" 2>/dev/null
  else
    date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || date -u -d "$1" +%s 2>/dev/null
  fi
}

_mq_stale_minutes() {
  local m=${FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES:-5}
  [[ "$m" =~ ^[1-9][0-9]*$ ]] || m=5
  printf '%s\n' "$m"
}

# _mq_live FILE: true while the entry's updatedAt is younger than the stale limit and readable.
_mq_live() {
  local f=$1 upd epoch now stale
  [ -f "$f" ] || return 1
  upd=$(jq -r '.updatedAt // empty' "$f" 2>/dev/null) || return 1
  [ -n "$upd" ] || return 1
  epoch=$(_mq_iso_epoch "$upd") || return 1
  [[ "$epoch" =~ ^[0-9]+$ ]] || return 1
  stale=$(_mq_stale_minutes)
  now=$(_mq_now)
  [ $(( now - epoch )) -lt $(( stale * 60 )) ]
}

# mq_prune: delete entries whose waiter is gone (updatedAt older than the stale limit or unreadable).
mq_prune() {
  local dir f
  dir=$(mq_dir)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    _mq_live "$f" || rm -f "$f"
  done
  return 0
}

# mq_seq: print the shared sequence counter (0 when absent or unreadable).
mq_seq() {
  local dir f v
  dir=$(mq_dir)
  f="$dir/seq"
  v=$(cat "$f" 2>/dev/null | tr -d '[:space:]')
  [[ "$v" =~ ^[0-9]+$ ]] || v=0
  printf '%s\n' "$v"
}

# mq_seq_bump: increment the shared sequence counter; called once by the waiter that just took the merge-queue lock.
mq_seq_bump() {
  local dir f v tmp
  dir=$(mq_dir)
  f="$dir/seq"
  v=$(mq_seq)
  v=$((v + 1))
  tmp=$(mktemp "$dir/.seq.XXXXXX") || return 1
  if printf '%s\n' "$v" > "$tmp" && mv -f "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# mq_max_pass_overs: effective merge.queue.maxPassOvers, default 3. A present but unusable value falls back to 3
# with one logged line; an absent key silently uses the default.
mq_max_pass_overs() {
  local present raw ok
  present=$(jq -r 'if ((.merge|type)=="object") and (.merge|has("queue")) and ((.merge.queue|type)=="object") and (.merge.queue|has("maxPassOvers")) then "yes" else "no" end' "$POL" 2>/dev/null) || present=no
  if [ "$present" != yes ]; then printf '3\n'; return 0; fi
  raw=$(jq -r '.merge.queue.maxPassOvers | if type=="string" then . else tojson end' "$POL" 2>/dev/null)
  ok=$(jq -r '.merge.queue.maxPassOvers | (type=="number") and (.>=1) and (.==floor)' "$POL" 2>/dev/null)
  if [ "$ok" != true ]; then
    declare -F log >/dev/null 2>&1 && log "" merge "ignored merge.queue.maxPassOvers: $raw"
    printf '3\n'
    return 0
  fi
  jq -r '.merge.queue.maxPassOvers' "$POL" 2>/dev/null
}

# mq_register KEY PR READY_SINCE: publish this waiter's entry, then clear stale entries.
mq_register() {
  local key=$1 pr=$2 ready_since=$3 id seq now json
  id=$(mq_id "$key" "$pr")
  seq=$(mq_seq)
  now=$(date -u +%FT%TZ)
  json=$(jq -cn --arg id "$id" --arg repo "${REPO_GH:-}" --arg project "${FACTORY_PROJECT:-}" \
    --arg key "$key" --arg pr "$pr" --arg pid "$$" --arg ready "$ready_since" \
    --argjson seq "$seq" --arg now "$now" '
    {id:$id, status:"waiting", repo:$repo, project:$project, key:$key,
     pr:($pr|tonumber? // $pr), pid:($pid|tonumber? // $pid), readySince:$ready,
     seqAtWait:$seq, seq:$seq, updatedAt:$now,
     testState:"unknown", mergeState:"unknown", testsStarted:null, head:""}')
  _mq_write "$id" "$json" || return 1
  mq_prune
}

# _mq_facts PR: gather read-only readiness facts into _MQ_TEST_STATE, _MQ_MERGE_STATE, _MQ_TESTS_STARTED, _MQ_HEAD.
_mq_facts() {
  local pr=$1 out rc lines
  _MQ_MERGE_STATE=$(merge_state_pr "$REPO_GH" "$pr" 2>/dev/null) || _MQ_MERGE_STATE=unknown
  case "$_MQ_MERGE_STATE" in clean|behind|conflict) ;; *) _MQ_MERGE_STATE=unknown;; esac

  _MQ_TEST_STATE=unknown
  _MQ_TESTS_STARTED=true
  out=$(retry cr_checks "$REPO_GH" "$pr" 2>/dev/null); rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    lines=$(printf '%s' "$out" | checks_by_name)
    if [ -z "$lines" ]; then _MQ_TESTS_STARTED=false; fi
    if printf '%s\n' "$lines" | grep -q $'^fail\t'; then
      _MQ_TEST_STATE=fail
    elif checks_ok "$lines"; then
      _MQ_TEST_STATE=pass
    else
      _MQ_TEST_STATE=pending
    fi
  fi

  _MQ_HEAD=""
  out=$(retry cr_view "$REPO_GH" "$pr" headSha 2>/dev/null) || out=""
  _MQ_HEAD=$(printf '%s' "$out" | jq -r '.headSha // empty' 2>/dev/null) || _MQ_HEAD=""
}

# mq_refresh KEY PR: re-read readiness facts from the forge and rewrite this waiter's entry, keeping readySince,
# seqAtWait and status from the existing entry.
mq_refresh() {
  local key=$1 pr=$2 id f base obj seq now ready seq_at status repo project json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  base=""
  [ -f "$f" ] && base=$(cat "$f" 2>/dev/null)
  if [ -n "$base" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then base=""; fi
  obj=${base:-'{}'}
  seq=$(mq_seq)
  now=$(date -u +%FT%TZ)
  ready=$(printf '%s' "$obj" | jq -r '.readySince // empty' 2>/dev/null)
  seq_at=$(printf '%s' "$obj" | jq -r 'if (.seqAtWait|type)=="number" then .seqAtWait else empty end' 2>/dev/null)
  [ -n "$seq_at" ] || seq_at=$seq
  status=$(printf '%s' "$obj" | jq -r '.status // "waiting"' 2>/dev/null)
  [ -n "$status" ] || status=waiting
  repo=$(printf '%s' "$obj" | jq -r '.repo // empty' 2>/dev/null)
  [ -n "$repo" ] || repo=${REPO_GH:-}
  project=$(printf '%s' "$obj" | jq -r '.project // empty' 2>/dev/null)
  [ -n "$project" ] || project=${FACTORY_PROJECT:-}

  _mq_facts "$pr"

  json=$(jq -cn --arg id "$id" --arg repo "$repo" --arg project "$project" \
    --arg key "$key" --arg pr "$pr" --arg pid "$$" --arg ready "$ready" --arg status "$status" \
    --argjson seq "$seq" --argjson seq_at "$seq_at" --arg now "$now" \
    --arg test_state "$_MQ_TEST_STATE" --arg merge_state "$_MQ_MERGE_STATE" \
    --argjson started "$_MQ_TESTS_STARTED" --arg head "$_MQ_HEAD" '
    {id:$id, status:$status, repo:$repo, project:$project, key:$key,
     pr:($pr|tonumber? // $pr), pid:($pid|tonumber? // $pid), readySince:$ready,
     seqAtWait:$seq_at, seq:$seq, updatedAt:$now,
     testState:$test_state, mergeState:$merge_state, testsStarted:$started, head:$head}')
  _mq_write "$id" "$json"
}

# mq_touch KEY PR: cheap heartbeat for the entry's updatedAt, no forge calls.
mq_touch() {
  local key=$1 pr=$2 id f now json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  [ -f "$f" ] || return 0
  now=$(date -u +%FT%TZ)
  json=$(jq -c --arg now "$now" '.updatedAt=$now' "$f" 2>/dev/null) || return 0
  _mq_write "$id" "$json"
}

# mq_status_merging KEY PR: mark the entry as the lock holder, not a waiting candidate.
mq_status_merging() {
  local key=$1 pr=$2 id f now json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  [ -f "$f" ] || return 0
  now=$(date -u +%FT%TZ)
  json=$(jq -c --arg now "$now" '.status="merging" | .updatedAt=$now' "$f" 2>/dev/null) || return 0
  _mq_write "$id" "$json"
}

# mq_remove KEY PR: delete only this waiter's entry.
mq_remove() {
  rm -f "$(_mq_file "$1" "$2")" 2>/dev/null || true
}

# mq_live_others KEY PR: ids of other live entries, one per line.
mq_live_others() {
  local key=$1 pr=$2 self dir f id
  self=$(mq_id "$key" "$pr")
  dir=$(mq_dir)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    id=${f##*/}
    id=${id%.json}
    [ "$id" = "$self" ] && continue
    _mq_live "$f" && printf '%s\n' "$id"
  done
  return 0
}

# mq_pass_overs ID: max(0, seq - seqAtWait) for the entry.
mq_pass_overs() {
  local id=$1 f seq at diff
  f=$(_mq_entry_file "$id")
  seq=$(mq_seq)
  at=$(jq -r 'if (.seqAtWait|type)=="number" then .seqAtWait else 0 end' "$f" 2>/dev/null) || at=0
  [[ "$at" =~ ^[0-9]+$ ]] || at=0
  diff=$(( seq - at ))
  [ "$diff" -lt 0 ] && diff=0
  printf '%s\n' "$diff"
}

# mq_next: print the id of the live waiting entry that should try the merge-queue lock next.
# Order: group 1 (tests pass, clean), group 2 (tests pass, behind), group 3 (everything else);
# within a group oldest readySince then lowest PR. An entry that reached maxPassOvers goes first,
# picked by most pass-overs then oldest readySince then lowest PR. Rule 2: when the chosen entry
# is not group 1 and there is a group 1 entry, the best group 1 entry jumps ahead only when the
# chosen entry's testsStarted is literally false (no required check run exists yet).
mq_next() {
  local dir seq max_overs entries=() f id
  dir=$(mq_dir)
  seq=$(mq_seq)
  max_overs=$(mq_max_pass_overs)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    _mq_live "$f" || continue
    id=${f##*/}
    id=${id%.json}
    if jq -e '.status == "waiting"' "$f" >/dev/null 2>&1; then
      entries+=("$(jq -c --arg id "$id" --argjson seq "$seq" --argjson max "$max_overs" '
        def n: if type=="number" then . else (tostring|tonumber? // 999999999) end;
        . + {
          id: $id,
          _group: (if .testState=="pass" and .mergeState=="clean" then 1
                   elif .testState=="pass" and .mergeState=="behind" then 2
                   else 3 end),
          _passOvers: (($seq - (if (.seqAtWait|type)=="number" then .seqAtWait else 0 end)) | if . < 0 then 0 else . end),
          _ready: ((if (.readySince|type)=="string" and length>0 then .readySince else "9999-12-31T23:59:59Z" end)),
          _pr: ((.pr // 999999999) | n),
          _jumpable: (.testsStarted == false)
        }' "$f" 2>/dev/null)") || continue
    fi
  done
  [ ${#entries[@]} -gt 0 ] || return 0
  printf '%s\n' "${entries[@]}" | jq -s -r --argjson max "$max_overs" '
    def by_group_age_pr: sort_by([._group, ._ready, ._pr]);
    def by_ready_pr: sort_by([._ready, ._pr]);
    def by_forced: sort_by([(-._passOvers), ._ready, ._pr]);
    . as $all
    | ($all | map(select(._passOvers >= $max)) | by_forced | .[0]) as $forced
    | ($all | map(select(._group == 1)) | by_ready_pr | .[0]) as $ready
    | (($forced // ($all | by_group_age_pr | .[0])) // null) as $chosen
    | if $chosen == null then empty
      elif ($chosen._group != 1 and $chosen._jumpable and $ready != null) then $ready.id
      else $chosen.id end
  '
}
