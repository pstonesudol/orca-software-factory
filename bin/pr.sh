#!/bin/bash
# pr.sh ISSUE "conventional title (KEY)" bodyfile [--draft|--ready]
#   Push branch factory/KEY and open the PR. --draft opens a GitHub draft pull request after the developer
#   finishes (only when repositories.<project>.draftDuringQa is on), sets draftOpen true and stage qa; --ready
#   applies the final title and body, marks the draft ready and hands the claim to review after QA passes.
# Exit 0 PR opened; exit 2 refused because the branch conflicts with the base, because --draft or --ready is used
# with draftDuringQa off or on GitLab, because --ready differs from the draft head, or because a --draft run found an
# existing open pull request that is not a draft (on every refusal nothing was pushed and the existing pull request and
# claim were left unchanged); exit 5 the per-ticket claim lock is busy (nothing was pushed or opened, retry next sweep); exit 7 a
# start may already be in progress for this claim (its startInProgress mark is live or could not be read against Orca),
# so nothing is touched here either; retry on the next sweep once that start resolves. Other nonzero = failure.
. "$(dirname "$0")/lib.sh"
K=$1; T=$2; B=$3; MODE=${4:-}
case "$MODE" in
  ""|--draft|--ready) ;;
  *) echo "pr.sh: unknown option: $MODE" >&2; exit 2;;
esac
if [ "$MODE" = --draft ] && ! draft_during_qa; then
  echo "refusing to open a draft pull request for $K: repositories.<project>.draftDuringQa is off or the forge is not GitHub; nothing was pushed or opened" >&2
  log "$K" pr "refused draft open: draftDuringQa is off or the forge is not GitHub"
  exit 2
fi
if [ "$MODE" = --ready ] && ! draft_during_qa; then
  echo "refusing to mark $K ready: repositories.<project>.draftDuringQa is off or the forge is not GitHub; nothing was changed" >&2
  log "$K" pr "refused ready: draftDuringQa is off or the forge is not GitHub"
  exit 2
fi
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; exit 5
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
# bin/remediate.sh can start a fix worker for this claim without moving it off its own stage first (its blocker
# scan runs for any open pull request regardless of claim stage), and a manual or Factory Lead retry of bin/run.sh
# can land on this same claim between its own probe and this process actually acquiring the claim lock above; the
# set-stage call below drops a startInProgress mark unconditionally, the same release-without-a-probe gap
# bin/merge.sh and bin/review-stage.sh start already guard against, so probe it first, before anything else.
start_mark_guard "$K" pr || exit 7
trap - EXIT
NF=""; SHOT_TMP=""; SHOT_ERR=""; CREATE_ERR=""; LIST_ERR=""
cleanup() {
  [ -n "$NF" ] && rm -f "$NF"
  [ -n "$SHOT_TMP" ] && rm -f "$SHOT_TMP"
  [ -n "$SHOT_ERR" ] && rm -f "$SHOT_ERR"
  [ -n "$CREATE_ERR" ] && rm -f "$CREATE_ERR"
  [ -n "$LIST_ERR" ] && rm -f "$LIST_ERR"
  "$SF/bin/claimctl.sh" unlock "$K"
  return 0
}
trap cleanup EXIT
claim_set_field_or_fail() { # NAME VALUE
  local name=$1 value=$2
  if ! "$SF/bin/claimctl.sh" set-field "$K" "$name" "$value"; then
    echo "could not record $name $value on claim $K" >&2
    log "$K" pr "could not record $name on claim $K"
    exit 1
  fi
}
claim_set_stage_or_fail() { # STAGE
  local stage=$1
  if ! "$SF/bin/claimctl.sh" set-stage "$K" "$stage"; then
    echo "could not set stage $stage on claim $K" >&2
    log "$K" pr "could not set stage $stage on claim $K"
    exit 1
  fi
}
# Before a --draft push, look at the open pull requests for the branch: pushing to a branch whose open
# pull request is already ready would publish untested commits to it, so refuse before the push when the
# single usable existing pull request is not a draft, and fail closed when the lookup or draft status
# cannot be read. Returns 0 when there is no open pull request or the one open pull request is a draft,
# 2 when it is not a draft, and 1 when nothing could be determined or the match is unusable.
draft_push_gate() {
  local list rc err reason gate num url drc
  err="$TMP/pr-pregate-$$.err"
  list=$(cr_list "$REPO_GH" "number,url,baseBranch,isFork" --head "factory/$K" --state open --limit 2 2>"$err"); rc=$?
  if [ "$rc" -ne 0 ]; then
    reason=$(tr '\n' ' ' < "$err" 2>/dev/null | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    rm -f "$err"
    [ -n "$reason" ] || reason="cr_list failed with exit code $rc"
    echo "refusing to push factory/$K for $K: could not look up an existing open pull request for the branch: $reason; nothing was pushed" >&2
    log "$K" pr "refused draft push: open PR lookup failed: $reason"
    return 1
  fi
  rm -f "$err"
  gate=$(printf '%s\n' "$list" | jq -r --arg base "$BASE_BRANCH" '
    if type != "array" then "unusable entry"
    elif length == 0 then "none"
    elif length > 1 then "several open pull requests match the branch"
    else .[0] as $p |
      if ($p | type) != "object" then "unusable entry"
      elif ($p.baseBranch // null) != $base then "wrong base branch (\($p.baseBranch // "unknown"))"
      elif $p.isFork == true then "a fork pull request"
      elif $p.isFork != false then "unusable entry"
      elif (($p.url | type) != "string") or (($p.url | length) == 0) then "unusable entry"
      elif (($p.number | type) != "number") or (($p.number | floor) != $p.number) then "unusable entry"
      else "ok~\($p.number)~\($p.url)"
      end
    end' 2>/dev/null) || gate="unusable entry"
  case "$gate" in
    none) return 0;;
    ok~*~*)
      IFS='~' read -r _ num url <<< "$gate"
      is_draft "$REPO_GH" "$num"; drc=$?
      case "$drc" in
        0) return 0;;
        1)
          echo "refusing to reuse existing pull request $url for $K: it is not a draft; nothing was pushed and the pull request and claim were left unchanged" >&2
          log "$K" pr "refused draft open: existing PR $url is not a draft; nothing was pushed"
          return 2;;
        *)
          echo "cannot tell whether existing pull request $url is a draft for $K; nothing was pushed and the pull request and claim were left unchanged" >&2
          log "$K" pr "could not read draft status of existing PR $num; nothing was pushed"
          return 1;;
      esac;;
    *)
      echo "refusing to push factory/$K for $K: the open pull request lookup for the branch was not usable: $gate; nothing was pushed" >&2
      log "$K" pr "refused draft push: open PR lookup not usable: $gate"
      return 1;;
  esac
}
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree" >&2; exit 1; }
ST=$(merge_state_local "$W" "$BASE_BRANCH")
case "$ST" in
  conflict) REMEDY="refusing to open the PR for $K: factory/$K conflicts with origin/$BASE_BRANCH (state: conflict). Nothing was pushed. Run the conflict step first (bin/run.sh $K fix <model>, the pr-maintenance stage, which merges or rebases origin/$BASE_BRANCH and resolves the conflict), then run bin/pr.sh again.";;
  behind) REMEDY="factory/$K is behind origin/$BASE_BRANCH (state: behind) but merges cleanly; opening the PR anyway. The branch is updated from the base once, at merge time.";;
  unknown) REMEDY="mergeability of factory/$K against origin/$BASE_BRANCH could not be read (state: unknown); opening the PR anyway.";;
  *) REMEDY="";;
esac
refuse_if_unmergeable "$K" "$ST" "open the PR" "$REMEDY"
STATE=$("$SF/bin/claimctl.sh" show "$K") || { echo "cannot read claim $K" >&2; exit 1; }
if [ "$MODE" != --draft ]; then
  SKIP_POLICY_TEXT=$(skip_reason_text policy)
  SKIP_DOCS_TEXT=$(skip_reason_text docs-only)
  SKIP_LINE=$(printf '%s' "$STATE" | jq -r --arg pt "$SKIP_POLICY_TEXT" --arg dt "$SKIP_DOCS_TEXT" '
    ["triage","architect","spec","dev","qa","review","fix"] as $order
    | (.skipped // []) as $sk
    | (.skipReasons // {}) as $rs
    | ($sk | map(. as $s | { name: $s, i: (($order | index($s)) // 999),
        token: (if ($rs[$s] // "policy") == "docs-only" then "docs-only" else "policy" end) })
      | sort_by(.i)) as $items
    | if ($items | length) == 0 then empty
      elif ($items | map(.token) | unique | length) == 1 then
        "Skipped stages: " + ($items | map(.name) | join(", ")) + " (" +
        (if $items[0].token == "docs-only" then $dt else $pt end) + ")."
      else
        "Skipped stages: " + ($items | map(.name + " (" +
          (if .token == "docs-only" then $dt else $pt end) + ")") | join(", ")) + "."
      end') || { echo "cannot parse claim $K" >&2; exit 1; }
  if [ -n "$SKIP_LINE" ]; then
    NF=$(mktemp "${TMPDIR:-/tmp}/pr-body.XXXXXX")
    awk -v line="$SKIP_LINE" '
      { lines[NR]=$0 }
      $0 ~ /Authored by AI/ { last=NR }
      END {
        if (last == 0) last = NR + 1
        for (i=1; i<=NR; i++) {
          if (i == last) print line
          print lines[i]
        }
        if (last == NR + 1) print line
      }' "$B" > "$NF"
    B="$NF"
  fi
  SHOT_BLOCK=""
  SHOTS_POLICY=$(repo_value '.prScreenshots // $policy.prScreenshots // "off"' 2>/dev/null) || SHOTS_POLICY=off
  case "$SHOTS_POLICY" in off|ui-only|always) ;; *) SHOTS_POLICY=off;; esac
  if [ "$SHOTS_POLICY" != off ]; then
    MANIFEST="$TMP/$K-shots.json"
    if [ "$FORGE" = gitlab ]; then
      log "$K" pr "screenshots skipped on gitlab"
    elif [ -f "$MANIFEST" ]; then
      RUN_SHOTS=0
      case "$SHOTS_POLICY" in
        always) RUN_SHOTS=1;;
        ui-only) if jq -e '.targets | type=="array" and length>0' "$MANIFEST" >/dev/null 2>&1; then RUN_SHOTS=1; fi;;
      esac
      if [ "$RUN_SHOTS" = 1 ]; then
        SHOT_ERR=$(mktemp "${TMPDIR:-/tmp}/pr-shots-err.XXXXXX")
        SHOT_RC=0
        SHOT_OUT=$("$SF/bin/pr-shots.sh" "$K" "$MANIFEST" --reuse 2>"$SHOT_ERR") || SHOT_RC=$?
        if [ "$SHOT_RC" = 0 ]; then
          if [ -n "$SHOT_OUT" ]; then
            SHOT_BLOCK=$(printf '## Screenshots\n%s' "$SHOT_OUT")
          fi
        else
          REASON=$(head -n 1 "$SHOT_ERR" 2>/dev/null | tr '\r\n' '  ' | sed -E \
            -e 's/[`<>@]//g' -e 's/[][]//g' \
            -e 's/[[:space:]]{1,}/ /g' \
            -e 's/^ //' -e 's/ $//' \
            -e 's#file:///[^[:space:]]+#a local file#g' \
            -e "s#(['\"])/[^'\"]*#\1a local path#g" \
            -e 's#(^|[[:space:]():=,])/[^[:space:]]+#\1a local path#g')
          [ -n "$REASON" ] || REASON="exit code $SHOT_RC"
          REASON=${REASON:0:160}
          log "$K" pr "screenshots failed: $REASON"
          if [ "$SHOT_RC" = 3 ] && [ -n "$SHOT_OUT" ]; then
            SHOT_BLOCK=$(printf '## Screenshots\n%s\n\nSome screenshots could not be made (%s).' "$SHOT_OUT" "$REASON")
          else
            SHOT_BLOCK="Screenshots could not be made ($REASON)."
          fi
        fi
      fi
    fi
  fi
  if [ -n "$SHOT_BLOCK" ]; then
    SHOT_TMP=$(mktemp "${TMPDIR:-/tmp}/pr-shots-block.XXXXXX")
    printf '%s\n' "$SHOT_BLOCK" > "$SHOT_TMP"
    NF2=$(mktemp "${TMPDIR:-/tmp}/pr-body.XXXXXX")
    awk -v blockfile="$SHOT_TMP" '
      { lines[NR]=$0 }
      $0 ~ /Authored by AI/ { last=NR }
      END {
        if (last == 0) last = NR + 1
        for (i=1; i<=NR; i++) {
          if (i == last) { while ((getline line < blockfile) > 0) print line }
          print lines[i]
        }
        if (last == NR + 1) { while ((getline line < blockfile) > 0) print line }
      }' "$B" > "$NF2"
    [ -n "$NF" ] && rm -f "$NF"
    B="$NF2"
    NF="$NF2"
  fi
fi
if [ "$MODE" = --ready ]; then
  STATE_FILE="$(claim_dir "$K")/state.json"
  PR_NUM=$(fix_pr_number "$K" "$STATE_FILE" 2>/dev/null || true)
  if ! [[ "$PR_NUM" =~ ^[0-9]+$ ]]; then
    echo "cannot mark $K ready: no pull request number is recorded on the claim or open for factory/$K" >&2
    log "$K" pr "could not mark ready: no pull request number"
    exit 1
  fi
  PR_VIEW=$(cr_view "$REPO_GH" "$PR_NUM" headSha 2>/dev/null) || PR_VIEW=""
  PR_HEAD=$(printf '%s\n' "$PR_VIEW" | jq -r '.headSha // empty' 2>/dev/null) || PR_HEAD=""
  if [ -z "$PR_HEAD" ]; then
    echo "cannot mark $K ready: could not read the head of pull request $PR_NUM" >&2
    log "$K" pr "could not mark ready: could not read the head of PR $PR_NUM"
    exit 1
  fi
  LOCAL_HEAD=$(local_branch_head "$W" "factory/$K" 2>/dev/null || true)
  [ -n "$LOCAL_HEAD" ] || LOCAL_HEAD=$(git -C "$W" rev-parse --verify -q HEAD 2>/dev/null || true)
  if [ -z "$LOCAL_HEAD" ]; then
    echo "cannot mark $K ready: could not read the local head of factory/$K" >&2
    log "$K" pr "could not mark ready: could not read the local head of factory/$K"
    exit 1
  fi
  if [ "$LOCAL_HEAD" != "$PR_HEAD" ]; then
    echo "refusing to mark PR $PR_NUM ready for $K: local branch factory/$K is $LOCAL_HEAD but the draft head is $PR_HEAD; nothing was updated" >&2
    log "$K" pr "refused ready: local head $LOCAL_HEAD differs from draft head $PR_HEAD"
    exit 2
  fi
  if ! cr_set_title_body "$REPO_GH" "$PR_NUM" "$T" "$B" 2>&1; then
    echo "could not apply the final title and body to PR $PR_NUM for $K" >&2
    log "$K" pr "could not mark ready: could not apply the final title and body to PR $PR_NUM"
    exit 1
  fi
  if ! cr_mark_ready "$REPO_GH" "$PR_NUM" 2>&1; then
    echo "could not mark PR $PR_NUM ready for $K" >&2
    log "$K" pr "could not mark ready: cr_mark_ready failed for PR $PR_NUM"
    exit 1
  fi
  URL=$(change_request_url "$PR_NUM" 2>/dev/null || true)
  claim_set_field_or_fail draftOpen false
  claim_set_stage_or_fail review
  echo "$URL"
  log "$K" pr "PR ready $URL: applied the final title and body, marked ready and handed the claim to review"
  exit 0
fi
if [ "$MODE" = --draft ]; then
  draft_push_gate; GATE_RC=$?
  case "$GATE_RC" in
    0) ;;
    2) exit 2;;
    *) exit 1;;
  esac
fi
PUSH_OUT=$(git -C "$W" push -u origin "factory/$K" 2>&1); PUSH_RC=$?
[ -n "$PUSH_OUT" ] && printf '%s\n' "$PUSH_OUT" | tail -n 1
if [ "$PUSH_RC" -ne 0 ]; then
  PUSH_REASON=$(printf '%s\n' "$PUSH_OUT" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-300)
  echo "could not push factory/$K for $K${PUSH_REASON:+: $PUSH_REASON}" >&2
  log "$K" pr "could not push factory/$K: ${PUSH_REASON:-git push failed}"
  exit 1
fi
CREATE_ERR="$TMP/pr-create-$$.err"
CREATE_RC=0
if [ "$MODE" = --draft ]; then
  CREATE_OUT=$(cr_create "$REPO_GH" "$BASE_BRANCH" "factory/$K" "$T" "$B" --draft 2>"$CREATE_ERR") || CREATE_RC=$?
else
  CREATE_OUT=$(cr_create "$REPO_GH" "$BASE_BRANCH" "factory/$K" "$T" "$B" 2>"$CREATE_ERR") || CREATE_RC=$?
fi
if [ "$CREATE_RC" -ne 0 ]; then
  # A create can fail because an open PR already exists for the branch (for example after a crash between create
  # and set-stage, or a repeated --draft after QA failed and the developer pushed again). Recover only when the
  # branch has exactly one open PR on the configured base branch from this repository, never a fork or an ambiguous match.
  EXISTING_URL=""; EXISTING_NUM=""; REJECT_REASON=""; LOOKUP_FAIL=""
  LIST_ERR="$TMP/pr-list-$$.err"
  LIST_RC=0
  LIST_OUT=$(cr_list "$REPO_GH" "number,url,baseBranch,isFork" --head "factory/$K" --state open --limit 2 2>"$LIST_ERR") || LIST_RC=$?
  if [ "$LIST_RC" -ne 0 ]; then
    LOOKUP_FAIL=$(tr '\n' ' ' < "$LIST_ERR" 2>/dev/null | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    [ -n "$LOOKUP_FAIL" ] || LOOKUP_FAIL="cr_list failed with exit code $LIST_RC"
  else
    GATE=$(printf '%s\n' "$LIST_OUT" | jq -r --arg base "$BASE_BRANCH" '
      if type != "array" then "unusable entry"
      elif length == 0 then "no open pull request matches the branch"
      elif length > 1 then "several open pull requests match the branch"
      else .[0] as $p |
        if ($p | type) != "object" then "unusable entry"
        elif ($p.baseBranch // null) != $base then "wrong base branch (\($p.baseBranch // "unknown"))"
        elif $p.isFork == true then "a fork pull request"
        elif $p.isFork != false then "unusable entry"
        elif (($p.url | type) != "string") or (($p.url | length) == 0) then "unusable entry"
        elif (($p.number | type) != "number") or (($p.number | floor) != $p.number) then "unusable entry"
        else "ok~\($p.number)~\($p.url)"
        end
      end' 2>/dev/null) || GATE="unusable entry"
    case "$GATE" in
      ok~*~*)
        IFS='~' read -r GATE_STATUS EXISTING_NUM EXISTING_URL <<< "$GATE"
        [ "$GATE_STATUS" = ok ] || { EXISTING_URL=""; REJECT_REASON="unusable entry"; }
        ;;
      *) REJECT_REASON=${GATE:-unusable entry};;
    esac
  fi
  if [ -n "$EXISTING_URL" ]; then
    if [ "$MODE" = --draft ]; then
      is_draft "$REPO_GH" "$EXISTING_NUM"; DRAFT_RC=$?
      case "$DRAFT_RC" in
        0) ;;
        1)
          echo "refusing to reuse existing pull request $EXISTING_URL for $K: it is not a draft; the pull request and claim were left unchanged" >&2
          log "$K" pr "refused draft open: existing PR $EXISTING_URL is not a draft"
          exit 2;;
        *)
          echo "cannot tell whether existing pull request $EXISTING_URL is a draft for $K; the pull request and claim were left unchanged" >&2
          log "$K" pr "could not read draft status of existing PR $EXISTING_NUM"
          exit 1;;
      esac
    fi
    URL=$EXISTING_URL
    if EDIT_OUT=$(cr_set_title_body "$REPO_GH" "$EXISTING_NUM" "$T" "$B" 2>&1); then
      log "$K" pr "recovered PR $URL: applied the new title and body"
    else
      EDIT_RC=$?
      EDIT_REASON=$(printf '%s\n' "$EDIT_OUT" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
      [ -n "$EDIT_REASON" ] || EDIT_REASON="exit code $EDIT_RC"
      echo "recovered PR $URL: could not apply the new title and body: $EDIT_REASON" >&2
      log "$K" pr "recovered PR $URL: could not apply the new title and body: $EDIT_REASON"
    fi
  else
    REASON=$(tr '\n' ' ' < "$CREATE_ERR" 2>/dev/null | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    DETAIL=""
    if [ "$LIST_RC" -ne 0 ]; then
      DETAIL="; the open pull request lookup also failed: $LOOKUP_FAIL"
    elif [ -n "$REJECT_REASON" ]; then
      DETAIL="; the open pull request was not reused: $REJECT_REASON"
    fi
    echo "could not open PR for $K: ${REASON:-cr_create failed}${DETAIL}" >&2
    exit 1
  fi
else
  URL=$(printf '%s\n' "$CREATE_OUT" | tail -1)
  [ -s "$CREATE_ERR" ] && cat "$CREATE_ERR" >&2
fi
echo "$URL"
# Link the worktree to the GitLab merge request, the same way orca worktree set --pr links it to a GitHub PR (not wired
# in here: no script currently does that for GitHub, so GitHub behaviour is unchanged).
[ "$FORGE" = gitlab ] && orca worktree set --worktree "path:$W" --gitlab-mr "${URL##*/}" --json >/dev/null 2>&1
if [ "$MODE" = --draft ]; then
  PR_NUM=${URL##*/}
  if ! [[ "$PR_NUM" =~ ^[0-9]+$ ]]; then
    echo "could not record the draft pull request number for $K from $URL" >&2
    log "$K" pr "could not record the draft pull request number from $URL"
    exit 1
  fi
  claim_set_field_or_fail prNumber "$PR_NUM"
  claim_set_field_or_fail draftOpen true
  claim_set_field_or_fail draftQaRestarts 0
  claim_set_stage_or_fail qa
  log "$K" pr "draft PR opened $URL"
else
  claim_set_stage_or_fail ci-wait
  log "$K" pr "PR opened $URL"
fi
