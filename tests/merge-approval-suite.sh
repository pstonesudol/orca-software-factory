#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-approval-suite.sh [REPO_DIR]
# Approval fingerprint cases.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait)'
# Approval fingerprint cases: park a fresh claim, approve, then re-run with the stub diff, compare diff and head changed or failing.
park() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"; unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; rc=$(STUB_DIFF='' STUB_COMPARE="${1:-}" run); }
park
ok "park records awaitingDiffSha and awaitingPatchId" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingDiffSha|length)==16 and (.awaitingPatchId|length)>0' '$ST' >/dev/null"
ok "park records awaitingPatchShape" "jq -e '(.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=same STUB_UPDATE_HEAD=def456 run)
ok "case A: base-only update with a new head and changed diff keeps review and approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ]"
ok "case A: review comment carried over to the new head via matching patch id" "grep -q 'factory-review:v1 head=def456' '$STUB_LOG' && grep -q 'same patch id' '$STUB_LOG' && ! grep -q 'the PR diff is unchanged' '$STUB_LOG'"
ok "case A: log says approval kept: only base moved" "grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case A: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=same STUB_COMPARE_NEW=changed STUB_UPDATE_HEAD=def456 run)
ok "case A: new head with a different patch id is not carried over (needs human, no merge)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=changed run)
newpid=$(printf 'diff --git a c\n' | git patch-id --verbatim | cut -d' ' -f1)
ok "case B: real code change voids approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e --arg p \"$newpid\" '.stage==\"awaiting-approval\" and .awaitingPatchId==\$p' '$ST' >/dev/null"
ok "case B: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case B: void comment and log name the reason (patch id differs)" "grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl'"
# Case V: a failed label swap on the approval-void path must not refresh the approval baseline while merge-approved
# remains on the PR, or the next approvals sweep could merge code the owner never approved.
park shift-a
export STUB_APPROVED=1
OLD_DIFF=$(jq -r '.awaitingDiffSha' "$ST"); OLD_HEAD=$(jq -r '.awaitingHead' "$ST")
OLD_PID=$(jq -r '.awaitingPatchId' "$ST"); OLD_SHAPE=$(jq -r '.awaitingPatchShape' "$ST")
rc=$(GH_TRY_FAST=1 STUB_LABEL_SWAP_FAIL=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case V: failed merge-approved swap exits 6 as an API error and does not merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not clear merge-approved on PR 5' '$T/out'"
ok "case V: the approval baseline is not refreshed while merge-approved is still present" "jq -e --arg d '$OLD_DIFF' --arg h '$OLD_HEAD' --arg p '$OLD_PID' --arg s '$OLD_SHAPE' '.awaitingDiffSha==\$d and .awaitingHead==\$h and .awaitingPatchId==\$p and .awaitingPatchShape==\$s' '$ST' >/dev/null"
ok "case V: no approval-void comment or log is posted when the swap failed" "! grep -q 'earlier approval is void' '$STUB_LOG' && ! grep -q 'approval voided' '$SF/logs/factory.jsonl'"
ok "case V: merge-approved is still on the PR and awaiting-merge-approval was not added" "'$SF/bin/approval.sh' ENG-1 5 | grep -q 'label merge-approved' && ! grep -qx awaiting-merge-approval '$STUB_LABEL_ADDED'"
# Case V2: a swap command that exits 0 without actually removing merge-approved is caught by re-reading the labels.
park shift-a
export STUB_APPROVED=1
rc=$(GH_TRY_FAST=1 STUB_LABEL_SWAP_FAIL=silent STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case V2: a silent swap failure is caught by the label re-read, exit 6, no merge, baseline kept" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not clear merge-approved on PR 5' '$T/out' && jq -e --arg d '$OLD_DIFF' --arg h '$OLD_HEAD' '.awaitingDiffSha==\$d and .awaitingHead==\$h' '$ST' >/dev/null"
park
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=same STUB_COMPARE_NEW=fail STUB_UPDATE_HEAD=def456 run)
ok "case C: transient compare failure keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
ok "case C: transient compare failure does not add awaiting-merge-approval" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=empty run)
ok "case C: empty compare diff, approval voided, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case C: empty compare diff void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park
export STUB_APPROVED=1
jq 'del(.awaitingPatchId)' "$ST" > "$T/p" && mv "$T/p" "$ST"
rc=$(STUB_DIFF=changed STUB_COMPARE=same run)
ok "case C: pre-change claim with no patch id, approval voided, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case C: pre-change claim void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Old review head unreachable: compare of the old head fails, so the review is stale (needs human), not an API error retry.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_APPROVED=1 STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_COMPARE=same STUB_COMPARE_OLD=fail run)
ok "case D: unreachable old review head is treated as a stale review (exit 2, not exit 6)" "[ $rc = 2 ] && ! grep -q 'api error' '$T/out' && grep -q 'no factory review comment' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
# Patch id collision: identical hunk text at a different line range has the same patch id but a different shape.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_APPROVED=1 STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_UPDATE_HEAD=def456 STUB_COMPARE_OLD=collide-a STUB_COMPARE_NEW=collide-b run)
ok "case E: same patch id at a different hunk location does not carry a review over (exit 2, no merge)" "[ $rc = 2 ] && ! grep -q 'factory-review:v1 head=def456' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out'"
# Same collision on the approval re-check: new head already has a fresh factory review, but the owner approval was for the old hunk location.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"
rc=$(STUB_DIFF='' STUB_COMPARE=collide-a run)
ok "park records the patch shape for collide-a" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_COMPARE=collide-b STUB_COMPARE_OLD=collide-a run)
ok "case E: same patch id at a different hunk location voids owner approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'approval voided' '$T/out'"
ok "case E: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case E: approval void comment names the reason (base did not touch f.py)" "grep -q 'reason: base did not touch f.py' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (base did not touch f.py)' '$SF/logs/factory.jsonl'"
# Base-only move that renumbers the PR's own hunk: line ranges shift but file path, hunk count and context stay the same.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"
rc=$(STUB_DIFF='' STUB_COMPARE=shift-a run)
ok "park records the patch shape for shift-a" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "case F: shifted hunk line ranges with same path, count and context keep review and approval and merge" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case F: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case G: genuine base-only move confirmed by the base branch's own history: the base changed f.py, explaining the hunk shift.
park shift-a
ok "case G: park records the approved head as awaitingHead" "[ $rc = 5 ] && jq -e '.awaitingHead==\"abc123\"' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "case G: genuine base-only move with base touching the shifted file keeps approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case G: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ok "case G: base-window check read both merge-bases, the base's changed files and the base's own diff" "grep -q 'compare/main...abc123 --jq .merge_base_commit.sha' '$STUB_LOG' && grep -q 'compare/main...def456 --jq .merge_base_commit.sha' '$STUB_LOG' && grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"
# Case H: adversarial relocation: same hunk content and context moved to another line, merge-bases differ, but the base did not touch f.py.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a run)
ok "case H: relocated hunk in a file the base did not change voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case H: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case H: base-window check queried base changed files and found no f.py" "grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && ! grep -q 'approval kept' '$SF/logs/factory.jsonl'"
# Case I: OLD_MB equals NEW_MB: no base movement, so exact unnormalized hunk headers must match even when patch id and shape do.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_OLD_MB=same STUB_NEW_MB=same STUB_BASE_FILES=f.py run)
ok "case I: same merge-base with shifted hunks voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case I: same merge-base shifted hunk void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case I: same merge-base does not consult the base changed-file list" "! grep -q -- '--jq .files' '$STUB_LOG'"
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_OLD_MB=same STUB_NEW_MB=same run)
ok "case I: same merge-base with an unrelated diff change voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out'"
ok "case I: same merge-base unrelated diff void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Case J: API error fetching a merge-base is unknown: exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_MB_FAIL=1 run)
ok "case J: merge-base API error on the approval re-check keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_MB_FAIL=1 run)
ok "case J: merge-base API error during review carry-over exits 6, no void, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && grep -q 'api error' '$T/out'"
# Case K: API error fetching the base's changed-file list is unknown: exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES_FAIL=1 run)
ok "case K: base changed-file list API error keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
# Case O: a permanent forge refusal (on GitLab, an unrelated collapsed/too-large/binary file, or a compare timeout) on
# the base-window's own old_mb...new_mb comparison will never read differently later: it voids the approval (exit 5),
# the same as a permanent refusal on the new head's own compare, instead of retrying forever (exit 6) like a real API error.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF_REFUSED=1 run)
ok "case O: permanent refusal of the base-window comparison voids approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case O: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF_REFUSED=1 run)
ok "case O: permanent refusal of the base-window comparison during review carry-over does not retry forever (exit 2, no merge, no wrongly-kept review)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'api error' '$T/out' && grep -q 'no factory review comment' '$T/out'"
# Case L: the owner-approved head itself is unreachable (force-push or rebase) on the approval re-check: that can never be
# read, so it must void the approval (exit 5) and ask again, the same as the review path's case D, not retry forever.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=fail run)
ok "case L: unreachable approved head on the approval re-check voids approval (exit 5), not a retry" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case L: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Case M: reviewer reproduction: the base only appends an unrelated comment line to f.py (so f.py is in the base's
# changed-file list), while the PR's own hunk moved from line 1 to line 50 for an unrelated reason. File membership alone
# must not carry the approval: the base's own edit positions do not shift line 1 to line 50, so the approval is void.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF=append-end run)
ok "case M: reviewer reproduction (base only touches an unrelated line elsewhere in the file) voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case M: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case M: base-window check fetched the base's own diff for oldmb...newmb" "grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"
# Case P: the base inserts a repeated 16-line block before the approved hunk, then a later PR edit targets the
# inserted block at the original coordinates. The raw hunk headers, patch id and shape are identical, but the
# approved hunk now belongs at line 21 (5 + 16), so the remapped position must void the approval.
park repeat-edit
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=repeat-edit STUB_COMPARE_OLD=repeat-edit STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-repeat-before run)
ok "case P: repeated inserted block at original coordinates voids approval despite identical hunk headers, patch id and shape (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case P: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case P: approval void comment and log name the reason (hunk position not explained in f.py)" "grep -q 'reason: hunk position not explained in f.py' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (hunk position not explained in f.py)' '$SF/logs/factory.jsonl'"
ok "case P: base-window check consulted base files and own diff, and did not keep approval" "grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && ! grep -q 'approval kept' '$SF/logs/factory.jsonl'"
# Case N: base diff fetch failure or parse failure is unknown (API error): exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF_FAIL=1 run)
ok "case N: base diff API error keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF=malformed run)
ok "case N: unparseable base diff keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
# Case Q: PR 74 reproduction end to end. The base only rewrote a README line above the PR hunk, changing the section
# context text in the @@ header; the PR's own patch id, hunk body, path and line range stayed identical. Both the
# carried review and the owner's approval must be kept and the PR must merge.
park pr74-old
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=pr74-old STUB_COMPARE_NEW=pr74-new STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=README.md run)
ok "case Q: PR 74 reproduction keeps review and approval when only hunk section context changed and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case Q: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case R: PR 74 reproduction for the base window: the PR hunk starts in the trailing context of a base hunk and moved by
# exactly the base hunk's net insertion. The review and approval must be kept and the PR must merge.
park ctx-shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=ctx-shift-a STUB_COMPARE_NEW=ctx-shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=trailing-context-insert run)
ok "case R: base hunk trailing context covering the PR hunk start with an exact net shift keeps review and approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case R: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case S: a hand-resolved conflict that changes the PR's own code (a new patch id on the new head) still voids the
# old owner approval even when the new head has its own fresh APPROVED review, and names the reason.
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case S: hand-resolved conflict changing the PR's own code voids approval (exit 5, no merge) and names the reason" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl'"
# Case T: the same hand-resolved conflict with no fresh review also stops the carried review (exit 2, no merge).
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case T: hand-resolved conflict changing the PR's own code voids the carried review (exit 2, no merge)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out' && grep -q 'patch id differs' '$T/out' && ! grep -q 'factory-review:v1 head=def456' '$STUB_LOG'"
# Case U: a transient failure fetching the base-window comparison during the approval re-check is unknown: exit 6,
# approval kept, no label change, no merge. The fresh review on the new head passes first so the approval path is reached.
park shift-a
export STUB_APPROVED=1
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_UPDATE_HEAD=def456 STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF_FAIL=1 run)
ok "case U: transient base-window compare failure during the approval re-check keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'approval kept, not merging' '$T/out'"
unset STUB_APPROVED

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
