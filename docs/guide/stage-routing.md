# Guide: stage routing

## Stage routing: code review by worker or by bot

`stageRouting.codeReviewer` is `worker` (default) or `bot`.
In bot mode `bin/review-stage.sh` messages the Code Reviewer bot, which replies with a verdict, the head it reviewed and the model it ran on; Factory Lead rejects a reply for another head, without a verdict, or from a model outside `models.code-reviewer` (for a late reply while the fallback worker is still live it ignores the reply instead so no second worker starts), and otherwise posts the PR comment itself.
The request tells the bot to do the review in that chat and not start a worker.
A bot chat that is still working past `stageRouting.botReplyTimeoutMinutes` (3 to 30, default 10) keeps waiting up to `limits.workerHardCapMinutes` (default 180), while a stopped or silent chat falls back to the worker route.
A chat is still working when its last turn state is `open` (`running` is also accepted because the owner answer names it), stopped when the chat is closed or missing, and silent when the chat is not closed and has no active turn, even if it has spoken, because the owner answer starts the backup once the chat is no longer working (owner answer 4).
At the hard limit the worker route starts even when the chat is still working.
A late reply for the current head that arrives while the fallback worker reviewer is still live is accepted: the worker is stopped and the verdict is posted as usual, and if the stop fails it is accepted only when a successful worker-show reports the worker settled (otherwise BUSY exit 5).
A late reply is ignored once the worker review has been posted for the current head, when an invalid late reply arrives while the fallback worker is still live, or when no review worker is live.
A new start clears the previous reply state and `reviewPostedHead` so an explicit new bot review for the same head is not ignored as already posted; starting a review worker with `bin/run.sh <KEY> review` clears `reviewPostedHead` and `reviewPostedAt` too so a re-review of the same head is posted and recorded instead of ignored.
A new bot start also clears `reviewApproved` in the same atomic update and a failed send restores the previous approval state; a new worker review started by `bin/run.sh <ISSUE> review` clears `reviewApproved` on success and on an unknown start outcome that may have started a reviewer, while a definite failure to start keeps it, and a CHANGES_REQUESTED verdict in `bin/review-comment.sh` records `reviewApproved` false, so an earlier approval never survives a new request or a request for changes.
The bot cannot see its provider prefix, so a reply model id matches a policy id exactly or on the part after the provider prefix (`<model-name>` for `<provider>/<model-name>`); the canonical policy id is recorded.
Any other model is rejected and the worker route runs when no fallback worker is live.
Pilot it with the owner watching before relying on it.

## Turning off triage and spec validation

Two stages can be skipped per project: `triage` and `spec`.
Triage judges whether a ticket is small, clear and in scope.
The spec validator checks that the plan covers every acceptance criterion without exceeding scope.
Every other stage is protected and can never be skipped.

Skipping is sensible for small tickets the owner wrote or checked.
Do not skip when the scope is unknown, for medium or large work, or for data or migration work.
A project with mixed ticket sizes should leave both stages on.

Set the effective list in `intake-policy.json`: `stages.skip` applies to every project, and `repositories.<project>.stages.skip` overrides it for one project.
Only `triage` and `spec` are allowed; `setup/validate-policy.sh` refuses any other name and the factory drops it.
Run `setup/doctor.sh` to confirm the effective on or off state for each project; it prints one `stages: triage ..., spec ...` line per project.

Per ticket, a Linear issue carrying the `docs-only` label (set by the owner) also skips `triage` and `spec`.
The docs-only list is a union with the policy list and never removes a policy skip; a stage named by both keeps the policy reason.
The claim records the list and the reason per stage in `.skipReasons`, and the logs and the PR skip line say `docs-only label` or `the policy asked for it`.
Only `triage` and `spec` can ever be skipped this way.
Configure the label name with `stages.docsOnlyLabel` (default `docs-only`); an empty string turns the docs-only rule off and matches no label.
A ticket without the label, or one whose Linear issue cannot be read, runs every stage as before.
