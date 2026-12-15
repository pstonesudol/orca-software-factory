#!/bin/bash
# Shared helpers for the Software Factory scripts. Source this file.
SF="$HOME/.orca/software-factory"
POL="${FACTORY_POLICY:-$SF/intake-policy.json}"
# gh and orca run through shims that rewrite em dashes and en dashes in posted text (comments, PRs, tickets, bot messages).
case ":$PATH:" in *":$SF/shim:"*) ;; *) export PATH="$SF/shim:$PATH";; esac
CLAIM_ROOT="$SF/state/claims"
LOCKS="$SF/state/locks"
TMP="$SF/tmp"
mkdir -p "$LOCKS" "$TMP" "$SF/logs"
log() { # log ISSUE STAGE RESULT
  jq -nc --arg t "$(date -u +%FT%TZ)" --arg i "$1" --arg s "$2" --arg r "$3" --arg p "${FACTORY_PROJECT:-}" \
    '{time:$t,project:$p,issue:(if $i=="" then null else $i end),stage:$s,result:$r}' >> "$SF/logs/factory.jsonl"
}
now_epoch() { date -u +%s; }
iso_to_epoch() { date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null; }
# Newest of heartbeatAt, stageStartedAt, updatedAt, startedAt. A stage change is progress
# by itself, and merge.sh writes heartbeatAt while it waits on CI, so count from whichever
# is newer. ISO-8601 UTC timestamps sort chronologically as strings.
progress_since() { jq -r '[.heartbeatAt, .stageStartedAt, .updatedAt, .startedAt] | map(select(. != null)) | sort | last // empty' "$1"; }
policy() { jq -r "$1" "$POL"; }
lock_dir() {
  if [[ "$1" =~ ^pr-[0-9]+$ ]]; then
    printf '%s/pr-%s-%s\n' "$LOCKS" "$PROJECT_SLUG" "${1#pr-}"
  else
    printf '%s/%s\n' "$LOCKS" "$1"
  fi
}

. "$(dirname "${BASH_SOURCE[0]}")/projects.sh" || exit 2
case "${0##*/}" in
  lock.sh) [[ "${2:-}" =~ ^pr-[0-9]+$ ]] || return 0;; # Global locks need no project.
  approvals.sh|recover.sh|watchdog.sh|idea-list.sh) sweep_projects "$@";;
  claimctl.sh) [ "${1:-}" != active ] || sweep_projects "$@";;
esac
if [ -z "${FACTORY_PROJECT:-}" ]; then
  FACTORY_PROJECT=$(jq -r '.repositories | select(length==1) | keys[0]' "$POL")
fi
export FACTORY_PROJECT
if ! REPOSITORY_KEY=$(repository_key) || ! jq -e --arg p "$REPOSITORY_KEY" \
  '.repositories[$p]|type=="object"' "$POL" >/dev/null; then
  echo "Set FACTORY_PROJECT to an eligible Linear project name in the policy" >&2
  exit 2
fi
# Test hooks (never set in production): FACTORY_REPO_GH, FACTORY_CHECKS_RE, FACTORY_ALLOW_NO_CHECKS, DRY_MERGE, FACTORY_POLICY.
REPO_GH="${FACTORY_REPO_GH:-$(repo_value '.github')}"
REPO_NAME=${REPO_GH##*/}
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
CHECKS_RE="${FACTORY_CHECKS_RE:-$(repo_value '.checksRe // empty')}"
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
REQUIRED_COUNT=$(repo_value '.requiredCheckCount // $policy.merge.requiredCheckCount // 2')
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
BASE_BRANCH=$(repo_value '.baseBranch')
CHECKOUT=$(repo_value '.path')
CHECKOUT="${CHECKOUT/#\~/$HOME}"
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
TEAM=$(repo_value '.team // $policy.linear.teams[0]')
PROJECT_SLUG=$(repo_value '.slug // (.github | split("/")[-1] | ascii_downcase)')
[[ "$PROJECT_SLUG" =~ ^[a-z0-9_][a-z0-9_.-]*$ ]] || { echo "Invalid project slug" >&2; exit 2; }
CLAIMS="$CLAIM_ROOT/$PROJECT_SLUG"

# A pre-upgrade claim belongs to its recorded repo, or to the original
# project if it predates the repo field. Never copy or count it twice.
claim_dir() {
  local old="$CLAIM_ROOT/$1" new="$CLAIMS/$1" owner
  if [ ! -d "$new" ] && [ -f "$old/state.json" ]; then
    owner=$(jq -r '.repo // empty' "$old/state.json")
    if [ "$owner" = "$REPO_GH" ] || { [ -z "$owner" ] && [ "$FACTORY_PROJECT" = "$(policy '.linear.projects[0]')" ]; }; then
      printf '%s\n' "$old"; return
    fi
  fi
  printf '%s\n' "$new"
}
# State an issue returns to when a claim is reset or released (first eligible state, Todo).
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
RESET_STATE="$(jq -r '.linear.eligibleStates[0] // "Todo"' "$POL")"
mkdir -p "$CLAIMS" || exit 2
# Retry a command a few times, for transient GitHub or Linear network errors.
retry() { local n=0; until "$@"; do n=$((n+1)); [ $n -ge 4 ] && return 1; sleep 5; done; }
# Print true or false before each idea comment write, including retries after
# a lost response. An incomplete read must never be treated as a missing comment.
idea_comment_present() {
  local issue found
  issue=$(retry orca linear issue "$1" --comments --json) || return 1
  found=$(jq -r --arg body "$2" '
    .result | select((.comments|type=="array" and all(.[]; .body|type=="string")) and
      ((.meta.partial or (.meta.includeErrors // [] | length>0) or
        .meta.sections.comments.hasMore or .meta.sections.comments.capReached)|not))
    | ($body|gsub("[\u2013\u2014]";"-")) as $sent
    | any(.comments[]; .body==$sent or .body==($sent+"\n"))' <<< "$issue") || return 1
  case "$found" in true|false) echo "$found";; *) return 1;; esac
}
worktree_of() { ls -d "$HOME"/orca/workspaces/"$REPO_NAME"/"$(echo "$1" | tr A-Z a-z)"-* 2>/dev/null | head -1; }

# Merge mode for one ticket: policy merge.mode (auto or onApproval, default auto), overridden per ticket by the Linear
# labels merge.approval.ticketLabels.forceApproval (wins on conflict) and .forceAuto. If the labels cannot be read, fail safe to onApproval.
effective_mode() { # KEY
  local labels fa fo
  fa=$(jq -r '.merge.approval.ticketLabels.forceApproval // "merge-approval-required"' "$POL"); fo=$(jq -r '.merge.approval.ticketLabels.forceAuto // "auto-merge-ok"' "$POL")
  local out; out=$(retry orca linear issue "$1" --json 2>/dev/null)
  echo "$out" | jq -e '.result.issue.identifier' >/dev/null 2>&1 || { echo onApproval; return; }   # unreadable: fail safe
  labels=$(echo "$out" | jq -r '[.result.issue.labels[].name]|join(",")')
  case ",$labels," in *",$fa,"*) echo onApproval; return;; esac
  case ",$labels," in *",$fo,"*) echo auto; return;; esac
  repo_value '.mergeMode // $policy.merge.mode // "auto"'
}
ensure_label() { # REPO NAME COLOR DESCRIPTION
  gh label list -R "$1" --limit 200 --json name --jq '.[].name' 2>/dev/null | grep -qx "$2" || gh label create "$2" -R "$1" --color "$3" --description "$4" >/dev/null 2>&1
}
approval_label() { jq -r '.merge.approval.approvedLabel // "merge-approved"' "$POL"; }
awaiting_label() { jq -r '.merge.approval.awaitingLabel // "awaiting-merge-approval"' "$POL"; }
approval_cmd() { jq -r '.merge.approval.command // "/merge"' "$POL"; }

# Single source of the implementation pipeline order. Only triage and spec are skippable;
# architect, dev, qa, review and fix are protected and can never be skipped.
STAGES=(triage architect spec dev qa review fix)
# Effective skip list for the current project: its own stages.skip when present, otherwise
# the global stages.skip, defaulting to none. Any name other than triage or spec is dropped
# and logged, so a hand-edited policy cannot skip a protected stage. Resolve it once per
# script run so repeated calls do not duplicate the ignored-name log lines. skip.sh passes
# its resolved list to the claimctl child so one user command still logs once.
resolve_skip_list() {
  [ "${SF_SKIP_READY:-0}" = 1 ] && return 0
  local raw name
  SF_SKIP_LIST=""
  if jq -e --arg p "$REPOSITORY_KEY" '(.repositories[$p].stages // {})|has("skip")' "$POL" >/dev/null 2>&1; then
    raw=$(jq -r --arg p "$REPOSITORY_KEY" '.repositories[$p].stages.skip[]?' "$POL")
  else
    raw=$(jq -r '.stages.skip[]?' "$POL")
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    case "$name" in
      triage|spec) SF_SKIP_LIST+="$name"$'\n';;
      *) log "" skip "ignored skip name: $name";;
    esac
  done <<< "$raw"
  SF_SKIP_READY=1
}
skip_list() {
  resolve_skip_list
  printf '%s' "$SF_SKIP_LIST"
}
# The first STAGES entry that is not skipped.
first_stage() {
  local stage
  resolve_skip_list
  for stage in "${STAGES[@]}"; do
    grep -qx "$stage" <<< "$SF_SKIP_LIST" || { echo "$stage"; return; }
  done
}
# The STAGES entry after CUR, skipping any name in the effective skip list. Empty after fix.
next_stage() {
  local cur=$1 stage after=0
  resolve_skip_list
  for stage in "${STAGES[@]}"; do
    if [ "$after" = 1 ]; then
      grep -qx "$stage" <<< "$SF_SKIP_LIST" || { echo "$stage"; return; }
    elif [ "$stage" = "$cur" ]; then
      after=1
    fi
  done
}
