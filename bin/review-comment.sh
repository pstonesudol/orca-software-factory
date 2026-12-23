#!/bin/bash
# review-comment.sh KEY PR VERDICT REVIEW_FILE QA_FILE [REVIEW_MODEL] [QA_MODEL]
# Posts the code-reviewer verdict and findings and the QA evidence on the PR as one comment ending with "Authored by AI".
# The factory pushes as the owner, so GitHub's Approve is impossible and this comment is the review record.
# The hidden marker carries the reviewed head and diff hash; merge.sh requires an APPROVED marker for the latest head.
# Also records reviewApproved on the claim: true when VERDICT is APPROVED, false when CHANGES_REQUESTED so an earlier approval never survives a later request for changes.
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2; V=$3; RF=$4; QF=$5; RM=${6:-unknown}; QM=${7:-unknown}
[ "$V" = "APPROVED" ] || [ "$V" = "CHANGES_REQUESTED" ] || { echo "verdict must be APPROVED or CHANGES_REQUESTED" >&2; exit 1; }
[ -s "$RF" ] && [ -s "$QF" ] || { echo "review and QA files must exist and be non-empty" >&2; exit 1; }
IFS= read -r QFIRST < "$QF" || true
case "$QFIRST" in
  "Stage 5 QA-VALIDATOR"*) echo "QA file is the QA stage prompt, not the QA results; refusing to post" >&2; exit 1;;
esac
grep -Eq '^QA: (PASS|FAIL)' "$QF" || { echo "QA file has no QA result line (expected a line like 'QA: PASS' or 'QA: FAIL'); refusing to post" >&2; exit 1; }
HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha | jq -r .headSha); DS=$(cr_diff "$REPO_GH" "$PR" 2>/dev/null | shasum -a 256 | cut -c1-16)
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$1"; }
BODY="$TMP/review-comment-$K-$PR.md"
{ echo "<!-- factory-review:v1 head=$HEAD diff=$DS verdict=$V -->"
  echo "## Factory code review and QA"; echo
  echo "Verdict: **$V**"; echo "Reviewed head: \`${HEAD:0:12}\`. Code reviewer model: \`$RM\`. QA validator model: \`$QM\`."; echo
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
"$SF/bin/claimctl.sh" set-field "$K" staleReviewPending false
log "$K" review-comment "review and QA comment posted on PR $PR, verdict $V, head ${HEAD:0:7}"
echo "posted on PR $PR (head ${HEAD:0:7}, verdict $V)"
