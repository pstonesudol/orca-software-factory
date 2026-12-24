#!/bin/bash
# pr.sh ISSUE "conventional title (KEY)" bodyfile   push branch factory/KEY and open the PR
# Exit 0 PR opened; exit 2 refused because the branch is not mergeable (nothing pushed or opened);
# exit 5 the per-ticket claim lock is busy (nothing was pushed or opened, retry next sweep); other nonzero = failure.
. "$(dirname "$0")/lib.sh"
K=$1; T=$2; B=$3
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; exit 5
fi
NF=""; SHOT_TMP=""; SHOT_ERR=""; CREATE_ERR=""
cleanup() {
  [ -n "$NF" ] && rm -f "$NF"
  [ -n "$SHOT_TMP" ] && rm -f "$SHOT_TMP"
  [ -n "$SHOT_ERR" ] && rm -f "$SHOT_ERR"
  [ -n "$CREATE_ERR" ] && rm -f "$CREATE_ERR"
  "$SF/bin/claimctl.sh" unlock "$K"
  return 0
}
trap cleanup EXIT
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree" >&2; exit 1; }
ST=$(merge_state_local "$W" "$BASE_BRANCH")
case "$ST" in
  conflict) REMEDY="refusing to open the PR for $K: factory/$K conflicts with origin/$BASE_BRANCH (state: conflict). Nothing was pushed. Run the conflict step first (bin/run.sh $K fix <model>, the pr-maintenance stage, which merges or rebases origin/$BASE_BRANCH and resolves the conflict), then run bin/pr.sh again.";;
  behind) REMEDY="refusing to open the PR for $K: factory/$K is behind origin/$BASE_BRANCH (state: behind). Nothing was pushed. Update the branch from the base first (git -C $W fetch origin $BASE_BRANCH, then merge or rebase origin/$BASE_BRANCH and keep the local checks green), then run bin/pr.sh again.";;
  unknown) REMEDY="mergeability of factory/$K against origin/$BASE_BRANCH could not be read (state: unknown); opening the PR anyway.";;
  *) REMEDY="";;
esac
refuse_if_unmergeable "$K" "$ST" "open the PR" "$REMEDY"
STATE=$("$SF/bin/claimctl.sh" show "$K") || { echo "cannot read claim $K" >&2; exit 1; }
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
      SHOT_OUT=$("$SF/bin/pr-shots.sh" "$K" "$MANIFEST" 2>"$SHOT_ERR") || SHOT_RC=$?
      if [ "$SHOT_RC" = 0 ]; then
        if [ -n "$SHOT_OUT" ]; then
          SHOT_BLOCK=$(printf '## Screenshots\n%s' "$SHOT_OUT")
        fi
      else
        REASON=$(head -n 1 "$SHOT_ERR" 2>/dev/null | tr '\r\n' '  ' | sed -E \
          -e 's/[[:space:]]{1,}/ /g' \
          -e 's/^ //' -e 's/ $//' \
          -e 's#file:///[^[:space:]]+#a local file#g' \
          -e "s#(['\"])/[^'\"]*#\1a local path#g" \
          -e 's#(^|[[:space:]():=])/[^[:space:]]+#\1a local path#g')
        [ -n "$REASON" ] || REASON="exit code $SHOT_RC"
        REASON=${REASON:0:160}
        SHOT_BLOCK="Screenshots could not be made ($REASON); see the branch link."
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
git -C "$W" push -u origin "factory/$K" 2>&1 | tail -1
CREATE_ERR="$TMP/pr-create-$$.err"
CREATE_RC=0
CREATE_OUT=$(cr_create "$REPO_GH" "$BASE_BRANCH" "factory/$K" "$T" "$B" 2>"$CREATE_ERR") || CREATE_RC=$?
if [ "$CREATE_RC" -ne 0 ]; then
  # A create can fail because an open PR already exists for the branch (for example after a crash between create
  # and set-stage). Recover only when the branch has exactly one open PR.
  EXISTING_URL=""
  if EXISTING_OUT=$(cr_list "$REPO_GH" "url" --head "factory/$K" --state open --limit 2 2>/dev/null); then
    EXISTING_URL=$(printf '%s\n' "$EXISTING_OUT" | jq -r 'if type == "array" and length == 1 then (.[0].url // "") else "" end' 2>/dev/null) || EXISTING_URL=""
  fi
  if [ -n "$EXISTING_URL" ]; then
    URL=$EXISTING_URL
  else
    REASON=$(tr '\n' ' ' < "$CREATE_ERR" 2>/dev/null | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    echo "could not open PR for $K: ${REASON:-cr_create failed}" >&2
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
"$SF/bin/claimctl.sh" set-stage "$K" ci-wait
log "$K" pr "PR opened $URL"
