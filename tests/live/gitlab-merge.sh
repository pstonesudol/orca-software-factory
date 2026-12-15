#!/bin/bash
# tests/live/gitlab-merge.sh PROJECT_URL
# The one command the owner runs to actually merge a merge request tests/live/gitlab-write.sh left open, green and
# conflict free. Not part of CI, never run by gitlab-write.sh itself. Merges through our own cr_squash_merge (the
# real function this whole exercise exists to prove), pinned to a freshly read, verified head sha, never a
# hand-written "glab mr merge" command: a hand-written command would prove nothing about our own code.
#
# Refuses any project that is not exactly https://gitlab.com/<one group segment>/factory-live-throwaway-20261205 (see
# tests/live/gitlab-write.sh for why), and accepts only a merge request whose source and target branches are exactly
# the two branch names gitlab-write.sh creates (a factory-write-test-* work branch into a factory-write-base-*
# base branch), never merge request 1, never main. Asks you to type the merge request number back before doing
# anything, as a last check that you are looking at the same merge request this script is.
set -u
PROJECT_URL="${1:?usage: gitlab-merge.sh PROJECT_URL (the throwaway project only)}"
assert_allowed_project() {
  case "$1" in
    https://gitlab\.com/*)
      local rest="${1#https://gitlab.com/}"
      case "$rest" in */*/*) echo "refusing: project path has more than one group segment: $1" >&2; exit 2;; esac
      case "$rest" in */factory-live-throwaway-20261205) ;; *) echo "refusing: project is not factory-live-throwaway-20261205: $1" >&2; exit 2;; esac
      ;;
    *) echo "refusing: only https://gitlab.com is allowed, got: $1" >&2; exit 2;;
  esac
}
assert_allowed_project "$PROJECT_URL"

D="$(cd "$(dirname "$0")/../.." && pwd)"
export FORGE=gitlab
. "$D/bin/forge.sh" || exit 2

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOGFILE="${TMPDIR:-/tmp}/gitlab-merge-$STAMP.log"
exec > >(tee -a "$LOGFILE") 2>&1
echo "full log of this run: $LOGFILE"

echo "finding the one open merge request whose branches match gitlab-write.sh's naming (work: factory-write-test-*, base: factory-write-base-*)"
LIST=$(cr_list "$PROJECT_URL" number,headBranch,baseBranch,title --state open --limit 100)
CANDIDATES=$(printf '%s' "$LIST" | jq -c '[.[] | select((.headBranch|startswith("factory-write-test-")) and (.baseBranch|startswith("factory-write-base-")))]')
N=$(printf '%s' "$CANDIDATES" | jq 'length')
if [ "$N" != 1 ]; then
  echo "refusing: found $N matching open merge requests, need exactly 1. Candidates:" >&2
  printf '%s' "$CANDIDATES" | jq . >&2
  exit 2
fi
MRNUM=$(printf '%s' "$CANDIDATES" | jq -r '.[0].number')
case "$MRNUM" in ''|*[!0-9]*|1) echo "refusing: the matched merge request number is not usable or is merge request 1: $MRNUM" >&2; exit 2;; esac

DETAILS=$(cr_view "$PROJECT_URL" "$MRNUM" number,title,headBranch,baseBranch,headSha,state,mergeable)
echo
echo "Project:          $PROJECT_URL"
echo "Merge request:    !$(printf '%s' "$DETAILS" | jq -r .number)"
echo "Title:            $(printf '%s' "$DETAILS" | jq -r .title)"
echo "Work branch:      $(printf '%s' "$DETAILS" | jq -r .headBranch)"
echo "Base branch:      $(printf '%s' "$DETAILS" | jq -r .baseBranch)"
echo "Head sha:         $(printf '%s' "$DETAILS" | jq -r .headSha)"
echo "State:            $(printf '%s' "$DETAILS" | jq -r .state)"
echo "Mergeable:        $(printf '%s' "$DETAILS" | jq -r .mergeable)"
echo

WB="$(printf '%s' "$DETAILS" | jq -r .headBranch)"; BB="$(printf '%s' "$DETAILS" | jq -r .baseBranch)"
case "$WB" in factory-write-test-*) ;; *) echo "refusing: work branch does not match the expected name: $WB" >&2; exit 2;; esac
case "$BB" in factory-write-base-*) ;; *) echo "refusing: base branch does not match the expected name: $BB" >&2; exit 2;; esac
STATE="$(printf '%s' "$DETAILS" | jq -r .state)"; MERGEABLE="$(printf '%s' "$DETAILS" | jq -r .mergeable)"
[ "$STATE" = open ] || { echo "refusing: merge request state is $STATE, not open" >&2; exit 2; }
[ "$MERGEABLE" = clean ] || { echo "refusing: mergeable state is $MERGEABLE, not clean" >&2; exit 2; }

# The head used for the merge is the one shown above, before the prompt, not one read after the owner answers: the
# whole point of showing it first is that the owner is approving exactly that commit. A fresh read afterwards is only
# ever used to check it did not move while they were typing; if it did, this refuses rather than silently merging a
# different commit than the one they just looked at.
HEAD_SHOWN="$(printf '%s' "$DETAILS" | jq -r .headSha)"
case "$HEAD_SHOWN" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
  *) echo "refusing: the head sha shown above does not look like a 40 character hex sha: $HEAD_SHOWN" >&2; exit 2;;
esac

read -r -p "Type the merge request number (!$MRNUM) to confirm you want to squash merge it at $HEAD_SHOWN: " TYPED
[ "$TYPED" = "$MRNUM" ] || { echo "refusing: typed value ($TYPED) does not match !$MRNUM" >&2; exit 2; }

CURRENT_HEAD=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
[ "$CURRENT_HEAD" = "$HEAD_SHOWN" ] || { echo "refusing: the head changed after it was shown (was $HEAD_SHOWN, now $CURRENT_HEAD); rerun this script to see and confirm the new one" >&2; exit 2; }
echo "merging !$MRNUM at $HEAD_SHOWN through cr_squash_merge"
cr_squash_merge "$PROJECT_URL" "$MRNUM" "Factory write test (#$MRNUM)" "Authored by AI" "$HEAD_SHOWN"; rc=$?
[ $rc -eq 0 ] || { echo "cr_squash_merge failed (exit $rc)" >&2; exit 1; }

for t in 1 2 3 4 5 6; do
  AFTER=$(cr_view "$PROJECT_URL" "$MRNUM" state,mergeCommitSha)
  [ "$(printf '%s' "$AFTER" | jq -r .state)" = merged ] && break
  sleep 5
done
echo "final state: $AFTER"
if [ "$(printf '%s' "$AFTER" | jq -r .state)" = merged ]; then
  echo "merged. squash commit: $(printf '%s' "$AFTER" | jq -r .mergeCommitSha)"
else
  echo "the merge request did not read back as merged" >&2
  exit 1
fi
