#!/bin/bash
# idea-claim.sh KEY   claim an idea ticket for the idea lane: mkdir the claim (atomic), kind idea, claim comment. Exit 1 if already claimed.
# Idea claims never use an implementation concurrency slot (claimctl.sh active ignores kind idea) but the watchdog covers them.
. "$(dirname "$0")/lib.sh"
K=$1
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "idea claim $K refused: install-fix is running (lock install is held)" >&2
  exit 1
fi
if [ -x "$SF/bin/intake-pause.sh" ]; then
  P_INFO=$("$SF/bin/intake-pause.sh" show 2>/dev/null); P_RC=$?
  case "$P_RC" in
    0)
      P_OWNER=${P_INFO%% *}; P_EXP=${P_INFO##* }; P_REASON=${P_INFO#* }; P_REASON=${P_REASON% *}
      echo "idea claim $K refused: intake is paused by $P_OWNER until $P_EXP ($P_REASON)" >&2
      exit 1;;
    1) ;;
    *)
      echo "idea claim $K refused: cannot read intake pause state" >&2
      exit 1;;
  esac
fi
D=$(claim_dir "$K")
if [ -d "$D" ] && [ "$(jq -r .stage "$D/state.json" 2>/dev/null)" != "released" ] && [ "$(jq -r .stage "$D/state.json" 2>/dev/null)" != "done" ]; then echo "$K already claimed"; exit 1; fi
rm -rf "$D"; mkdir_lock "$D" || { echo "$K already claimed"; exit 1; }
N=$(date -u +%FT%TZ)
jq -n --arg k "$K" --arg n "$N" '{issue:$k,kind:"idea",owner:"factory-lead",startedAt:$n,attempts:0,stage:"idea-design",stageStartedAt:$n,updatedAt:$n}' > "$D/state.json"
retry orca linear comment add "$K" --body "Claimed by Software Factory (idea lane). I will post a spec and a proposed split here. I will not write code, open pull requests or create branches. Authored by AI" >/dev/null 2>&1
log "$K" idea-claim "claimed by the idea sweep"
echo "claimed $K"
