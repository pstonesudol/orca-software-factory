#!/bin/bash
# owner-approve.sh KEY --pr N --head SHA --json [--repo SLUG] [--sf DIR]
# Records the owner's approval by adding the configured approval label to one pull request,
# after proving from the claim that the pull request is the one the dashboard showed.
# It only records the label; it never merges. See docs/OWNER-APPROVE-JSON.md.
# Exit codes: 0 approved, 2 bad arguments, 3 unreadable policy or claim,
# 4 refused, 5 changed, 6 forge unreadable, 7 label left behind,
# 129, 130, 143 interrupted by HUP, INT or TERM.
# shellcheck disable=SC2034 # read by bin/lib.sh when sourced
FACTORY_DEFER_PROJECT=1
export FACTORY_DEFER_PROJECT
exec 3>&1 4>&2

KEY=""
PR_ARG=""
PR_INPUT=""
HEAD_ARG=""
REPO_ARG=""
SF_ARG=""
JSON_COUNT=0
BAD_ARGS=0
HAVE_PR=0
HAVE_HEAD=0
HAVE_REPO=0
HAVE_SF=0

usage() {
  cat >&2 <<'EOF'
Usage:
  owner-approve.sh KEY --pr N --head SHA --json [--repo SLUG] [--sf DIR]
EOF
}

bad_arguments() { # MESSAGE
  local msg=${1:-"Invalid arguments."}
  local pr_json="null"
  case "$PR_INPUT" in
    ''|*[!0-9]*) ;;
    *) pr_json=$PR_INPUT; [ "${#PR_INPUT}" -le 18 ] || pr_json="null";;
  esac
  if [ "$JSON_COUNT" -ge 1 ] && command -v jq >/dev/null 2>&1; then
    jq -nc --arg msg "$msg" --arg ticket "$KEY" --arg repo "$REPO_ARG" \
      --arg head "$HEAD_ARG" --argjson pr "$pr_json" '
      {schemaVersion:1,ok:false,approved:false,changed:false,code:"bad-arguments",
       message:$msg,
       ticket:(if $ticket == "" then null else $ticket end),
       repository:(if $repo == "" then null else $repo end),
       pullRequest:$pr,
       head:(if $head == "" then null else $head end),
       diffSha:null,labelLeftBehind:false}
    '
  fi
  usage
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --json)
      JSON_COUNT=$((JSON_COUNT+1)); shift;;
    --pr)
      if [ "$HAVE_PR" = 1 ] || [ $# -lt 2 ]; then BAD_ARGS=1; else PR_INPUT=$2; HAVE_PR=1; fi
      shift; [ $# -gt 0 ] && shift;;
    --head)
      if [ "$HAVE_HEAD" = 1 ] || [ $# -lt 2 ]; then BAD_ARGS=1; else HEAD_ARG=$2; HAVE_HEAD=1; fi
      shift; [ $# -gt 0 ] && shift;;
    --repo)
      if [ "$HAVE_REPO" = 1 ] || [ $# -lt 2 ]; then BAD_ARGS=1; else REPO_ARG=$2; HAVE_REPO=1; fi
      shift; [ $# -gt 0 ] && shift;;
    --sf)
      if [ "$HAVE_SF" = 1 ] || [ $# -lt 2 ]; then BAD_ARGS=1; else SF_ARG=$2; HAVE_SF=1; fi
      shift; [ $# -gt 0 ] && shift;;
    -h|--help)
      usage; exit 0;;
    -*)
      BAD_ARGS=1; shift;;
    *)
      if [ -z "$KEY" ]; then KEY=$1; else BAD_ARGS=1; fi
      shift;;
  esac
done

if [ "$JSON_COUNT" != 1 ]; then
  if [ "$JSON_COUNT" -gt 1 ]; then bad_arguments "Pass --json once."; fi
  usage
  exit 2
fi
if [ "$BAD_ARGS" = 1 ]; then bad_arguments "Unknown, repeated or malformed argument."; fi
[[ "$KEY" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || bad_arguments "KEY must look like ABC-123."
if [ "$HAVE_PR" != 1 ] || [[ ! "$PR_INPUT" =~ ^[1-9][0-9]*$ ]]; then
  bad_arguments "--pr must be a positive whole number."
fi
PR_ARG=$PR_INPUT
if [ "$HAVE_HEAD" != 1 ] || { [[ ! "$HEAD_ARG" =~ ^[0-9a-f]{40}$ ]] && [[ ! "$HEAD_ARG" =~ ^[0-9a-f]{64}$ ]]; }; then
  bad_arguments "--head must be a full lowercase commit (40 or 64 hexadecimal characters)."
fi
if [ "$HAVE_REPO" = 1 ] && [[ ! "$REPO_ARG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
  bad_arguments "--repo must be a repository slug."
fi
if [ "$HAVE_SF" = 1 ] && [ -z "$SF_ARG" ]; then
  bad_arguments "--sf needs a directory."
fi
command -v jq >/dev/null 2>&1 || { echo "owner-approve.sh: jq is not installed" >&2; exit 1; }

CURRENT_HEAD="$HEAD_ARG"
CURRENT_DIFF=""
CURRENT_REPO=""
CURRENT_PR=$PR_ARG

emit_answer() { # EXIT CODE MESSAGE APPROVED CHANGED LABEL_LEFT_BEHIND
  trap '' TERM INT HUP
  local ec=$1 code=$2 msg=$3 approved=${4:-false} changed=${5:-false} left=${6:-false}
  jq -nc --arg code "$code" --arg msg "$msg" --arg ticket "$KEY" \
    --arg repo "$CURRENT_REPO" --arg head "$CURRENT_HEAD" --arg diff "$CURRENT_DIFF" \
    --argjson pr "$CURRENT_PR" --argjson approved "$approved" \
    --argjson changed "$changed" --argjson left "$left" '
    {schemaVersion:1,ok:$approved,approved:$approved,changed:$changed,
     code:$code,message:$msg,ticket:$ticket,
     repository:(if $repo == "" then null else $repo end),
     pullRequest:$pr,
     head:(if $head == "" then null else $head end),
     diffSha:(if $diff == "" then null else $diff end),
     labelLeftBehind:$left}
  ' >&3
  printf '%s\n' "$msg" >&4
  exit "$ec"
}

signal_exit() { # SIGNAL CODE
  local sig=$1 code=$2
  trap '' TERM INT HUP
  if declare -F _factory_running_cleanup >/dev/null 2>&1; then _factory_running_cleanup; fi
  if [ "${LABEL_MAYBE_ADDED:-0}" = 1 ] && [ -n "${LABEL:-}" ] && [ -n "${REPO_GH:-}" ]; then
    LABEL_MAYBE_ADDED=0
    if ! gh_try cr_label_remove "$REPO_GH" "$PR" "$LABEL" >/dev/null 2>&1; then
      emit_answer 7 label-left-behind "The label $LABEL was left on $REPO_GH pull request $PR and must be removed by hand." false false true
    fi
  fi
  emit_answer "$code" interrupted "The command was stopped by SIG$sig before it finished; no approval was recorded."
}
# Install the stop signal traps before the policy and shared helper scripts are read,
# so a signal can always print a JSON answer with what is available here.
trap 'signal_exit TERM 143' TERM
trap 'signal_exit INT 130' INT
trap 'signal_exit HUP 129' HUP

agent_session_detected() {
  local v val
  for v in CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE CLAUDE_CODE_IS_COWORK \
    OPENCODE_SESSION_ID OPENCODE_BIN_PATH OPENCODE AGENT AI_AGENT \
    CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID \
    ORCA_SESSION_ID ORCA_AGENT_SESSION_ID ORCA_TASK_ID ORCA_DISPATCH_ID ORCA_WORKER \
    FACTORY_WORKER CI GITHUB_ACTIONS; do
    eval "val=\${$v:-}"
    [ -n "$val" ] && return 0
  done
  return 1
}

if agent_session_detected; then
  emit_answer 4 agent-session "This command refuses to run from an agent session."
fi

if [ -n "$SF_ARG" ]; then
  FACTORY_SF="$SF_ARG"
  export FACTORY_SF
fi
HERE=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
# Record this running script for installs and check the replacement marker once. Children must never
# inherit record-only: they need their own normal marker check and record. Keep this variable unexported
# even when the parent environment exported it.
FACTORY_RUNNING_RECORD=record-only
export -n FACTORY_RUNNING_RECORD 2>/dev/null || true
# shellcheck source=bin/lib.sh
. "$HERE/lib.sh"
# shellcheck source=bin/approval-diff.sh
. "$HERE/approval-diff.sh"
if [ "${_FACTORY_UPDATE_RUNNING:-0}" = 1 ]; then
  emit_answer 4 update-running "An update is running. Try again in a minute."
fi

R=""
PR=$PR_ARG
LABEL=""
LABEL_MAYBE_ADDED=0

cleanup() {
  trap '' TERM INT HUP
  if declare -F _factory_running_cleanup >/dev/null 2>&1; then _factory_running_cleanup; fi
  if [ "${LABEL_MAYBE_ADDED:-0}" = 1 ] && [ -n "${LABEL:-}" ] && [ -n "${REPO_GH:-}" ]; then
    LABEL_MAYBE_ADDED=0
    gh_try cr_label_remove "$REPO_GH" "$PR" "$LABEL" >/dev/null 2>&1 || true
  fi
  if [ "${LOCK_HELD:-0}" = 1 ]; then
    FACTORY_SF="$SF" FACTORY_POLICY="$POL" FACTORY_PROJECT="$FACTORY_PROJECT" FACTORY_DEFER_PROJECT=0 \
      "$SF/bin/claimctl.sh" unlock "$KEY" "$LOCK_OWNER" >/dev/null 2>&1 || true
    LOCK_HELD=0
  fi
  rm -f "$GH_TRY_FILE" "${TMP:-}/ghtry-$$.err" 2>/dev/null || true
}
trap cleanup EXIT

policy_readable() {
  [ -f "$POL" ] && [ -r "$POL" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  jq -e 'type == "object"' "$POL" >/dev/null 2>&1
}

repo_slug_jq() {
  cat <<'EOF'
def repo_slug($v):
  ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
    | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
  | if (type == "string") and length > 0 and test("^[a-z0-9_][a-z0-9_.-]*$") then . else null end;
EOF
}

resolve_repo() { # SLUG -> prints the repository policy key, or nothing
  local filter
  filter="$(repo_slug_jq)"'
    (.repositories | if type == "object" then to_entries else [] end)
    | map(select((.value | type) == "object") | {name:.key, slug:repo_slug(.value)})
    | map(select(.slug == $slug)) | .[0].name // empty
  '
  jq -r --arg slug "$1" "$filter" "$POL" 2>/dev/null
}

# The switch rule twins the actions.approve clause in bin/status.sh; keep the pair in step.
approve_enabled() {
  jq -e 'if (.dashboard | type) == "object" then
      if (.dashboard.actions | type) == "object" then (.dashboard.actions.approve == true) else false end
    else false end' "$POL" >/dev/null 2>&1
}

claimctl_run() {
  FACTORY_SF="$SF" FACTORY_POLICY="$POL" FACTORY_PROJECT="$FACTORY_PROJECT" FACTORY_DEFER_PROJECT=0 \
    "$SF/bin/claimctl.sh" "$@"
}

policy_readable || emit_answer 3 policy-unreadable "The policy file cannot be read or is not valid JSON."
approve_enabled || emit_answer 4 switch-off "Recording approval from the dashboard is off (dashboard.actions.approve is not true)."

if [ "$HAVE_REPO" = 1 ]; then
  REPO_POLICY_KEY=$(resolve_repo "$REPO_ARG")
  if [ -z "$REPO_POLICY_KEY" ]; then
    emit_answer 4 wrong-repository "No configured repository has the slug $REPO_ARG."
  fi
  FACTORY_PROJECT="$REPO_POLICY_KEY"
  export FACTORY_PROJECT
fi
if ! sf_load_project >/dev/null 2>&1; then
  emit_answer 4 wrong-repository "No single repository could be selected; pass --repo SLUG."
fi
R="$REPO_GH"
CURRENT_REPO="$REPO_GH"

F="$(claim_dir "$KEY")/state.json"
claim_readable() {
  [ -f "$F" ] && [ -r "$F" ] && jq -e 'type == "object"' "$F" >/dev/null 2>&1
}
claim_fields() { # sets C_STAGE C_REPO C_PR C_AWAIT_HEAD C_AWAIT_DIFF
  C_STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null) || return 1
  C_REPO=$(jq -r '.repo // empty' "$F" 2>/dev/null) || return 1
  C_PR=$(jq -r '.prNumber // empty' "$F" 2>/dev/null) || return 1
  C_AWAIT_HEAD=$(jq -r '.awaitingHead // empty' "$F" 2>/dev/null) || return 1
  C_AWAIT_DIFF=$(jq -r '.awaitingDiffSha // empty' "$F" 2>/dev/null) || return 1
  return 0
}
check_claim_for_approval() {
  if [ ! -f "$F" ]; then
    emit_answer 4 wrong-repository "There is no claim for $KEY in this repository."
  fi
  claim_readable || emit_answer 3 claim-unreadable "The claim for $KEY cannot be read or is not valid JSON."
  claim_fields || emit_answer 3 claim-unreadable "The claim for $KEY cannot be read."
  if [ "$C_STAGE" != "awaiting-approval" ]; then
    emit_answer 4 wrong-stage "The claim for $KEY is not awaiting approval."
  fi
  if [ "$C_REPO" != "$REPO_GH" ]; then
    emit_answer 4 wrong-repository "The claim for $KEY belongs to another repository."
  fi
  if [ "$C_PR" != "$PR_ARG" ]; then
    emit_answer 4 wrong-pull-request "The claim for $KEY is for another pull request."
  fi
}

check_claim_for_approval
allow_bot_merge || emit_answer 4 bot-merge-off "Bot merging is off for this repository; merge the pull request by hand."

LOCK_OWNER="owner-approve-$$"
CLAIM_LOCK_OWNER="$LOCK_OWNER"
export CLAIM_LOCK_OWNER
# Mark the lock as held before taking it: a stop signal that lands while claimctl
# is acquiring would otherwise leave the lock behind until it counts as stale. The
# unlock below is owner guarded, so a mark cleared late never releases another run's lock.
LOCK_HELD=1
if ! claimctl_run lock "$KEY" >/dev/null 2>&1; then
  LOCK_HELD=0
  emit_answer 4 claim-busy "The claim lock is held by another process."
fi

check_claim_for_approval
AWAIT_HEAD=$C_AWAIT_HEAD
AWAIT_DIFF=$C_AWAIT_DIFF

if ! gh_try cr_view "$REPO_GH" "$PR" state,headSha >&2; then
  emit_answer 6 forge-unreadable "The pull request state could not be read from the forge."
fi
if ! jq -e 'type == "object" and (.state | type) == "string" and (.headSha | type) == "string" and (.headSha | length) > 0' "$GH_TRY_FILE" >/dev/null 2>&1; then
  emit_answer 6 forge-unreadable "The forge answer for the pull request state could not be parsed."
fi
LIVE_STATE=$(jq -r '.state' "$GH_TRY_FILE")
LIVE_HEAD=$(jq -r '.headSha' "$GH_TRY_FILE")
CURRENT_HEAD="$LIVE_HEAD"
case "$LIVE_STATE" in
  merged) emit_answer 4 pull-request-merged "The pull request is already merged.";;
  closed) emit_answer 4 pull-request-closed "The pull request is closed.";;
  open) ;;
  *) emit_answer 6 forge-unreadable "The forge reported an unknown pull request state.";;
esac

if ! diff_sha_checked >&2; then
  emit_answer 6 forge-unreadable "The pull request diff could not be read from the forge."
fi
CURRENT_DIFF="$DIFF_SHA"

if [ "$LIVE_HEAD" != "$HEAD_ARG" ] || [ "$LIVE_HEAD" != "$AWAIT_HEAD" ] || [ "$DIFF_SHA" != "$AWAIT_DIFF" ]; then
  emit_answer 5 changed "The pull request changed since the dashboard showed it." false true false
fi

if ! gh_try cr_view "$REPO_GH" "$PR" labels >&2; then
  emit_answer 6 forge-unreadable "The pull request labels could not be read from the forge."
fi
if ! jq -e 'type == "object" and (.labels | type) == "array" and all(.labels[]; type == "string")' "$GH_TRY_FILE" >/dev/null 2>&1; then
  emit_answer 6 forge-unreadable "The forge answer for the pull request labels could not be parsed."
fi
LABEL=$(approval_label)
if jq -e --arg l "$LABEL" '[.labels[]] | index($l) != null' "$GH_TRY_FILE" >/dev/null 2>&1; then
  emit_answer 0 already-approved "The pull request already has the approval label." true false false
fi

remove_approval_label() {
  if gh_try cr_label_remove "$REPO_GH" "$PR" "$LABEL" >&2; then
    LABEL_MAYBE_ADDED=0
    return 0
  fi
  LABEL_MAYBE_ADDED=0
  emit_answer 7 label-left-behind "The label $LABEL was left on $REPO_GH pull request $PR and must be removed by hand." false false true
}

LABEL_MAYBE_ADDED=1
if ! gh_try cr_label_add "$REPO_GH" "$PR" "$LABEL" >&2; then
  # A failed add may still have applied the label on the forge. Re-read the
  # labels; unless they read back cleanly without the label, remove it.
  if gh_try cr_view "$REPO_GH" "$PR" labels >&2 \
    && jq -e 'type == "object" and (.labels | type) == "array" and all(.labels[]; type == "string")' "$GH_TRY_FILE" >/dev/null 2>&1 \
    && ! jq -e --arg l "$LABEL" '[.labels[]] | index($l) != null' "$GH_TRY_FILE" >/dev/null 2>&1; then
    LABEL_MAYBE_ADDED=0
  else
    remove_approval_label
  fi
  emit_answer 6 forge-unreadable "The approval label could not be added to the pull request."
fi

SECOND_HEAD=""
if ! gh_try cr_view "$REPO_GH" "$PR" headSha >&2; then
  remove_approval_label
  emit_answer 6 forge-unreadable "The pull request head could not be read after adding the label."
fi
if ! jq -e 'type == "object" and (.headSha | type) == "string" and (.headSha | length) > 0' "$GH_TRY_FILE" >/dev/null 2>&1; then
  remove_approval_label
  emit_answer 6 forge-unreadable "The forge answer for the pull request head could not be parsed after adding the label."
fi
SECOND_HEAD=$(jq -r '.headSha' "$GH_TRY_FILE")
if [ "$SECOND_HEAD" != "$LIVE_HEAD" ]; then
  CURRENT_HEAD="$SECOND_HEAD"
  remove_approval_label
  emit_answer 5 changed "The pull request head moved after the approval label was added." false true false
fi

# The approval is final: the label is on the pull request and the head did not
# move. Ignore stop signals from this point so the answer, the exit code and the
# label always agree.
trap '' TERM INT HUP
LABEL_MAYBE_ADDED=0
EXTRA=$(jq -nc --arg ticket "$KEY" --arg repo "$REPO_GH" --argjson pr "$PR" \
  --arg head "$LIVE_HEAD" --arg diff "$DIFF_SHA" \
  '{ticket:$ticket,repository:$repo,pullRequest:$pr,head:$head,diffSha:$diff}')
log "$KEY" owner-approve "approved pull request $PR at $LIVE_HEAD diff $DIFF_SHA" "$EXTRA" || true
emit_answer 0 approved "The approval label was added to the pull request." true false false
