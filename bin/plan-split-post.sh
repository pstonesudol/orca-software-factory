#!/bin/bash
# plan-split-post.sh KEY   post one split proposal for an oversized plan and hand the ticket to the owner.
# Run by bin/run.sh on a valid split (exit 3 from bin/plan-size.sh), or safely again by hand. Takes the
# per-ticket claim lock itself unless PLAN_SPLIT_CLAIM_LOCK_HELD=1 says the caller already holds it.
# Posts the checklist once behind the factory-idea-split:v1 marker, phases spec-ready, agent-ready, the
# ticket state and the owner assignee, and releases the claim as done. When linear.assignee is not me, the
# posted comment also tells the owner to restore the configured assignee on the kept ticket or each released
# child. Holds with needs-human and no marker when ideas.enabled is not true, when idea revision or split
# state already exists, or when the posted comment cannot be read back.
. "$(dirname "$0")/lib.sh"
set -o pipefail
K=$1
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2

LOCK_MINE=0
if [ "${PLAN_SPLIT_CLAIM_LOCK_HELD:-0}" != 1 ]; then
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 1 ] && echo "claim busy: $K"
    exit 5
  fi
  LOCK_MINE=1
  trap '[ "$LOCK_MINE" = 1 ] && "$SF/bin/claimctl.sh" unlock "$K"' EXIT
fi

SR=$(policy '.ideas.labels.specReady // "spec-ready"')
AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
PL=$(policy '.ideas.labels.childPlanLabel // "plan-approval-required"')
CS=$(policy '.ideas.childState // "Todo"')
CLAIM_F="$(claim_dir "$K")/state.json"

label_names() { # JSON
  printf '%s' "$1" | jq -r '
    (if (.result.issue.labels | type) == "array" then .result.issue.labels
     elif ((.result.issue.labels.nodes? // null) | type) == "array" then .result.issue.labels.nodes
     else [] end)
    | map(if type == "object" then (.name // "") else . end)
    | .[] | select(type == "string" and length > 0)
  ' 2>/dev/null
}
has_label() { printf '%s\n' "$LABELS" | grep -qx "$1"; }
claim_finished() {
  [ -f "$CLAIM_F" ] && jq -e '(.stage // "") == "done" or (.stage // "") == "released"' "$CLAIM_F" >/dev/null 2>&1
}

J=$(retry orca linear issue "$K" --comments --json 2>/dev/null) || { echo "$K: cannot read ticket with comments" >&2; exit 1; }
idea_comments_complete "$J" || { echo "$K: cannot read complete idea comments" >&2; exit 1; }
LABELS=$(label_names "$J")
if has_label "$SR" && ! has_label agent-ready && claim_finished; then
  echo "already handed over"
  exit 0
fi

PS=$("$SF/bin/plan-size.sh" "$K"); PRC=$?
if [ "$PRC" != 3 ]; then
  echo "$K: plan-size.sh exited $PRC, a valid split is required" >&2
  exit 1
fi
EST=$(printf '%s' "$PS" | jq -r '.estimate // empty') || EST=""
LIM=$(printf '%s' "$PS" | jq -r '.limit // empty') || LIM=""
SPLIT_TEXT=$(printf '%s' "$PS" | jq -r '.split[]?') || SPLIT_TEXT=""
[ -n "$EST" ] && [ -n "$LIM" ] && [ -n "$SPLIT_TEXT" ] || { echo "$K: plan-size.sh did not report a split with an estimate and limit" >&2; exit 1; }

clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$@"; }
RAW="$TMP/$K-plan-split-raw.md"
BODY="$TMP/$K-plan-split-comment.md"
HOLD="$TMP/$K-plan-hold.md"
mkdir -p "$TMP"

write_proposal() {
  local assignee split_release keep_step
  assignee=$(policy '.linear.assignee // "me"' 2>/dev/null) || assignee="me"
  case "$assignee" in
    me|"")
      split_release="remove $PL and add agent-ready"
      keep_step="remove $SR, and add agent-ready";;
    unassigned|null)
      split_release="remove $PL, add agent-ready, and clear the assignee so intake can pick it up"
      keep_step="remove $SR, add agent-ready, and clear the assignee so intake can pick it up";;
    *)
      split_release="remove $PL, add agent-ready, and assign it to $assignee so intake can pick it up"
      keep_step="remove $SR, add agent-ready, and assign the ticket to $assignee so intake can pick it up";;
  esac
  {
    echo '<!-- factory-idea-split:v1 -->'
    echo
    echo "Why: the plan is estimated at $EST changed lines and the limit is $LIM."
    echo "Nothing has been built or created yet."
    echo
    echo '### Proposed split'
    printf '%s\n' "$SPLIT_TEXT"
    echo
    echo "To split: add $AS. The tickets are created in $CS with $PL and assigned to the owner. To release each one, $split_release."
    echo
    echo "To keep one change: add the line \"Keep as one change: <reason>\" to the ticket description, $keep_step."
    echo
    echo 'Authored by AI'
  } > "$RAW" || exit 1
  clean "$RAW" > "$BODY" || exit 1
  rm -f "$RAW"
}
write_hold_body() { # MODE
  local mode=$1 reason_text
  case "$mode" in
    ideas-off) reason_text="The idea lane is off, so the factory did not hand this ticket to it. Create the tickets by hand, or add the line \"Keep as one change: <reason>\" to the ticket description, then remove needs-human.";;
    existing) reason_text="This ticket already has idea revision or split state, so the factory cannot hand this plan to the idea lane. Create the tickets by hand, or add the line \"Keep as one change: <reason>\" to the ticket description, then remove needs-human.";;
    *) reason_text="The proposed split comment could not be read back completely, so the ticket was held for the owner. Create the tickets by hand from the proposed split, or add the line \"Keep as one change: <reason>\" to the ticket description, then remove needs-human.";;
  esac
  {
    echo '## Plan split needed'
    echo
    echo "Why: the plan is estimated at $EST changed lines and the limit is $LIM."
    echo "Nothing has been built or created yet."
    echo
    echo '### Proposed split'
    printf '%s\n' "$SPLIT_TEXT"
    echo
    printf '%s\n' "$reason_text"
    echo
    echo 'Authored by AI'
  } > "$RAW" || exit 1
  clean "$RAW" > "$HOLD" || exit 1
  rm -f "$RAW"
}

IDEAS_ON=$(policy '.ideas.enabled' 2>/dev/null) || IDEAS_ON=""
if [ "$IDEAS_ON" != "true" ]; then
  write_hold_body ideas-off
  plan_hold "$K" "$HOLD" "plan split proposal needs manual handling because ideas.enabled is not true" || exit 1
  echo "held with needs-human: $K (ideas.enabled is not true)"
  exit 0
fi

EXISTING=0
if printf '%s' "$J" | jq -e '[.result.comments[]? | select((.body // "") | contains("<!-- factory-idea-revision:v1"))] | length > 0' >/dev/null 2>&1; then
  EXISTING=1
fi
if [ -e "$SF/state/ideas/$K.split.json" ] || [ -e "$SF/state/ideas/$K.project.json" ]; then
  EXISTING=1
fi
if [ "$EXISTING" = 1 ]; then
  write_hold_body existing
  plan_hold "$K" "$HOLD" "plan split proposal needs manual handling because idea revision or split state already exists" || exit 1
  echo "held with needs-human: $K (idea revision or split state already exists)"
  exit 0
fi

write_proposal
post_once() {
  local found body
  body=$(cat "$1") || exit 1
  found=$(issue_comment_present "$K" "$body") || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  [ "$found" != true ] || return 0
  if [ "$use_body" = false ]; then
    use_body=true
    orca linear comment add "$K" --body-file "$1" >/dev/null
  else
    orca linear comment add "$K" --body "$body" >/dev/null
  fi
}
post() {
  local use_body=false
  retry post_once "$1"
}
post "$BODY" || { echo "$K: failed to post the split proposal" >&2; exit 1; }

RB=$(retry orca linear issue "$K" --comments --json 2>/dev/null) || RB=""
READBACK_OK=0
if [ -n "$RB" ] && idea_comments_complete "$RB"; then
  if printf '%s' "$RB" | jq -e --arg body "$(cat "$BODY")" '
    def dash: gsub("[\u2013\u2014]"; "-");
    ($body | dash) as $sent
    | [.result.comments | to_entries[] | select(((.value.body // "") | contains("<!-- factory-idea-split:v1 -->")))] as $ms
    | if ($ms | length) == 0 then false
      else ($ms | max_by(.key)) as $last
        | (($last.value.bodyTruncated // false) != true)
          and ((($last.value.body // "") | dash) == $sent
               or (($last.value.body // "") | dash) == ($sent + "\n"))
      end
  ' >/dev/null 2>&1; then
    READBACK_OK=1
  fi
fi
if [ "$READBACK_OK" != 1 ]; then
  write_hold_body readback
  plan_hold "$K" "$HOLD" "plan split proposal could not be read back completely" || exit 1
  echo "held with needs-human: $K (proposal could not be read back)"
  exit 0
fi

retry orca linear label add "$K" --label "$SR" >/dev/null || { echo "$K: could not add label $SR" >&2; exit 1; }
if has_label agent-ready; then
  retry orca linear label remove "$K" --label agent-ready >/dev/null || { echo "$K: could not remove label agent-ready" >&2; exit 1; }
fi
retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null || { echo "$K: could not move ticket to $RESET_STATE" >&2; exit 1; }
retry orca linear assignee set "$K" --me >/dev/null || { echo "$K: could not assign ticket to the owner" >&2; exit 1; }
if [ -f "$CLAIM_F" ]; then
  "$SF/bin/claimctl.sh" release "$K" "done" || { echo "$K: could not release claim" >&2; exit 1; }
fi
log "$K" plan-size "split proposed; label $SR added; claim released done"
echo "posted $K"
