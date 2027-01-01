#!/bin/bash
# review-comment.sh KEY PR VERDICT REVIEW_FILE QA_FILE [REVIEW_MODEL] [QA_MODEL]
# Posts the code-reviewer verdict and findings and the QA evidence on the PR as one comment ending with "Authored by AI".
# The factory pushes as the owner, so GitHub's Approve is impossible and this comment is the review record.
# The hidden marker carries the reviewed head and diff hash; merge.sh requires an APPROVED marker for the latest head.
# Also records reviewApproved on the claim: true when VERDICT is APPROVED, false when CHANGES_REQUESTED so an earlier approval never survives a later request for changes.
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2; V=$3; RF=$4; QF=$5; RM=${6:-unknown}; QM=${7:-unknown}
[ "$V" = "APPROVED" ] || [ "$V" = "CHANGES_REQUESTED" ] || { echo "verdict must be APPROVED or CHANGES_REQUESTED" >&2; exit 1; }
MODE=${REVIEW_MODE:-full}
[ "$MODE" = "short" ] || MODE=full
SHORT_BASE=${REVIEW_SHORT_BASE:-}
SHORT_VERDICT=${REVIEW_SHORT_VERDICT:-}
FULL_VERDICT=${REVIEW_FULL_VERDICT:-}
SHORT_MISS=${REVIEW_SHORT_MISS:-0}
case "$SHORT_VERDICT" in ""|APPROVED|CHANGES_REQUESTED) ;; *) SHORT_VERDICT="";; esac
case "$FULL_VERDICT" in ""|APPROVED|CHANGES_REQUESTED) ;; *) FULL_VERDICT="";; esac
case "$SHORT_MISS" in 1|true|yes) SHORT_MISS=1;; *) SHORT_MISS=0;; esac
if [ "$MODE" = short ]; then
  SCOPE_LINE="Review scope: Short (difference since ${SHORT_BASE:0:7} plus touched code)"
else
  SCOPE_LINE="Review scope: Full"
fi
[ -s "$RF" ] && [ -s "$QF" ] || { echo "review and QA files must exist and be non-empty" >&2; exit 1; }
IFS= read -r QFIRST < "$QF" || true
case "$QFIRST" in
  "Stage 5 QA-VALIDATOR"*) echo "QA file is the QA stage prompt, not the QA results; refusing to post" >&2; exit 1;;
esac
grep -Eq '^QA: (PASS|FAIL)' "$QF" || { echo "QA file has no QA result line (expected a line like 'QA: PASS' or 'QA: FAIL'); refusing to post" >&2; exit 1; }
if draft_during_qa; then
  is_draft "$REPO_GH" "$PR"; DRAFT_RC=$?
  if [ "$DRAFT_RC" = 0 ]; then
    echo "refusing to post a review comment on draft pull request $PR" >&2
    exit 1
  elif [ "$DRAFT_RC" = 2 ]; then
    echo "cannot tell whether pull request $PR is a draft; refusing to post a review comment, retry next sweep" >&2
    exit 1
  fi
fi
HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha | jq -r .headSha); DS=$(cr_diff "$REPO_GH" "$PR" 2>/dev/null | shasum -a 256 | cut -c1-16)
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$1"; }
BODY="$TMP/review-comment-$K-$PR.md"
{ echo "<!-- factory-review:v1 head=$HEAD diff=$DS verdict=$V mode=$MODE -->"
  echo "## Factory code review and QA"; echo
  echo "Verdict: **$V**"; echo "$SCOPE_LINE"; echo "Reviewed head: \`${HEAD:0:12}\`. Code reviewer model: \`$RM\`. QA validator model: \`$QM\`."; echo
  if [ -n "$SHORT_VERDICT" ] && [ -n "$FULL_VERDICT" ]; then
    echo "Short review verdict: $SHORT_VERDICT. Full review verdict: $FULL_VERDICT."; echo
  fi
  if [ "$SHORT_MISS" = 1 ]; then
    echo "Short review miss: the short review approved, but the full review requested changes over a blocking finding."; echo
  fi
  echo "### Code review findings"; echo; clean "$RF"; echo
  echo "### QA evidence"; echo; clean "$QF"; echo
  echo "The factory pushes as the repository owner and cannot approve its own PR on GitHub, so this comment is the review record. Merge is gated on it."; echo
  echo "Authored by AI"; } > "$BODY"
# Hard check: the comment text must have no em dash or en dash (the clean function rewrites the inputs; the shim rewrites again on post).
if grep -q -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' "$BODY"; then echo "em dash found in the comment body, refusing to post" >&2; exit 1; fi
retry cr_comment "$REPO_GH" "$PR" --body-file "$BODY" >/dev/null || exit 1
if [ "$V" = "APPROVED" ]; then "$SF/bin/claimctl.sh" set-field "$K" reviewApproved true
else "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false; fi
"$SF/bin/claimctl.sh" set-field "$K" reviewPostedHead "$HEAD"
"$SF/bin/claimctl.sh" set-field "$K" reviewPostedAt "$(date -u +%FT%TZ)"
# A posted review satisfies any one head needs-full marker from a discarded short verdict.
CF="$(claim_dir "$K")/state.json"
if [ -f "$CF" ]; then
  jq 'del(.reviewNeedsFullHead)' "$CF" > "$CF.tmp.$$" && mv "$CF.tmp.$$" "$CF" || rm -f "$CF.tmp.$$"
fi
ROUND=0; FINDINGS=0; BLOCKING=0; NEW=0; REPEATED=0; CHANGES_REQUESTED=0
SUMMARY=""
if REC_OUT=$(REVIEW_MODE="$MODE" REVIEW_SHORT_BASE="$SHORT_BASE" REVIEW_SHORT_VERDICT="$SHORT_VERDICT" REVIEW_FULL_VERDICT="$FULL_VERDICT" "$SF/bin/findings.sh" record "$K" "$PR" "$V" "$RF" "$HEAD" 2>&1); then
  printf '%s\n' "$REC_OUT"
  SUMMARY=$(printf '%s\n' "$REC_OUT" | grep -m1 '^round=' || true)
  if [ -n "$SUMMARY" ]; then
    read -r ROUND FINDINGS BLOCKING NEW REPEATED CHANGES_REQUESTED <<< "$(printf '%s\n' "$SUMMARY" | sed -E 's/^round=//; s/ findings=/ /; s/ blocking=/ /; s/ new=/ /; s/ repeated=/ /; s/ changesRequested=/ /')"
  fi
else
  log "$K" review-comment "findings record failed: $(printf '%s' "$REC_OUT" | head -1)"
fi
EXTRA=$(jq -nc --arg pr "$PR" --arg v "$V" --argjson round "$ROUND" --argjson findings "$FINDINGS" --argjson blocking "$BLOCKING" --argjson new "$NEW" --argjson repeated "$REPEATED" --argjson cr "$CHANGES_REQUESTED" \
  '{event:"review_verdict",pr:($pr | if test("^[0-9]+$") then tonumber else . end),verdict:$v,round:$round,findings:$findings,blocking:$blocking,new:$new,repeated:$repeated,changesRequested:$cr}')
"$SF/bin/claimctl.sh" set-field "$K" staleReviewPending false
"$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
"$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
"$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedHead null
"$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedPr null
log "$K" review-comment "review and QA comment posted on PR $PR, verdict $V, head ${HEAD:0:7}, round $ROUND, findings $FINDINGS ($BLOCKING blocking, $NEW new, $REPEATED repeated)" "$EXTRA"
echo "posted on PR $PR (head ${HEAD:0:7}, verdict $V)"
