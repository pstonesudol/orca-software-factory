#!/bin/bash
# handoffs.sh list
#   For every claim whose script-started worker is waiting for a Factory Lead session
#   (leadPending equal to dispatchId), print one decision line when the worker has settled
#   (stamping leadReadyAt once) or has an unanswered question matched by dispatch:
#     handoff <KEY> <DISPATCH> settled
#     handoff <KEY> <DISPATCH> question
#     handoff <KEY> <DISPATCH> gone      (Orca no longer knows the worker)
#   A worker that handed its work on is followed to the latest dispatch, which is recorded on
#   the claim together with leadPending before anything is reported.
#   Claims on hold and claims whose project is excluded from the policy are skipped.
#   An unreadable worker or an unreadable pending question read prints a kept line (never a
#   settled decision). A claim taken less than 30 minutes ago is skipped only when the handoff
#   signal is the same one that was taken, so a later result or a second question is listed
#   again. Exit 0.
# handoffs.sh take <KEY> <DISPATCH>
#   Under the claim lock, stamp leadTakenAt and leadTakenFor with the current handoff signal,
#   and exit 0. Exit 1 when the claim moved on or a session already took that signal less than
#   30 minutes ago; after 30 minutes a retake is allowed.
# shellcheck disable=SC2034 # variables read by sourced lib.sh helpers
FACTORY_DEFER_PROJECT=1
. "$(dirname "$0")/lib.sh"
TAKE_WINDOW_SEC=1800
project_for_claim_file() { # FILE -> project name on stdout
  local file=$1 slug p
  slug=$(basename "$(dirname "$(dirname "$file")")")
  p=$(jq -r --arg s "$slug" '
    .repositories | to_entries[]
    | .key as $p | .value as $r
    | (($r.slug // (if ($r.forge // "github") == "gitlab" then (($r.project // "") | split("/")[-1] | ascii_downcase) else (($r.github // "") | split("/")[-1] | ascii_downcase) end))) as $rs
    | select($rs == $s) | $p
  ' "$POL" 2>/dev/null | head -n 1)
  if [ -z "$p" ]; then
    p=$(jq -r '.repositories | keys_unsorted[0] // empty' "$POL" 2>/dev/null)
  fi
  printf '%s\n' "$p"
}
project_excluded() { # PROJECT -> 0 when the project or its repository is in linear.excludedProjects
  local p=$1
  [ -n "$p" ] || return 1
  jq -e --arg p "$p" '
    . as $policy
    | ($policy.linear.excludedProjects // []) as $x
    | ($policy.repositories[$p] // {}) as $r
    | ($x | index($p)) != null
      or ($x | index(($r.github // "x"))) != null
      or ($x | index(($r.project // "x"))) != null
  ' "$POL" >/dev/null 2>&1
}
find_claim_file() { # KEY -> path or empty
  local key=$1 f
  for f in "$SF"/state/claims/*/"$key"/state.json "$SF/state/claims/$key/state.json"; do
    [ -f "$f" ] || continue
    printf '%s\n' "$f"; return 0
  done
  return 1
}
claim_lock() { # FILE KEY: acquire per-ticket claim lock with short retries
  local file=$1 key=$2 proj i=0
  proj=$(project_for_claim_file "$file")
  while [ "$i" -lt 10 ]; do
    if FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" lock "$key" >/dev/null 2>&1; then return 0; fi
    i=$((i+1)); sleep 0.05 2>/dev/null || sleep 1
  done
  return 1
}
claim_unlock() { # FILE KEY
  local file=$1 key=$2 proj
  proj=$(project_for_claim_file "$file")
  FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" unlock "$key" >/dev/null 2>&1 || true
}
pending_questions_json() { # DISPATCH -> matching unanswered question messages as a JSON array
  local d=$1 out
  out=$(orca orchestration inbox --pending-questions --json 2>/dev/null) || return 1
  printf '%s' "$out" | jq -c --arg d "$d" '
    if (.result.messages? | type) != "array" then error("unreadable") else
      [.result.messages[] | select(type == "object" and ((.questionStatus // "pending") == "pending") and (
        ((.from // "") | type) == "string" and (((.from // "") == $d) or ((.from // "") == ("dispatch:" + $d)) or ((.from // "") | endswith(":" + $d)) or ((.from // "") | contains($d)))
        or ((.dispatchId // "") == $d)
        or ((.fromDispatch // "") == $d)
        or ((.fromDispatchId // "") == $d)
        or ((.fromHandle // "") == $d)
        or ((.from_handle // "") == $d)
        or ((.dispatch // "") == $d)
      ))]
    end
  ' 2>/dev/null
}
question_signal() { # DISPATCH -> question:<count>:<message ids or fallbacks>
  local arr
  arr=$(pending_questions_json "$1") || return 1
  printf '%s' "$arr" | jq -r 'map((.id // .messageId // .createdAt // .body // "") | tostring) | "question:" + (length | tostring) + ":" + join(",")'
}
is_question_signal() { case "${1:-}" in question:0:) return 1;; question:*) return 0;; *) return 1;; esac; }
taken_recent() { # TAKEN_ISO NOW_EPOCH
  local ep
  [ -n "${1:-}" ] || return 1
  ep=$(iso_to_epoch "$1" 2>/dev/null) || return 0
  [ $(( $2 - ep )) -lt "$TAKE_WINDOW_SEC" ]
}
current_handoff_signal() { # DISPATCH -> gone|settled|live|question:<count>:<ids>
  local d=$1 crc sig
  worker_chain_fields "$d"; crc=$?
  [ "$crc" = 0 ] || return 1
  if [ "$WORKER_GONE" = 1 ]; then printf 'gone\n'; return 0; fi
  if worker_state_settled; then printf 'settled\n'; return 0; fi
  sig=$(question_signal "$d" 2>/dev/null) || return 1
  if is_question_signal "$sig"; then printf '%s\n' "$sig"; else printf 'live\n'; fi
}
list_cmd() {
  local file key d pending taken ready taken_for on_hold now state_line crc latest proj outcome signal
  local -a files=()
  for file in "$SF"/state/claims/*/*/state.json "$SF/state/claims"/*/state.json; do
    [ -f "$file" ] || continue
    files[${#files[@]}]="$file"
  done
  [ "${#files[@]}" -gt 0 ] || exit 0
  now=$(now_epoch)
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    key=$(basename "$(dirname "$file")")
    proj=$(project_for_claim_file "$file")
    if project_excluded "$proj"; then continue; fi
    state_line=$(jq -r '[.dispatchId // "", .leadPending // "", .leadTakenAt // "", .leadReadyAt // "", .leadTakenFor // "", (.onHold == true)] | map(tostring) | join("\u001f")' "$file" 2>/dev/null) || { echo "kept $key unknown: claim state unreadable"; continue; }
    IFS=$'\x1f' read -r d pending taken ready taken_for on_hold <<< "$state_line"
    [ "$on_hold" = true ] && continue
    [ -n "$pending" ] && [ "$pending" = "$d" ] || continue
    # Follow a handover to the latest dispatch first, so a worker that handed its work on is
    # never reported as settled while its successor is still running.
    worker_chain_fields "$d"; crc=$?
    if [ "$crc" != 0 ]; then
      if taken_recent "$taken" "$now"; then continue; fi
      echo "kept $key $d: worker status unreadable"
      continue
    fi
    latest=${SF_CHAIN_DISPATCH:-$d}
    if [ "$latest" != "$d" ] && [ "$WORKER_GONE" != 1 ]; then
      if claim_lock "$file" "$key"; then
        ( export FACTORY_PROJECT="$proj"; sf_load_project >/dev/null 2>&1 && claim_follow_dispatch "$key" "$d" "$latest" 0 ) >/dev/null 2>&1 || true
        claim_unlock "$file" "$key"
      fi
      if [ "$(jq -r '.leadPending // empty' "$file" 2>/dev/null)" != "$latest" ]; then
        echo "kept $key $d: handover to $latest could not be recorded"
        continue
      fi
      d=$latest
      state_line=$(jq -r '[.leadTakenAt // "", .leadReadyAt // "", .leadTakenFor // ""] | map(tostring) | join("\u001f")' "$file" 2>/dev/null) || state_line=$'\x1f\x1f'
      IFS=$'\x1f' read -r taken ready taken_for <<< "$state_line"
    fi
    if [ "$WORKER_GONE" != 1 ] && [ -z "${WORKER_STATE:-}${WORKER_STAGE:-}${WORKER_DETAIL:-}${WORKER_TERMINAL:-}" ]; then
      if taken_recent "$taken" "$now"; then continue; fi
      echo "kept $key $d: worker status unreadable"
      continue
    fi
    if [ "$WORKER_GONE" = 1 ] || worker_state_settled; then
      outcome=settled
      [ "$WORKER_GONE" = 1 ] && outcome=gone
      signal=$outcome
      if taken_recent "$taken" "$now" && { [ -z "$taken_for" ] || [ "$taken_for" = "$signal" ]; }; then continue; fi
      if [ -z "$ready" ]; then
        if claim_lock "$file" "$key"; then
          ready=$(jq -r '.leadReadyAt // empty' "$file" 2>/dev/null)
          if [ -z "$ready" ]; then
            FACTORY_PROJECT="$(project_for_claim_file "$file")" "$SF/bin/claimctl.sh" set-field "$key" leadReadyAt "$(date -u +%FT%TZ)" >/dev/null 2>&1 || true
          fi
          claim_unlock "$file" "$key"
        fi
      fi
      echo "handoff $key $d $outcome"
      continue
    fi
    if ! signal=$(question_signal "$d" 2>/dev/null); then
      if taken_recent "$taken" "$now" && { [ -z "$taken_for" ] || [ "$taken_for" = "unreadable" ]; }; then continue; fi
      echo "kept $key $d: pending questions unreadable"
      continue
    fi
    if is_question_signal "$signal"; then
      if taken_recent "$taken" "$now" && { [ -z "$taken_for" ] || [ "$taken_for" = "$signal" ]; }; then continue; fi
      echo "handoff $key $d question"
      continue
    fi
  done < <(printf '%s\n' "${files[@]}" | LC_ALL=C sort)
  exit 0
}
take_cmd() { # KEY DISPATCH
  local key=${1:-} d=${2:-} file state_line pending cur taken taken_for on_hold ep now proj cur_sig recent now_iso
  [ -n "$key" ] && [ -n "$d" ] || { echo "usage: handoffs.sh take <KEY> <DISPATCH>" >&2; exit 2; }
  file=$(find_claim_file "$key") || { echo "skip $key: no claim"; exit 1; }
  proj=$(project_for_claim_file "$file")
  if project_excluded "$proj"; then echo "skip $key: project excluded"; exit 1; fi
  if ! claim_lock "$file" "$key"; then echo "skip $key: claim busy"; exit 1; fi
  state_line=$(jq -r '[.dispatchId // "", .leadPending // "", .leadTakenAt // "", .leadTakenFor // "", (.onHold == true)] | map(tostring) | join("\u001f")' "$file" 2>/dev/null)
  IFS=$'\x1f' read -r cur pending taken taken_for on_hold <<< "$state_line"
  if [ "$on_hold" = true ]; then
    echo "skip $key $d: claim on hold"
    claim_unlock "$file" "$key"; exit 1
  fi
  if [ -z "$pending" ] || [ "$pending" != "$d" ] || [ "$cur" != "$d" ]; then
    echo "skip $key $d: claim moved on"
    claim_unlock "$file" "$key"; exit 1
  fi
  now=$(now_epoch)
  cur_sig=$(current_handoff_signal "$d" 2>/dev/null) || cur_sig=""
  [ -n "$cur_sig" ] || cur_sig="unreadable"
  recent=0
  if [ -n "$taken" ]; then
    ep=$(iso_to_epoch "$taken" 2>/dev/null) || ep=""
    if [ -z "$ep" ] || [ $(( now - ep )) -lt "$TAKE_WINDOW_SEC" ]; then recent=1; fi
  fi
  if [ "$recent" = 1 ] && { [ -z "$taken_for" ] || [ "$taken_for" = "$cur_sig" ]; }; then
    echo "skip $key $d: handoff already taken"
    claim_unlock "$file" "$key"; exit 1
  fi
  now_iso=$(date -u +%FT%TZ)
  if ! FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" set-field "$key" leadTakenFor "$cur_sig" >/dev/null 2>&1; then
    echo "skip $key $d: could not record take"
    claim_unlock "$file" "$key"; exit 1
  fi
  if ! FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" set-field "$key" leadTakenAt "$now_iso" >/dev/null 2>&1; then
    FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" set-field "$key" leadTakenFor "" >/dev/null 2>&1 || true
    echo "skip $key $d: could not record take"
    claim_unlock "$file" "$key"; exit 1
  fi
  claim_unlock "$file" "$key"
  echo "taken $key $d"
  exit 0
}
case "${1:-}" in
  list) list_cmd;;
  take) shift; take_cmd "$@";;
  *) echo "usage: handoffs.sh list | take <KEY> <DISPATCH>" >&2; exit 2;;
esac
