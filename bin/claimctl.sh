#!/bin/bash
# claimctl.sh set-stage KEY STAGE [DISPATCH_ID] | heartbeat KEY | set-field KEY NAME VALUE | release KEY STAGE | active | show KEY
. "$(dirname "$0")/lib.sh"
cmd=$1; K=$2
case $cmd in
 set-stage)
  F="$CLAIMS/$K/state.json"; [ -f "$F" ] || { echo "no claim $K" >&2; exit 1; }
  jq --arg s "$3" --arg d "${4:-}" --arg n "$(date -u +%FT%TZ)" \
    '.stage=$s | .stageStartedAt=$n | .updatedAt=$n | (if $d!="" then .dispatchId=$d else . end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 release)
  F="$CLAIMS/$K/state.json"
  jq --arg s "$3" --arg n "$(date -u +%FT%TZ)" '.stage=$s | .updatedAt=$n | .releasedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 active) # active [impl|idea|all]  default impl: implementation claims only (these use the concurrency slots)
  for d in "$CLAIMS"/*/; do k=$(basename "$d"); s=$(jq -r .stage "$d/state.json" 2>/dev/null); kd=$(jq -r '.kind // "impl"' "$d/state.json" 2>/dev/null)
    case "$s" in done|released|"") continue;; esac
    case "${K:-impl}" in all) echo "$k";; idea) [ "$kd" = idea ] && echo "$k";; *) [ "$kd" != idea ] && echo "$k";; esac
  done;;
 heartbeat)
  F="$CLAIMS/$K/state.json"
  jq --arg n "$(date -u +%FT%TZ)" '.heartbeatAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 set-field)
  F="$CLAIMS/$K/state.json"
  jq --arg k "$3" --arg v "$4" '.[$k]=($v|if .=="true" then true elif .=="false" then false else . end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 show) cat "$CLAIMS/$K/state.json";;
esac
