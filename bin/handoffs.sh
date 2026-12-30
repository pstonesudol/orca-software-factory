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
#   An unreadable worker prints a kept line (never a settled decision). A claim taken less than
#   30 minutes ago is skipped. Exit 0.
# handoffs.sh take <KEY> <DISPATCH>
#   Under the claim lock, stamp leadTakenAt and exit 0. Exit 1 when the claim moved on or a
#   session already took it less than 30 minutes ago; after 30 minutes a retake is allowed.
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
has_pending_question() { # DISPATCH -> 0 when inbox has an unanswered question from it
  local d=$1 out
  out=$(orca orchestration inbox --pending-questions --json 2>/dev/null) || return 1
  printf '%s' "$out" | jq -e --arg d "$d" '
    if (.result.messages? | type) != "array" then false else
      any(.result.messages[]; type == "object" and ((.questionStatus // "pending") == "pending") and (
        ((.from // "") | type) == "string" and (((.from // "") == $d) or ((.from // "") == ("dispatch:" + $d)) or ((.from // "") | endswith(":" + $d)) or ((.from // "") | contains($d)))
        or ((.dispatchId // "") == $d)
        or ((.fromDispatch // "") == $d)
        or ((.fromDispatchId // "") == $d)
        or ((.fromHandle // "") == $d)
        or ((.from_handle // "") == $d)
        or ((.dispatch // "") == $d)
      ))
    end
  ' >/dev/null 2>&1
}
list_cmd() {
  local file key d pending taken ready now take_ep state_line crc latest proj outcome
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
    state_line=$(jq -r '[.dispatchId // "", .leadPending // "", .leadTakenAt // "", .leadReadyAt // ""] | map(tostring) | join("\u001f")' "$file" 2>/dev/null) || { echo "kept $key unknown: claim state unreadable"; continue; }
    IFS=$'\x1f' read -r d pending taken ready <<< "$state_line"
    [ -n "$pending" ] && [ "$pending" = "$d" ] || continue
    if [ -n "$taken" ]; then
      take_ep=$(iso_to_epoch "$taken" 2>/dev/null) || take_ep=""
      if [ -n "$take_ep" ] && [ $(( now - take_ep )) -lt "$TAKE_WINDOW_SEC" ]; then continue; fi
      if [ -z "$take_ep" ]; then continue; fi
    fi
    # Follow a handover to the latest dispatch first, so a worker that handed its work on is
    # never reported as settled while its successor is still running.
    worker_chain_fields "$d"; crc=$?
    if [ "$crc" != 0 ]; then
      echo "kept $key $d: worker status unreadable"
      continue
    fi
    latest=${SF_CHAIN_DISPATCH:-$d}
    if [ "$latest" != "$d" ] && [ "$WORKER_GONE" != 1 ]; then
      proj=$(project_for_claim_file "$file")
      if claim_lock "$file" "$key"; then
        ( export FACTORY_PROJECT="$proj"; sf_load_project >/dev/null 2>&1 && claim_follow_dispatch "$key" "$d" "$latest" 0 ) >/dev/null 2>&1 || true
        claim_unlock "$file" "$key"
      fi
      if [ "$(jq -r '.leadPending // empty' "$file" 2>/dev/null)" != "$latest" ]; then
        echo "kept $key $d: handover to $latest could not be recorded"
        continue
      fi
      d=$latest
    fi
    if [ "$WORKER_GONE" != 1 ] && [ -z "${WORKER_STATE:-}${WORKER_STAGE:-}${WORKER_DETAIL:-}${WORKER_TERMINAL:-}" ]; then
      echo "kept $key $d: worker status unreadable"
      continue
    fi
    if [ "$WORKER_GONE" = 1 ] || worker_state_settled; then
      outcome=settled
      [ "$WORKER_GONE" = 1 ] && outcome=gone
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
    if has_pending_question "$d"; then
      echo "handoff $key $d question"
      continue
    fi
  done < <(printf '%s\n' "${files[@]}" | LC_ALL=C sort)
  exit 0
}
take_cmd() { # KEY DISPATCH
  local key=${1:-} d=${2:-} file state_line pending cur taken ep now proj
  [ -n "$key" ] && [ -n "$d" ] || { echo "usage: handoffs.sh take <KEY> <DISPATCH>" >&2; exit 2; }
  file=$(find_claim_file "$key") || { echo "skip $key: no claim"; exit 1; }
  proj=$(project_for_claim_file "$file")
  if ! claim_lock "$file" "$key"; then echo "skip $key: claim busy"; exit 1; fi
  state_line=$(jq -r '[.dispatchId // "", .leadPending // "", .leadTakenAt // ""] | map(tostring) | join("\u001f")' "$file" 2>/dev/null)
  IFS=$'\x1f' read -r cur pending taken <<< "$state_line"
  if [ -z "$pending" ] || [ "$pending" != "$d" ] || [ "$cur" != "$d" ]; then
    echo "skip $key $d: claim moved on"
    claim_unlock "$file" "$key"; exit 1
  fi
  if [ -n "$taken" ]; then
    ep=$(iso_to_epoch "$taken" 2>/dev/null) || ep=""
    now=$(now_epoch)
    if [ -z "$ep" ] || [ $(( now - ep )) -lt "$TAKE_WINDOW_SEC" ]; then
      echo "skip $key $d: handoff already taken"
      claim_unlock "$file" "$key"; exit 1
    fi
  fi
  if ! FACTORY_PROJECT="$proj" "$SF/bin/claimctl.sh" set-field "$key" leadTakenAt "$(date -u +%FT%TZ)" >/dev/null 2>&1; then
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
