#!/bin/bash
# idea-post.sh KEY SPEC_FILE SPLIT_FILE   post the finished spec and the proposed split on the idea ticket, swap idea for spec-ready, release the claim.
# SPEC_FILE: markdown for a non-engineer (problem, options and recommendation, risks, acceptance criteria). SPLIT_FILE: checklist lines
# "- [ ] Title (size: S) :: what is done". Nothing is created from the split until the owner adds approve-split.
. "$(dirname "$0")/lib.sh"
K=$1; SPEC=$2; SPLIT=$3
IDEA=$(policy '.ideas.labels.idea // "idea"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
[ -s "$SPEC" ] && [ -s "$SPLIT" ] || { echo "spec and split files must exist" >&2; exit 1; }
grep -qE '^- \[ \] .+ \(size: (XS|S|M|L)\)' "$SPLIT" || { echo "split has no valid checklist lines (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$1"; }
SB="$TMP/$K-idea-spec-comment.md"; PB="$TMP/$K-idea-split-comment.md"
{ echo "<!-- factory-idea-spec:v1 -->"; echo "## Spec for this idea"; echo; clean "$SPEC"; echo; echo "Authored by AI"; } > "$SB"
{ echo "<!-- factory-idea-split:v1 -->"; echo "## Proposed split"; echo; echo "Each line is one small ticket. Nothing is created yet. To create them, add the label **$AS** to this ticket. They will be created in Todo with the label plan-approval-required, linked to this idea. You still add agent-ready to a ticket to let the factory build it."; echo; grep -E '^- \[ \] ' "$SPLIT" | sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g'; echo; echo "Authored by AI"; } > "$PB"
retry orca linear comment add "$K" --body-file "$SB" >/dev/null 2>&1 || retry orca linear comment add "$K" --body "$(cat "$SB")" >/dev/null || exit 1
retry orca linear comment add "$K" --body-file "$PB" >/dev/null 2>&1 || retry orca linear comment add "$K" --body "$(cat "$PB")" >/dev/null || exit 1
retry orca linear label add "$K" --label "$SR" >/dev/null 2>&1
retry orca linear label remove "$K" --label "$IDEA" >/dev/null 2>&1
[ -f "$(claim_dir "$K")/state.json" ] && "$SF/bin/claimctl.sh" release "$K" done
log "$K" idea-post "spec and proposed split posted; label $IDEA swapped for $SR; claim released"
echo "posted $K"
