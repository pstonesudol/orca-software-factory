# Guide: troubleshooting

## Troubleshooting

This page is organised by what you see when a ticket or pull request is not moving.
Commands run from `~/.orca/software-factory/`, and all paths are the installed layout under that folder unless a step says to run a command from a clone of this repository or names the `orca-factory` command.
The `setup/` folder is not installed under `~/.orca/software-factory/`, so run `setup/doctor.sh` from a clone of this repository, or run `orca-factory doctor` if you have installed the `orca-factory` command.
Each **Confirm:** step below is safe to run and changes no ticket, pull request or claim state, apart from the small side effects named here.
The small exceptions to read-only: `bin/watchdog.sh --dry` can append to `logs/factory.jsonl` and briefly takes claim locks, `bin/intake-pause.sh show` takes the intake pause lock and deletes an expired pause file, and the other dry sweeps such as `bin/remediate.sh --dry` also briefly take claim locks.
With more than one entry under `repositories` in `intake-policy.json`, set `FACTORY_PROJECT` to the Linear project name before any per-ticket or per-pull-request command below, for example `export FACTORY_PROJECT="My App"`.
Without it those commands, including `bin/claimctl.sh show <KEY>`, `bin/approval.sh <KEY> <PR>`, `bin/claimctl.sh set-field`, and `bin/lock.sh show pr-<N>` or `bin/lock.sh release pr-<N>`, exit 2 with `Set FACTORY_PROJECT`.
With a single repository the scripts select it for you, and sweeps and global locks (`install`, `e2e`, `capacity`, `intake-pause`) do not need it.
The logical `merge-queue` lock is one per repository (`merge-queue-<slug>`), so like `pr-<N>` it needs `FACTORY_PROJECT` when more than one repository is configured.
One merge at a time still holds within a repository, while different repositories merge independently.
Stop and ask the owner for anything about money, model choice, limits, merge approval, security, production or priorities, and for any write outside claim state.

## Stop everything safely

Set `"enabled": false` in `intake-policy.json` to turn off the master switch.
The scheduled sweeps then report and start no new work.
As the owner, run `bin/owner-pause.sh start 1|4|12` to pause new work for 1, 4 or 12 hours, and `bin/owner-pause.sh stop` to end your own pause early.
Running stages, reviews, fixes and approved merges finish while new work is paused.
The pause ends by itself at its expiry, and `bin/owner-pause.sh stop` refuses a pause set by an update instead of ending it.
Bots do not run `bin/owner-pause.sh`.
For lower-level control, run `bin/intake-pause.sh set <owner> <reason> <minutes>` to stop new intake while running stages, reviews, fixes and approved merges finish.
Read the live pause with `bin/intake-pause.sh show` (exit 0 live, 1 none), which prints the owner, reason and expiry.
Clear your own pause with `bin/intake-pause.sh clear <owner>`, and stop and ask the owner before clearing a pause you did not set.
Turning the master switch off does not kill a worker already running and does not undo a merge that already happened.

## Files never edited by hand

- `CHANGELOG.md`: add an entry in `changelog.d/<TICKET>.md` instead.
- `tests/suite-weights.tsv`: run `scripts/refresh-suite-weights.sh` from a clone of this repository to refresh it, and a suite with no row gets the default weight of 60 seconds.
- `logs/factory.jsonl`: the scripts write this log.
- The lock directories under `state/locks/`: use `bin/lock.sh` to acquire, refresh or release a lock.
- The approval fields of a claim `state.json`: stage `awaiting-approval`, any recorded approved head, patch id or fingerprint, and `reviewApproved`, `botVerdict` and `botHead`, which the factory scripts write; do not edit them by hand.

For the narrow, backed-up claim repair that is allowed, see [Claim repair](../playbook/health-sweep.md#repair).

## What you see

### Nothing is being picked up

**Confirm:** Run `setup/doctor.sh --offline` from a clone of this repository (or `orca-factory doctor --offline` if you have installed the `orca-factory` command) and `bin/intake-pause.sh show`, then run `./precheck-intake.sh; echo $?` where 0 means work exists, 1 means nothing to do and 2 means the precheck itself is broken.
Re-run the precheck under a minimal PATH with `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-intake.sh` because automations run with a minimal PATH.
**Fix:** First find out why it is off or paused: `bin/intake-pause.sh show` prints the pause owner, reason and expiry, and `setup/doctor.sh --offline` from a clone of this repository reports whether the master switch is off.
If you turned the master switch off yourself, set `"enabled": true` in `intake-policy.json`.
If you paused new work yourself with `bin/owner-pause.sh start 1|4|12`, end your own pause with `bin/owner-pause.sh stop`.
That command refuses a pause set by an update, and bots do not run `bin/owner-pause.sh`.
Running stages, reviews, fixes and approved merges finish while new work is paused, and the pause ends by itself at its expiry.
If you set the pause with the lower-level `bin/intake-pause.sh`, clear your own pause with `bin/intake-pause.sh clear <owner>`, using the owner that `show` printed.
Check that the ticket really carries `agent-ready` and none of the excluded labels, an excluded project or an excluded title prefix.
Check `bin/lock.sh show install` because an install in progress makes intake, health and ideas exit 1 on purpose.
**Stop and ask:** Stop and ask the owner before turning the master switch on or clearing a pause you did not set; someone else may have set it on purpose.
Stop and ask the owner if the precheck exits 2, if the ticket needs a label or priority decision, or if the install lock cannot be cleared safely.

A scheduled sweep that starts no session writes its latest outcome to `state/sweeps/<kind>/report.json`.
If `bin/sweep.sh <kind>` exits 0 and prints a report, the session was started for a decision line or a failure and should read `state/sweeps/<kind>/report.md` and run `bin/sweep.sh ack <kind> <id>` once.
If a failure names the caller terminal, check `orca terminal show --terminal <handle from state/sweeps/caller.json>` and the `sweep-caller` lock; the sweep starts no worker until the idle terminal titled Factory script runner can be created or reused.
Run `bash bin/sweep-report.sh --days 7` to compare sessions, tokens and sweep outcomes by day without changing anything.

### A ticket has been in one step for hours

**Confirm:** Run `bin/claimctl.sh show <KEY>` to read the stage, `stageStartedAt`, `onHold`, `attempts`, `dispatchId` and `startInProgress`, and run `bin/watchdog.sh --dry` to see what the watchdog would do.
**Fix:** First find out why it is waiting from the Confirm commands, then wait for the health sweep to act, and do not run `bin/watchdog.sh` or `bin/recover.sh` by hand.
A claim showing `startInProgress` is parked because a worker start was killed before its dispatch was recorded and Orca could not be read to check for a live worker; it starts no second worker while Orca cannot be read, and the claim is kept past its ordinary stage timeout, not handed to the owner until `limits.workerHardCapMinutes` (180 by default, well past `limits.stageTimeoutMinutes`) passes with the mark still unreadable, at which point `bin/watchdog.sh` releases it with `needs-human`.
A mark with no usable `stage` field is treated the same way (unreadable, starting nothing).
`bin/run.sh` itself probes for an existing mark before writing its own, so retrying it by hand right after a kill, before the next sweep, cannot start a second worker either.
These waits are not stalls: stage `awaiting-approval` does not time out, an `onHold` claim with `overlapPr`, `overlapIssue` or `blockerIssue` waits for its blocker and is released by `bin/release-holds.sh`, an `onHold` claim with `waitingForPr` or `waitingForIssue` is a recorded wait that nothing lifts automatically and is resumed by hand with `onHold false` after the work it waits for, clearing `waitingForPr` and `waitingForIssue`, and pending CI time does not count toward `limits.stageTimeoutMinutes` up to `limits.ciWaitMaxMinutes`.
An `onHold` claim with none of those five fields is parked on an owner decision, so wait for the owner.
A claim at stage `review` whose review is approved and that has no live worker is waiting for the tests or its turn in the merge queue, reported as `merging` with reason `review approved, waiting for the tests or the merge queue`, and only becomes `stuck` past its time limit.
**Stop and ask:** Stop and ask the owner before running `bin/watchdog.sh` or `bin/recover.sh` by hand: they act across all projects even with the master switch off and can stop a worker, release the claim, add `needs-human`, move the Linear ticket and relaunch paid workers, and a relaunch started from a terminal has no chat to receive its `worker_done`.
Stop and ask the owner before changing any limit, before releasing a claim by hand, and if someone else may have set a hold on purpose.

### A pull request is approved but not merging

**Confirm:** Run `bin/approval.sh <KEY> <PR>`, where exit 0 means approved and it prints how, exit 1 means no signal and exit 2 means a read failed, and run `bin/claimctl.sh show <KEY>` to check for stage `awaiting-approval`.
**Fix:** First check what is blocking the merge with the Confirm commands and these settings.
Check `merge.allowBotMerge` in the policy and `repositories.<name>.allowBotMerge` for the repository, because with bot merging off the factory does not merge the pull request and a person merges it by hand.
Check `merge.mode` and check that the approval signal is the label `merge-approved` or a comment that is exactly `/merge` from the owner after the pull request entered `awaiting-approval` (or the configured label and command).
Check `bin/lock.sh show merge-queue` (with the project selected; it checks this repository's `merge-queue-<slug>` lock) and `bin/lock.sh show pr-<N>`.
A head change after approval voids it on purpose, and the factory asks again.
**Stop and ask:** Stop and ask the owner about merge approval, merge mode or bot merging settings, about anything that needs a manual merge decision, and if someone else may have changed a merge setting, approval label or lock on purpose.

### The macOS test is pending or cut off

**Confirm:** From a clone of the repository, run `gh pr checks <PR>` to read the `tests macOS` commit status on the pull request head, run `gh run list --workflow "CI macOS" --limit 5` to read recent `CI macOS` workflow runs, and run `gh pr view <PR> --json labels,headRefOid` to check the head and whether it carries the `ci: macos` label.
**Fix:** First find out why the status is pending or cut off: use the Confirm commands to see whether the head carries the `ci: macos` label, whether `tests macOS` is pending, failed or cancelled, and whether a `CI macOS` run is queued, running, cancelled or failed.
The full macOS run starts when the `ci: macos` label is added, not on a push to the pull request; when the repository sets `preMergeStatus` to `tests macOS` and bot merging is allowed, `bin/merge.sh` adds that label inside the merge queue lock right after the branch update and before waiting for the required checks, while with bot merging off or `preMergeStatus` unset the owner adds that label by hand when the test is required.
`bin/merge.sh` waits for the required checks and `tests macOS` side by side, and if the Linux checks fail or a new open review thread ends the wait it waits a short bounded time for the run url to be posted and cancels the macOS run it started on that same head; `bin/merge-batch.sh` does the same wait on the batch commit and cancels its batch run when the Linux checks fail or a new open thread blocks members.
During that gated wait open review threads are read every 180 seconds, a new thread ends the wait with exit 2 and today's repair path while naming the comment without its text, and an unreadable thread read is logged while the wait continues.
When a new thread blocks members of a gated batch, only those members are left out and released at once, and two or more remaining members are rebuilt on a fresh base tip and tested again as a group.
When a pending `tests macOS` status belongs to a run that was cancelled, the next merge of that head reads the run state from the status target url and starts one new run at once; a live or unreadable run state is not restarted beside it.
A failed `tests macOS` status is sticky, so the owner re-runs the `CI macOS` workflow on that head or removes and re-adds the label after checking that no run is already queued or running.
`bin/merge.sh` already removes and re-adds the label once automatically after half of `preMergeStatusWaitMinutes` when the status stays pending, so wait for that before adding another run on top of it.
**Stop and ask:** Stop and ask the owner before adding a second macOS run or changing the macOS workflow, if someone else may have added or removed the label or started a run on purpose, and do not merge with the macOS test missing, failed or cancelled.

### A review never arrived

**Confirm:** Run `bin/claimctl.sh show <KEY>` for `reviewWaitUntil`, `reviewRoute`, `botSentAt`, `botReplyAt`, `reviewApproved` and `reviewPostedHead`, and run `gh pr view <PR> --comments` from a clone of the repository to read the review comments on the pull request.
**Fix:** First find out why no review arrived from `reviewRoute`, `reviewWaitUntil`, `botSentAt`, `reviewApproved` and the review comments shown above.
On the worker route `bin/recover.sh` relaunches the review stage on a later health sweep when the claim has no live worker and no current approval.
On the bot route the automation running `bin/review-stage.sh check <KEY>` prints `FALLBACK` and records `reviewRoute` as `worker-fallback` when the bot chat is stopped (closed or missing) or silent (not closed and no active turn) past `stageRouting.botReplyTimeoutMinutes` (default 10), or at `limits.workerHardCapMinutes` (default 180) even while the chat is still working (last turn state `open`, with `running` also accepted), and `bin/recover.sh` falls the route back and relaunches the review under the same rule.
`merge.reviewWait` waits before parking a green, reviewed pull request for owner approval until the checks and bots it lists have settled, and at timeout it names the missing checks or reviews in the pull request comment and Linear message.
**Stop and ask:** Stop and ask the owner about model choice or any change to review routing or `merge.reviewWait`, and if someone else may have changed the route or paused reviews on purpose.

### A merge conflict

**Confirm:** Run `bin/remediate.sh --dry`, which prints `WOULD start` lines for pull requests it can fix, prints `WOULD ask the owner` when the fix rounds are used up, and changes nothing.
If it prints no `WOULD start` line, read the `report`, `skip` or `ok` line it prints for that pull request (for example no fixable blocker, a live worker, a held `pr-<N>` lock, attempts used up, an owner hold, or no free implementation slot) and follow that reason instead of forcing a fix.
**Fix:** First read the `bin/remediate.sh --dry` output for that pull request: when it prints `WOULD start`, the health sweep runs `bin/remediate.sh` on each pass and starts one `pr-maintenance` fix worker under the `pr-<N>` lock, counted against `limits.maxRemediationAttempts`.
If `--dry` prints `WOULD ask the owner`, follow that reason and wait for the owner.
Running `bin/remediate.sh` by hand starts fix workers the same way (across every project when `FACTORY_PROJECT` is unset), so prefer to let the health sweep run it.
Do not force push and do not resolve the conflict on `main`.
**Stop and ask:** Stop and ask the owner before force pushing, before editing `main` directly, before raising `limits.maxRemediationAttempts`, for any conflict that touches production, and if someone else may be working on the branch or set a hold on purpose.

### A lock left behind by a crash

**Confirm:** Run `bin/lock.sh show <name>` to print the owner of a lock that is held and not stale (exit 0); it prints nothing and exits 1 for a missing or stale lock, and for the short-lived `capacity`, `settings` and `intake-pause` locks pass the 5-minute max age as in `bin/lock.sh show <name> 5`; the names include `claim-<slug>-<KEY>`, `start-<slug>-<KEY>`, `pr-<N>`, `merge-queue` (one per repository, stored as `merge-queue-<slug>` and still one merge at a time within a repository), `e2e`, `settings`, `install`, `capacity` and `intake-pause`.
To read the owner and start time (`since`) also for a stale lock, list the folders with `ls state/locks/` and read the folder's `owner.json` with `jq '{owner, since}' state/locks/<folder>/owner.json`, where a `pr-<N>` lock lives in the folder `pr-<slug>-<N>` and the logical `merge-queue` lock lives in `merge-queue-<slug>`, both with the project slug included, and the other names use their own name as the folder.
**Fix:** First find out why the lock is held with the Confirm commands: read the owner and start time from `owner.json`, and check whether the named worker or command is still running.
A lock older than its max age is stale and is taken over automatically (the default is 90 minutes, and `capacity`, `settings` and `intake-pause` are acquired with 5, so use `bin/lock.sh show <name> 5` for those three), so wait first.
Release by hand with `bin/lock.sh release <name> <owner>` after confirming no live worker holds it, passing the owner read from `owner.json` as above, through the claim's `dispatchId` and `orca orchestration worker-show --dispatch <id> --json`.
**Stop and ask:** Stop and ask the owner before releasing `install` or a `merge-queue-<slug>` lock, before releasing any lock whose owner cannot be confirmed settled, and if someone else may have set the lock on purpose.

### A ticket marked needs-human

**Confirm:** Run `bin/claimctl.sh show <KEY>` for `ownerAskedAt`, `ownerAskBlocker`, `factoryReleaseReason` and `attempts`, and run `orca linear issue <KEY> --comments --json` to read the Linear comments the factory left.
**Fix:** First find out why the ticket is marked needs-human from `bin/claimctl.sh show <KEY>` and the Linear comment: an owner ask has `ownerAskedAt` set, or `ownerAskCommentPending` true with the label delivered, while a factory release has `factoryReleaseReason` set.
For an owner ask, removing `needs-human` from the Linear ticket while it is not Done or Canceled lets the next sweep's hand-back check clear `ownerAskedAt`, `ownerAskBlocker`, `ownerAskLabelPending`, `ownerAskCommentPending` and `factoryReleaseReason` and reset `attempts` to 0 so remediation resumes.
For a ticket released by `bin/watchdog.sh`, `bin/recover.sh` or `bin/approvals.sh` there is no owner ask, so the hand-back check does not clear its fields or reset `attempts`.
A factory-released pull request restarts in `bin/remediate.sh` while attempts remain, which removes the factory-added `needs-human` label from the ticket and pull request when the fix worker starts, and claiming a released ticket again with `bin/claimctl.sh claim <KEY>` resets `attempts` to 0.
A `security` label stays with the owner: `bin/remediate.sh` does not start a fix worker for it and `bin/merge.sh` does not merge it.
**Stop and ask:** Stop and ask the owner for any security label, for any ticket waiting on an owner decision, if someone else may have added `needs-human` on purpose, and before removing `needs-human` or claiming a released ticket again unless the cause is fixed.

### An update that failed

**Confirm:** Run `orca-factory update --dry-run` to see what would wait and what would change without writing anything, or without that command run `setup/update.sh --dry-run` from a clone of this repository.
Run `setup/doctor.sh` from a clone of this repository (or `orca-factory doctor` if you have installed the command) to check the install.
**Fix:** First find out why it failed: read the Rollback line and backup path the failed update printed, and run `bin/intake-pause.sh show` to read the owner, reason and expiry of any leftover pause.
A failed upgrade restores its backup and prints the backup path and the one-line restore command.
The update clears its own pause on exit, interruption or failure, and an expired pause clears on the next read, so clear a leftover pause with `bin/intake-pause.sh clear <owner>` when `show` names the `orca-factory-update:` owner and no update is running.
A doctor FAIL exits nonzero without rolling back, so read the FAIL lines before changing anything.
**Stop and ask:** Stop and ask the owner before restoring a backup by hand, before ignoring a doctor FAIL, and if someone else may have set the pause on purpose; do not clear a pause you did not set.
