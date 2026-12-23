#!/bin/bash
# post-merge-check.sh [--dry]   Deterministic, read-mostly conflict lister for one repository. It checks the open
# pull requests of the repository selected by FACTORY_PROJECT (or the only repository in the policy): open
# factory/<team>-<N> branches for the configured team from this repository (a fork with such a branch name is not a
# factory branch), and when
# watch.enabled is true, pull requests carrying the watch label. Drafts and unpushable forks (a fork the factory cannot
# push to) are skipped before listing or recording state. A conflicted pull request that is not skipped prints exactly
# one line `conflict <slug> <PR> <head> <base tip>` on stdout (the base tip is read from the pull request's own base
# branch, never from the pull request object), and its listing is recorded in the DEV-512 state file (watch_state_file).
# A pull request whose lastConflict head and base tip both match the current values is left out until either changes,
# and one whose pr-<N> lock is held is skipped and not recorded. A mergeable state of unknown is retried three times
# briefly and then records nothing, so the next run looks again; a failed re-read is a read failure. A watch-labelled,
# open, non-draft, conflicted fork the factory cannot push to gets one comment, prevented from repeating by a hidden
# marker in a comment from the factory account as well as the state file; the pr-<N> lock is acquired around the fork
# state check, marker check, comment and state update, released on every path including exit and signals, and never
# released when another owner holds it; --dry takes no lock and writes and posts nothing. The script never pushes and
# never updates a branch.
# Exit codes: 0 when at least one conflict line was printed, 1 when there was nothing to do, 2 when a read failed
# (everything already found is still printed first).
. "$(dirname "$0")/lib.sh"

DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry) DRY=1;;
    *) echo "usage: post-merge-check.sh [--dry]" >&2; exit 2;;
  esac
done
watch_log() {
  [ "$DRY" = 1 ] || log "" watch "$@"
}

FORK_MARKER='<!-- factory-post-merge-check: fork-conflict -->'
ERRFILE=$(mktemp "${TMPDIR:-/tmp}/post-merge-check.XXXXXX") || ERRFILE=""
LOCK_OWNER="post-merge-check-$$"
LOCKED_NAME=""
release_pr_lock() {
  if [ -n "$LOCKED_NAME" ]; then
    "$SF/bin/lock.sh" release "$LOCKED_NAME" "$LOCK_OWNER" >/dev/null 2>&1 || true
    LOCKED_NAME=""
  fi
}
acquire_pr_lock() { # PR
  local name="pr-$1"
  LOCKED_NAME="$name"
  if "$SF/bin/lock.sh" acquire "$name" "$LOCK_OWNER" >/dev/null 2>&1; then
    return 0
  fi
  LOCKED_NAME=""
  return 1
}
cleanup() {
  release_pr_lock
  [ -z "$ERRFILE" ] || rm -f "$ERRFILE"
}
trap cleanup EXIT
trap 'release_pr_lock; exit 130' INT
trap 'release_pr_lock; exit 143' TERM
trap 'release_pr_lock; exit 129' HUP
err_reason() {
  [ -n "$ERRFILE" ] && [ -s "$ERRFILE" ] || { printf '%s' "unknown error"; return 0; }
  head -c 300 "$ERRFILE" | tr '\n' ' '
}

# state_update PR JQ_FILTER [JQ_ARGS...]: merge one update into the watch state file for PR, preserving unknown
# keys, and replace it atomically with a temp file in the same directory. Creates the directory only on a write.
state_update() {
  local pr=$1 filter=$2; shift 2
  local f dir cur tmp
  f=$(watch_state_file "$pr") || return 1
  dir=$(dirname "$f")
  mkdir -p "$dir" || return 1
  cur=""
  if [ -f "$f" ]; then
    cur=$(jq -c 'if type == "object" then . else {} end' "$f" 2>/dev/null) || cur=""
  fi
  [ -n "$cur" ] || cur='{}'
  tmp=$(mktemp "$dir/.pr-$pr.XXXXXX") || return 1
  if printf '%s' "$cur" | jq -c "$@" "$filter" > "$tmp" 2>/dev/null && [ -s "$tmp" ] && mv -f "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}
record_listing() { # PR HEAD BASE_TIP
  state_update "$1" '. + {pr: $pr, lastConflict: ((.lastConflict // {}) + {head: $h, baseTip: $b, at: $at})}' \
    --argjson pr "$1" --arg h "$2" --arg b "$3" --arg at "$(date -u +%FT%TZ)"
}
record_fork_marker() { # PR
  state_update "$1" '. + {pr: $pr, forkCommentAt: $at}' \
    --argjson pr "$1" --arg at "$(date -u +%FT%TZ)"
}
record_fork_posted() { # PR HEAD
  state_update "$1" '. + {pr: $pr, forkCommentAt: $at, forkCommentHead: $h}' \
    --argjson pr "$1" --arg at "$(date -u +%FT%TZ)" --arg h "$2"
}

LIST_FIELDS="number,headBranch,baseBranch,headSha,labels,mergeable,isDraft"
: > "${ERRFILE:-/dev/null}"
if [ "$FORGE" = gitlab ]; then
  # GitLab's --limit is a page cap, not a total result cap, so it is omitted there.
  RAW=$(retry cr_list "$REPO_GH" "$LIST_FIELDS" --state open 2>"${ERRFILE:-/dev/null}"); LIST_RC=$?
else
  RAW=$(retry cr_list "$REPO_GH" "$LIST_FIELDS" --state open --limit 100 2>"${ERRFILE:-/dev/null}"); LIST_RC=$?
fi
if [ "$LIST_RC" -ne 0 ]; then
  REASON=$(err_reason)
  echo "error: could not list open pull requests for $REPO_GH: $REASON" >&2
  watch_log "could not list open pull requests for $REPO_GH: $REASON"
  exit 2
fi
if ! printf '%s' "$RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
  REASON="pull request list for $REPO_GH is not an array"
  echo "error: $REASON" >&2
  watch_log "$REASON"
  exit 2
fi
COUNT=$(printf '%s' "$RAW" | jq 'length')
if [ "$FORGE" != gitlab ] && [ "$COUNT" -ge 100 ]; then
  echo "note: the pull request list for $REPO_GH reached the 100 cap, it may be incomplete"
  watch_log "pull request list for $REPO_GH reached the 100 cap, may be incomplete"
fi

WATCH_ON=0
if watch_enabled; then WATCH_ON=1; fi
WATCH_LABEL=$(watch_label)
RESULTS=0
FAILED=0
WHOAMI_TRIED=0
WHOAMI_FAILED=0
FACTORY_LOGIN=""
TIP_KEYS=()
TIP_VALS=()
i=0
while [ "$i" -lt "$COUNT" ]; do
  ROW=$(printf '%s' "$RAW" | jq -c --argjson i "$i" '.[$i]')
  i=$((i+1))
  PR=$(printf '%s' "$ROW" | jq -r '.number // empty')
  [[ "$PR" =~ ^[0-9]+$ ]] || continue
  BR=$(printf '%s' "$ROW" | jq -r '.headBranch // empty')
  BASE=$(printf '%s' "$ROW" | jq -r '.baseBranch // empty')
  HEAD=$(printf '%s' "$ROW" | jq -r '.headSha // empty')
  MERGEABLE=$(printf '%s' "$ROW" | jq -r '.mergeable // empty')
  DRAFT=$(printf '%s' "$ROW" | jq -r '.isDraft // false')
  IS_FACTORY_SHAPE=0
  if [ -n "$TEAM" ]; then
    case "$BR" in
      factory/*)
        K=${BR#factory/}
        case "$K" in
          "$TEAM"-[0-9]*)
            KN=${K#"$TEAM"-}
            [[ "$KN" =~ ^[0-9]+$ ]] && IS_FACTORY_SHAPE=1;;
        esac;;
    esac
  fi
  LABELLED=0
  if printf '%s' "$ROW" | jq -e --arg l "$WATCH_LABEL" 'any((.labels // [])[]?; . == $l)' >/dev/null 2>&1; then
    LABELLED=1
  fi
  if [ "$IS_FACTORY_SHAPE" = 0 ]; then
    [ "$WATCH_ON" = 1 ] && [ "$LABELLED" = 1 ] || continue
  fi
  if [ "$DRAFT" = true ]; then
    echo "skip: PR $PR is a draft"
    continue
  fi
  case "$MERGEABLE" in
    conflict) ;;
    unknown)
      tries=0
      while [ "$tries" -lt 3 ] && [ "$MERGEABLE" = unknown ]; do
        tries=$((tries+1))
        [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 1
        : > "${ERRFILE:-/dev/null}"
        REREAD=$(cr_view "$REPO_GH" "$PR" mergeable 2>"${ERRFILE:-/dev/null}"); RE_RC=$?
        if [ "$RE_RC" -ne 0 ] || ! printf '%s' "$REREAD" | jq -e 'type=="object"' >/dev/null 2>&1; then
          REASON=$(err_reason)
          echo "error: could not read the merge state for PR $PR: $REASON" >&2
          watch_log "could not read the merge state for PR $PR: $REASON"
          FAILED=1
          MERGEABLE=read_failed
          break
        fi
        NEXT=$(printf '%s' "$REREAD" | jq -r '.mergeable // empty' 2>/dev/null) || NEXT=""
        [ -n "$NEXT" ] || NEXT=unknown
        MERGEABLE=$NEXT
      done
      if [ "$MERGEABLE" = unknown ]; then
        continue
      fi
      if [ "$MERGEABLE" != conflict ]; then
        [ "$MERGEABLE" = read_failed ] || echo "skip: PR $PR is not conflicted (mergeable $MERGEABLE)"
        continue
      fi
      ;;
    *)
      echo "skip: PR $PR is not conflicted (mergeable ${MERGEABLE:-unknown})"
      continue;;
  esac
  if "$SF/bin/lock.sh" show "pr-$PR" >/dev/null 2>&1; then
    echo "skip: PR $PR lock pr-$PR is held"
    continue
  fi
  # Read the fork fields only for conflicted candidates, after the mergeable check, so a clean pull request never
  # fails on a fork-field read.
  : > "${ERRFILE:-/dev/null}"
  FORK_VIEW=$(cr_view "$REPO_GH" "$PR" isFork,canPush 2>"${ERRFILE:-/dev/null}"); FV_RC=$?
  if [ "$FV_RC" -ne 0 ] || ! printf '%s' "$FORK_VIEW" | jq -e 'type=="object"' >/dev/null 2>&1; then
    REASON=$(err_reason)
    echo "error: could not read fork fields for PR $PR: $REASON" >&2
    watch_log "could not read fork fields for PR $PR: $REASON"
    FAILED=1
    continue
  fi
  IS_FORK=$(printf '%s' "$FORK_VIEW" | jq -r '.isFork // false' 2>/dev/null) || IS_FORK=false
  CAN_PUSH=$(printf '%s' "$FORK_VIEW" | jq -r '.canPush // false' 2>/dev/null) || CAN_PUSH=false
  # A fork with a factory-shaped branch name is not a factory pull request; it only counts when watch-labelled and
  # watching is enabled.
  IS_FACTORY=0
  if [ "$IS_FACTORY_SHAPE" = 1 ] && [ "$IS_FORK" != true ]; then
    IS_FACTORY=1
  fi
  if [ "$IS_FACTORY" = 0 ]; then
    if [ "$WATCH_ON" != 1 ] || [ "$LABELLED" != 1 ]; then
      continue
    fi
  fi
  if [ "$IS_FORK" = true ] && [ "$CAN_PUSH" != true ]; then
    echo "skip: PR $PR is a fork the factory cannot push to"
    # A labelled, open, non-draft, conflicted fork the factory cannot push to gets one comment, even though the pull
    # request itself is skipped from listing and from conflict state.
    if [ "$DRY" = 0 ] && [ "$LABELLED" = 1 ]; then
      if ! acquire_pr_lock "$PR"; then
        echo "skip: PR $PR lock pr-$PR is held"
        continue
      fi
      # Read state and comments only after the lock is held, so concurrent runs cannot both find no marker and post.
      SFILE=$(watch_state_file "$PR")
      EXISTING_COMMENT_AT=""
      if [ -f "$SFILE" ]; then
        EXISTING_COMMENT_AT=$(jq -r '.forkCommentAt // empty' "$SFILE" 2>/dev/null) || EXISTING_COMMENT_AT=""
      fi
      if [ -z "$EXISTING_COMMENT_AT" ]; then
        : > "${ERRFILE:-/dev/null}"
        COMMENTS=$(retry cr_list_comments "$REPO_GH" "$PR" 2>"${ERRFILE:-/dev/null}"); CM_RC=$?
        if [ "$CM_RC" -ne 0 ] || ! printf '%s' "$COMMENTS" | jq -e 'type=="array"' >/dev/null 2>&1; then
          REASON=$(err_reason)
          echo "error: could not read comments for PR $PR: $REASON" >&2
          watch_log "could not read comments for PR $PR: $REASON"
          FAILED=1
        else
          if [ "$WHOAMI_TRIED" = 0 ]; then
            WHOAMI_TRIED=1
            : > "${ERRFILE:-/dev/null}"
            FACTORY_LOGIN=$(cr_whoami "$REPO_GH" 2>"${ERRFILE:-/dev/null}") || FACTORY_LOGIN=""
            if [ -z "$FACTORY_LOGIN" ]; then
              REASON=$(err_reason)
              echo "error: could not read the factory account login for PR $PR: $REASON" >&2
              watch_log "could not read the factory account login for PR $PR: $REASON"
              WHOAMI_FAILED=1
            fi
          fi
          if [ "$WHOAMI_FAILED" = 1 ]; then
            FAILED=1
          elif printf '%s' "$COMMENTS" | jq -e --arg m "$FORK_MARKER" --arg me "$FACTORY_LOGIN" \
            'any(.[]; ((.author // "") == $me) and ((.body // "") | (type == "string" and contains($m))))' >/dev/null 2>&1; then
            if ! record_fork_marker "$PR"; then
              echo "warning: could not record the fork comment marker for PR $PR" >&2
              watch_log "could not record the fork comment marker for PR $PR"
            fi
          else
            BODY="This pull request conflicts with its base branch \`$BASE\`, and the factory cannot push to this fork. Please update the branch with the base branch.
${FORK_MARKER}
Authored by AI"
            : > "${ERRFILE:-/dev/null}"
            if cr_comment "$REPO_GH" "$PR" --body "$BODY" >/dev/null 2>"${ERRFILE:-/dev/null}"; then
              watch_log "commented on fork PR $PR (base branch $BASE)"
              if ! record_fork_posted "$PR" "$HEAD"; then
                echo "warning: could not record the fork comment for PR $PR" >&2
                watch_log "could not record the fork comment for PR $PR"
              fi
            else
              REASON=$(err_reason)
              watch_log "failed to comment on fork PR $PR: $REASON"
              echo "warning: could not comment on fork PR $PR, will retry on a later run" >&2
            fi
          fi
        fi
      fi
      release_pr_lock
    fi
    continue
  fi
  SFILE=$(watch_state_file "$PR")
  TIP=""
  CACHED=0
  idx=0
  while [ "$idx" -lt "${#TIP_KEYS[@]}" ]; do
    if [ "${TIP_KEYS[$idx]}" = "$BASE" ]; then
      TIP="${TIP_VALS[$idx]}"
      CACHED=1
      break
    fi
    idx=$((idx+1))
  done
  if [ "$CACHED" = 0 ]; then
    : > "${ERRFILE:-/dev/null}"
    TIP_OUT=$(retry cr_branch_tip "$REPO_GH" "$BASE" 2>"${ERRFILE:-/dev/null}"); TIP_RC=$?
    if [ "$TIP_RC" -ne 0 ] || [ -z "$TIP_OUT" ]; then
      TIP=""
      REASON=$(err_reason)
      echo "error: could not read the $BASE branch tip for PR $PR: $REASON" >&2
      watch_log "could not read the $BASE branch tip for PR $PR: $REASON"
      FAILED=1
    else
      TIP="$TIP_OUT"
    fi
    TIP_KEYS+=("$BASE")
    TIP_VALS+=("$TIP")
  fi
  if [ -z "$TIP" ]; then
    FAILED=1
    continue
  fi
  LAST_HEAD=""; LAST_BASE=""
  if [ -f "$SFILE" ]; then
    LAST_HEAD=$(jq -r '.lastConflict.head // empty' "$SFILE" 2>/dev/null) || LAST_HEAD=""
    LAST_BASE=$(jq -r '.lastConflict.baseTip // empty' "$SFILE" 2>/dev/null) || LAST_BASE=""
  fi
  UNCHANGED=0
  if [ -n "$HEAD" ] && [ -n "$TIP" ] && [ "$LAST_HEAD" = "$HEAD" ] && [ "$LAST_BASE" = "$TIP" ]; then
    UNCHANGED=1
  fi
  if [ "$UNCHANGED" = 1 ]; then
    echo "skip: PR $PR conflict unchanged"
  else
    echo "conflict $PROJECT_SLUG $PR $HEAD $TIP"
    RESULTS=$((RESULTS+1))
    watch_log "listed conflict for PR $PR ($PROJECT_SLUG): head $HEAD base tip $TIP"
    if [ "$DRY" = 0 ]; then
      if ! record_listing "$PR" "$HEAD" "$TIP"; then
        echo "warning: could not record the conflict for PR $PR in $SFILE" >&2
        watch_log "could not record the conflict for PR $PR in $SFILE"
      fi
    fi
  fi
done

if [ "$FAILED" = 1 ]; then exit 2; fi
if [ "$RESULTS" -gt 0 ]; then exit 0; fi
exit 1
