#!/bin/bash
# intake-start.sh [PROJECT<TAB>KEY ...]
# Claims eligible tickets by script and starts each first stage worker with no AI session.
# Stops on the install lock or intake pause. For each eligible ticket in priority order it takes
# the global capacity lock, rechecks limits.maxConcurrentImplementations and limits.maxHeldClaims,
# runs bin/claimctl.sh claim (the only atomic claim), releases the lock, sets Linear to
# linear.claimState, posts the claim comment, reuses or creates the worktree, runs bin/skip.sh
# and starts the first non-skipped stage with bin/run.sh and the first policy model.
# Exit 0 = no failure (including nothing to do, paused, install lock, or a busy/unknown start kept
# for recovery); exit 1 = a failure was recorded and printed for the sweep report.
# shellcheck disable=SC2034 # variables read by sourced lib.sh helpers
FACTORY_DEFER_PROJECT=1
. "$(dirname "$0")/lib.sh"
P="${P:-${POL:-$SF/intake-policy.json}}"
FAILURES=0
fail() { echo "failure: $*"; FAILURES=$((FAILURES+1)); }
BACKOFF_FILE="$SF/state/intake-start-backoff.json"
backoff_active() { # KEY
  local key=$1 until now
  [ -f "$BACKOFF_FILE" ] || return 1
  until=$(jq -r --arg k "$key" '.[$k].until // empty' "$BACKOFF_FILE" 2>/dev/null) || return 1
  [[ "$until" =~ ^[0-9]+$ ]] || return 1
  now=$(now_epoch)
  [ "$now" -lt "$until" ]
}
set_backoff() { # KEY REASON
  local key=$1 reason=$2 now until wait json tmp
  wait=${FACTORY_INTAKE_BACKOFF_SEC:-3600}
  case "$wait" in ''|*[!0-9]*) wait=3600;; esac
  now=$(now_epoch)
  until=$(( now + wait ))
  json='{}'
  if [ -f "$BACKOFF_FILE" ]; then
    json=$(cat "$BACKOFF_FILE" 2>/dev/null) || json='{}'
    printf '%s' "$json" | jq -e 'type=="object"' >/dev/null 2>&1 || json='{}'
  fi
  tmp="$BACKOFF_FILE.tmp.$$"
  mkdir -p "$SF/state" 2>/dev/null || true
  if printf '%s' "$json" | jq --arg k "$key" --argjson u "$until" --arg r "$reason" --arg n "$(date -u +%FT%TZ)" \
      '.[$k]={until:$u,reason:$r,failedAt:$n}' > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$BACKOFF_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
}
clear_backoff() { # KEY
  local key=$1 tmp
  [ -f "$BACKOFF_FILE" ] || return 0
  tmp="$BACKOFF_FILE.tmp.$$"
  if jq --arg k "$key" 'del(.[$k])' "$BACKOFF_FILE" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$BACKOFF_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
}
INIT_LOCK_HELD=0
INIT_LOCK_KEY=""
INIT_LOCK_OWNER=""
unlock_init_claim() { # release the per-ticket lock held across claim initialization, once
  [ "$INIT_LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$INIT_LOCK_KEY" "$INIT_LOCK_OWNER" >/dev/null 2>&1 || true
  INIT_LOCK_HELD=0
}
trap unlock_init_claim EXIT
stop_requested=0
check_stop() {
  if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
    echo "intake-start: install-fix is running (lock install is held); skipping intake"
    return 0
  fi
  if [ -x "$SF/bin/intake-pause.sh" ]; then
    local info rc
    info=$("$SF/bin/intake-pause.sh" show 2>/dev/null); rc=$?
    if [ "$rc" = 0 ]; then
      echo "intake-start: intake is paused ($info); skipping intake"
      return 0
    elif [ "$rc" != 1 ]; then
      fail "cannot read intake pause state"
      return 0
    fi
  fi
  return 1
}
if check_stop; then
  [ "$FAILURES" = 0 ] && exit 0
  exit 1
fi
read_counts() { # sets CAP_ACTIVE CAP_HELD CAP_MAX CAP_HELD_MAX; return 1 on failure
  local out
  CAP_ACTIVE=""; CAP_HELD=""; CAP_MAX=""; CAP_HELD_MAX=""
  CAP_MAX=$(jq -r '.limits.maxConcurrentImplementations // 5' "$P" 2>/dev/null) || return 1
  CAP_HELD_MAX=$(jq -r '.limits.maxHeldClaims // 10' "$P" 2>/dev/null) || return 1
  case "$CAP_MAX" in ''|*[!0-9]*) return 1;; esac
  case "$CAP_HELD_MAX" in ''|*[!0-9]*) return 1;; esac
  out=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active --summary 2>/dev/null) || return 1
  CAP_ACTIVE=$(printf '%s\n' "$out" | awk -F'[ ,]+' '/^[0-9]+ active, [0-9]+ held$/{print $1; exit}')
  CAP_HELD=$(printf '%s\n' "$out" | awk -F'[ ,]+' '/^[0-9]+ active, [0-9]+ held$/{print $3; exit}')
  [[ "$CAP_ACTIVE" =~ ^[0-9]+$ ]] || return 1
  [[ "$CAP_HELD" =~ ^[0-9]+$ ]] || return 1
  return 0
}
LIST=""
if [ $# -gt 0 ]; then
  for arg in "$@"; do
    case "$arg" in
      *$'\t'*) LIST="${LIST:+$LIST$'\n'}$arg";;
      *) LIST="${LIST:+$LIST$'\n'}$arg";;
    esac
  done
else
  ERR_FILE="$TMP/eligible-err.$$"
  LIST=$(FACTORY_PROJECT='' "$SF/bin/eligible.sh" 2>"$ERR_FILE"); ERC=$?
  if [ -s "$ERR_FILE" ]; then
    fail "eligible ticket read problem (exit $ERC): $(head -c 500 "$ERR_FILE" 2>/dev/null | tr '\n' ' ')"
  elif [ "$ERC" -ne 0 ]; then
    fail "could not list eligible tickets (exit $ERC)"
  fi
  rm -f "$ERR_FILE"
  if [ "$ERC" -ne 0 ] && [ -z "$LIST" ]; then
    exit 1
  fi
fi
if [ -z "$LIST" ]; then
  echo "intake-start: no eligible tickets"
  exit "$([ "$FAILURES" = 0 ] && echo 0 || echo 1)"
fi
STOP=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  [ "$STOP" = 0 ] || break
  if printf '%s' "$line" | grep -q $'\t'; then
    PROJECT=${line%%$'\t'*}
    K=${line#*$'\t'}
  else
    PROJECT=$(jq -r '.repositories | keys_unsorted[0] // empty' "$P" 2>/dev/null)
    K=$line
  fi
  [[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || { fail "invalid ticket key: $K"; continue; }
  export FACTORY_PROJECT="$PROJECT"
  if ! sf_load_project >/dev/null 2>&1; then
    fail "$K: cannot load project $PROJECT from policy"
    continue
  fi
  if check_stop; then break; fi
  if backoff_active "$K"; then
    echo "skip $K: intake start failed recently; waiting before retry"
    continue
  fi
  CAP_OWNER="intake-start-$K-$$"
  CAP_WAIT="${FACTORY_CAPACITY_WAIT_SEC:-10}"
  [[ "$CAP_WAIT" =~ ^[0-9]+$ ]] || CAP_WAIT=10
  CAP_END=$(( $(now_epoch) + CAP_WAIT ))
  CAP_OK=0
  while :; do
    if "$SF/bin/lock.sh" acquire capacity "$CAP_OWNER" 5; then CAP_OK=1; break; fi
    [ "$(now_epoch)" -lt "$CAP_END" ] || break
    sleep 0.2 2>/dev/null || sleep 1
  done
  if [ "$CAP_OK" != 1 ]; then
    fail "$K: capacity lock busy; retry next sweep"
    stop_requested=1; STOP=1; continue
  fi
  if ! read_counts; then
    "$SF/bin/lock.sh" release capacity "$CAP_OWNER" >/dev/null 2>&1 || true
    fail "$K: cannot read global implementation capacity"
    STOP=1; continue
  fi
  if [ "$CAP_HELD" -ge "$CAP_HELD_MAX" ]; then
    "$SF/bin/lock.sh" release capacity "$CAP_OWNER" >/dev/null 2>&1 || true
    echo "intake-start: held claims ($CAP_HELD) reached limits.maxHeldClaims ($CAP_HELD_MAX); stopping"
    STOP=1; continue
  fi
  if [ "$CAP_ACTIVE" -ge "$CAP_MAX" ]; then
    "$SF/bin/lock.sh" release capacity "$CAP_OWNER" >/dev/null 2>&1 || true
    echo "intake-start: implementation slots full ($CAP_ACTIVE active, limit $CAP_MAX); stopping"
    STOP=1; continue
  fi
  "$SF/bin/claimctl.sh" claim "$K" >/dev/null 2>&1; CRC=$?
  "$SF/bin/lock.sh" release capacity "$CAP_OWNER" >/dev/null 2>&1 || true
  if [ "$CRC" = 1 ]; then
    echo "skip $K: not claimed (held, blocked, paused, already claimed or install busy)"
    continue
  elif [ "$CRC" != 0 ]; then
    fail "$K: claimctl.sh claim failed (exit $CRC)"
    continue
  fi
  # Hold the per-ticket claim lock across claim initialization so a health sweep cannot recover
  # the new claimed ticket while Linear updates or the worktree are still being set up.
  INIT_LOCK_KEY=$K
  INIT_LOCK_OWNER="intake-start-$K-$$"
  CLAIM_LOCK_OWNER="$INIT_LOCK_OWNER" "$SF/bin/claimctl.sh" lock "$K"; LRC=$?
  if [ "$LRC" != 0 ]; then
    echo "skip $K: claim busy (lock held); leaving the claim for its current holder"
    continue
  fi
  INIT_LOCK_HELD=1
  if ! jq -e '.stage == "claimed" and ((.dispatchId // "") == "") and ((.startInProgress // null) == null)' "$(claim_dir "$K")/state.json" >/dev/null 2>&1; then
    echo "skip $K: claim changed before initialization; leaving it for its current holder"
    unlock_init_claim
    continue
  fi
  echo "claimed $K"
  CLAIM_STATE=$(jq -r '.linear.claimState // "In Progress"' "$P")
  RESET_TO=$(jq -r '.linear.eligibleStates[0] // "Todo"' "$P")
  STATUS_ERR=$(retry orca linear status set "$K" --to "$CLAIM_STATE" 2>&1); SRC=$?
  COMMENT_ERR=$(retry orca linear comment add "$K" --body "Claimed by Software Factory.
Authored by AI" 2>&1); CMC=$?
  if [ "$SRC" != 0 ] || [ "$CMC" != 0 ]; then
    [ "$SRC" = 0 ] || fail "$K: could not set Linear status to $CLAIM_STATE (exit $SRC): $(printf '%s' "$STATUS_ERR" | head -c 200)"
    [ "$CMC" = 0 ] || fail "$K: could not post the claim comment (exit $CMC): $(printf '%s' "$COMMENT_ERR" | head -c 200)"
    unlock_init_claim
    continue
  fi
  W=$(worktree_of "$K")
  if [ -z "$W" ]; then
    git -C "$CHECKOUT" fetch -q origin "$BASE_BRANCH" >/dev/null 2>&1 || true
    orca worktree create --repo "name:$REPO_NAME" --name "$(echo "$K" | tr A-Z a-z)-work" --base-branch "origin/$BASE_BRANCH" --branch "factory/$K" --setup skip --json >/dev/null 2>&1
    W=$(worktree_of "$K")
    if [ -z "$W" ]; then
      if retry orca linear label add "$K" --label needs-human >/dev/null 2>&1; then
        retry orca linear comment add "$K" --body "Factory: could not create a worktree for $K; added needs-human, the claim is released and the issue is back in $RESET_TO. Authored by AI" >/dev/null 2>&1 || true
        retry orca linear status set "$K" --to "$RESET_TO" >/dev/null 2>&1 || true
        "$SF/bin/claimctl.sh" release "$K" released >/dev/null 2>&1 || true
        fail "$K: worktree missing and could not be created; needs-human added and claim released"
      else
        retry orca linear comment add "$K" --body "Factory: could not create a worktree for $K, and could not add needs-human. The claim is kept and the issue stays in $CLAIM_STATE. Authored by AI" >/dev/null 2>&1 || true
        fail "$K: worktree missing and could not be created; could not add needs-human, claim kept for recovery"
      fi
      set_backoff "$K" "worktree creation failed"
      unlock_init_claim
      continue
    fi
    orca worktree set --worktree "path:$W" --no-parent >/dev/null 2>&1 || true
  fi
  clear_backoff "$K"
  SKIP_ERR=$("$SF/bin/skip.sh" "$K" 2>&1); SKC=$?
  if [ "$SKC" != 0 ]; then
    fail "$K: bin/skip.sh failed (exit $SKC): $(printf '%s' "$SKIP_ERR" | head -c 200)"
    unlock_init_claim
    continue
  fi
  STAGE=$(first_stage "$K" 2>/dev/null)
  if [ -z "$STAGE" ]; then
    fail "$K: no first stage to start"
    unlock_init_claim
    continue
  fi
  ROLE=$(stage_role "$STAGE")
  MODEL=$(jq -r --arg r "$ROLE" '.models[$r][0] // empty' "$P" 2>/dev/null)
  if [ -z "$MODEL" ]; then
    fail "$K: no model configured for role $ROLE"
    unlock_init_claim
    continue
  fi
  # Transfer the held claim lock to run.sh, which verifies the owner and releases it on every exit.
  INIT_LOCK_HELD=0
  RUN_SH_LOCK_OWNER="$INIT_LOCK_OWNER" "$SF/bin/run.sh" "$K" "$STAGE" "$MODEL"; RRC=$?
  "$SF/bin/claimctl.sh" unlock "$K" "$INIT_LOCK_OWNER" >/dev/null 2>&1 || true
  if [ "$RRC" = 0 ]; then
    echo "started $K $STAGE"
  elif [ "$RRC" = 5 ]; then
    echo "skip $K: stage $STAGE busy; leaving it for recovery"
  elif [ "$RRC" = 7 ] || [ "$RRC" -ge 128 ]; then
    echo "skip $K: stage $STAGE start result unknown; keeping the claim active and starting nothing else"
    STOP=1
  else
    fail "$K: stage $STAGE worker did not start (run.sh exit $RRC); claim kept for recovery"
  fi
done <<< "$LIST"
if [ "$FAILURES" != 0 ]; then
  echo "intake-start: $FAILURES failure(s)"
  exit 1
fi
exit 0
