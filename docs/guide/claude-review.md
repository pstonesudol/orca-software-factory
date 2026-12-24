# Guide: claude review

## Claude pull request review

`.github/workflows/claude-review.yml` gives every pull request one automatic, read-only Claude review under the check name `Claude review`.
It runs on `pull_request` only (never `pull_request_target`), skips drafts, forks and bot authors, and may only read code and post review comments: it cannot edit, commit, push, merge or close a pull request.
It is off by default, and with the gate unset the job is skipped, so no check fails.

Set it up in the repository:

1. Give the Claude GitHub app access to the repository.
2. Run `claude setup-token` and save the result as the repository secret `CLAUDE_CODE_OAUTH_TOKEN`.
3. Set the repository variable `CLAUDE_REVIEW_ENABLED` to `true`.
   Any other value, or leaving it unset, keeps the job skipped.

Open review comments stop the factory from merging: `bin/merge.sh` requires no unresolved review threads on the latest head, so a Claude finding must be answered or fixed and the review run again before the pull request can merge.
A changes-requested formal review from any reviewer other than the factory account also blocks a merge just like an unresolved thread, until that reviewer later approves or the review is dismissed.

To make the review a required check, first turn it on and prove it with a small test pull request.
Then, in the running policy for this repository, set `checksRe` to `^(tests|Claude review)$` and `requiredCheckCount` to `2`.
Never make it required before it has run successfully at least once, or every pull request blocks.
The merge gate counts distinct check names and takes the newest started run for each name, with any pending run for that name keeping it pending; when it waits, the message names any required checks still missing by name when `checksRe` is a fully anchored literal alternation, and otherwise reports how many of the required checks have reported.
