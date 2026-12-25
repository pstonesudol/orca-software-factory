# Guide: troubleshooting

## Troubleshooting

This page is organised by what you see when a ticket or pull request is not moving.
Commands run from `~/.orca/software-factory/`, and all paths are the installed layout under that folder unless a step says to run a command from a clone of this repository or names the `orca-factory` command.
The `setup/` folder is not installed under `~/.orca/software-factory/`, so run `setup/doctor.sh` from a clone of this repository, or run `orca-factory doctor` if you have installed the `orca-factory` command.
Every **Confirm:** step below is safe to run and changes no ticket, pull request or claim state, apart from the small side effects named here.
The small exceptions to read-only: `bin/watchdog.sh --dry` can append to `logs/factory.jsonl` and briefly takes claim locks, `bin/intake-pause.sh show` takes the intake pause lock and deletes an expired pause file, and the other dry sweeps such as `bin/remediate.sh --dry` also briefly take claim locks.
With more than one entry under `repositories` in `intake-policy.json`, set `FACTORY_PROJECT` to the Linear project name before any per-ticket or per-pull-request command below, for example `export FACTORY_PROJECT="My App"`.
Without it those commands, including `bin/claimctl.sh show <KEY>`, `bin/approval.sh <KEY> <PR>`, `bin/claimctl.sh set-field`, and `bin/lock.sh show pr-<N>` or `bin/lock.sh release pr-<N>`, exit 2 with `Set FACTORY_PROJECT`.
With a single repository the scripts select it for you, and sweeps and global locks (`install`, `merge-queue`, `e2e`, `capacity`) do not need it.
Stop and ask the owner for anything about money, model choice, limits, merge approval, security, production or priorities, and for any write outside claim state.

## Stop everything safely

Set `"enabled": false` in `intake-policy.json` to turn off the master switch.
Every sweep then only reports and starts no new work.
Run `bin/intake-pause.sh set <owner> <reason> <minutes>` to stop new intake while running stages, reviews, fixes and approved merges finish.
Read the live pause with `bin/intake-pause.sh show` (exit 0 live, 1 none) and clear it with `bin/intake-pause.sh clear`.
Turning the master switch off does not kill a worker already running and does not undo a merge that already happened.

## Files never edited by hand

- `CHANGELOG.md`: add an entry in `changelog.d/<TICKET>.md` instead.
- `tests/suite-weights.tsv`: run `scripts/refresh-suite-weights.sh` from a clone of this repository to refresh it, and a suite with no row gets the default weight of 60 seconds.
- `logs/factory.jsonl`: the scripts write this log.
- The lock directories under `state/locks/`: use `bin/lock.sh` to acquire, refresh or release a lock.
- The approval fields of a claim `state.json`: stage `awaiting-approval`, any recorded approved head, patch id or fingerprint, and `reviewApproved`, `botVerdict` and `botHead`, which only the factory scripts `bin/review-stage.sh`, `bin/approvals.sh`, `bin/merge.sh`, `bin/clear-approval.sh` and `bin/watchdog.sh` may write.

For the narrow, backed-up claim repair that is allowed, see [Claim repair](../playbook/health-sweep.md#repair).

## What you see

### Nothing is being picked up

**Confirm:** Run `setup/doctor.sh --offline` from a clone of this repository (or `orca-factory doctor --offline` if you have installed the `orca-factory` command) and `bin/intake-pause.sh show`, then run `./precheck-intake.sh; echo $?` where 0 means work exists, 1 means nothing to do and 2 means the precheck itself is broken.
Re-run the precheck under a minimal PATH with `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-intake.sh` because automations run with a minimal PATH.
**Fix:** Set `"enabled": true` in `intake-policy.json` and clear a pause with `bin/intake-pause.sh clear`.
Check that the ticket really carries `agent-ready` and none of the excluded labels, an excluded project or an excluded title prefix.
Check `bin/lock.sh show install` because an install in progress makes intake, health and ideas exit 1 on purpose.
**Stop and ask:** Stop and ask the owner if the precheck exits 2, if the ticket needs a label or priority decision, or if the install lock cannot be cleared safely.

### A ticket has been in one step for hours

**Confirm:** Run `bin/claimctl.sh show <KEY>` to read the stage, `stageStartedAt`, `onHold`, `attempts` and `dispatchId`, and run `bin/watchdog.sh --dry` to see what the watchdog would do.
**Fix:** Wait for the health sweep to act, and do not run `bin/watchdog.sh` or `bin/recover.sh` by hand.
These waits are not stalls: stage `awaiting-approval` never times out, an `onHold` claim with `overlapPr`, `overlapIssue` or `blockerIssue` waits for its blocker and is released by `bin/release-holds.sh`, and pending CI time does not count toward `limits.stageTimeoutMinutes` up to `limits.ciWaitMaxMinutes`.
**Stop and ask:** Stop and ask the owner before running `bin/watchdog.sh` or `bin/recover.sh` by hand: they act across all projects even with the master switch off and can stop a worker, release the claim, add `needs-human`, move the Linear ticket and relaunch paid workers, and a relaunch started from a terminal has no chat to receive its `worker_done`.
Stop and ask the owner before changing any limit or before releasing a claim by hand.

### A pull request is approved but not merging

**Confirm:** Run `bin/approval.sh <KEY> <PR>`, where exit 0 means approved and it prints how, exit 1 means no signal and exit 2 means a read failed, and run `bin/claimctl.sh show <KEY>` to check for stage `awaiting-approval`.
**Fix:** Check `merge.allowBotMerge` in the policy and `repositories.<name>.allowBotMerge` for the repository, because with bot merging off nothing ever merges the pull request and a person merges it by hand.
Check `merge.mode` and check that the approval signal is the label `merge-approved` or a comment that is exactly `/merge` from the owner after the pull request entered `awaiting-approval` (or the configured label and command).
Check `bin/lock.sh show merge-queue` and `bin/lock.sh show pr-<N>`.
A head change after approval voids it on purpose, and the factory asks again.
**Stop and ask:** Stop and ask the owner about merge approval, merge mode or bot merging settings, and about anything that needs a manual merge decision.

### The macOS test is pending or cut off

**Confirm:** Read the `tests macOS` commit status on the pull request head and read the `CI macOS` workflow run.
**Fix:** The full macOS run starts only when the `ci: macos` label is added; when the repository sets `preMergeStatus` to `tests macOS` and bot merging is allowed, `bin/merge.sh` adds that label inside the merge queue lock, while with bot merging off or `preMergeStatus` unset the owner adds that label by hand when the test is required.
A failed or cancelled `tests macOS` status is sticky, so the owner re-runs the `CI macOS` workflow on that head or removes and re-adds the label.
`bin/merge.sh` already removes and re-adds the label once automatically after half of `preMergeStatusWaitMinutes` when the status stays pending, so wait for that before adding another run on top of it.
**Stop and ask:** Stop and ask the owner before adding a second macOS run or changing the macOS workflow, and never merge with the macOS test missing, failed or cancelled.

### A review never arrived

**Confirm:** Run `bin/claimctl.sh show <KEY>` for `reviewWaitUntil`, `reviewRoute`, `botSentAt`, `botReplyAt`, `reviewApproved` and `reviewPostedHead`, and read the review comments on the pull request.
**Fix:** On the worker route `bin/recover.sh` relaunches the review stage when the claim has no live worker and no current approval.
On the bot route the automation running `bin/review-stage.sh check <KEY>` prints `FALLBACK` and records `reviewRoute` as `worker-fallback` when no bot reply arrives within `stageRouting.botReplyTimeoutMinutes`, and `bin/recover.sh` falls the route back and relaunches the review once past that timeout.
`merge.reviewWait` waits before parking a green, reviewed pull request for owner approval until the checks and bots it lists have settled, and at timeout it names the missing checks or reviews in the pull request comment and Linear message.
**Stop and ask:** Stop and ask the owner about model choice or any change to review routing or `merge.reviewWait`.

### A merge conflict

**Confirm:** Run `bin/remediate.sh --dry`, which prints `WOULD start` lines for pull requests it can fix, prints `WOULD ask the owner` when the fix rounds are used up, and changes nothing.
If it prints no `WOULD start` line, read the `report`, `skip` or `ok` line it prints for that pull request (for example no fixable blocker, a live worker, a held `pr-<N>` lock, attempts used up, an owner hold, or no free implementation slot) and follow that reason instead of forcing a fix.
**Fix:** When `--dry` prints `WOULD start`, the health sweep runs `bin/remediate.sh` each time and starts one `pr-maintenance` fix worker under the `pr-<N>` lock, counted against `limits.maxRemediationAttempts`.
Running `bin/remediate.sh` by hand starts fix workers the same way (across every project when `FACTORY_PROJECT` is unset), so prefer to let the health sweep run it.
Never force push and never resolve the conflict on `main`.
**Stop and ask:** Stop and ask the owner before force pushing, before editing `main` directly, before raising `limits.maxRemediationAttempts`, and for any conflict that touches production.

### A lock left behind by a crash

**Confirm:** Run `bin/lock.sh show <name>`, where exit 0 means held and not stale and exit 1 means missing or stale; the names include `claim-<slug>-<KEY>`, `start-<slug>-<KEY>`, `pr-<N>`, `merge-queue`, `e2e`, `install`, `capacity` and `intake-pause`.
**Fix:** A lock older than its max age is stale and is taken over automatically (the default is 90 minutes, and the short-lived `capacity` and `intake-pause` locks are acquired with 5), so wait first.
Release by hand with `bin/lock.sh release <name>` only after confirming no live worker holds it, through the claim's `dispatchId` and `orca orchestration worker-show --dispatch <id> --json`.
**Stop and ask:** Stop and ask the owner before releasing `install` or `merge-queue`, and before releasing any lock whose owner cannot be confirmed settled.

### A ticket marked needs-human

**Confirm:** Run `bin/claimctl.sh show <KEY>` for `ownerAskedAt`, `ownerAskBlocker`, `factoryReleaseReason` and `attempts`, and read the Linear comment the factory left.
**Fix:** For a claim the factory left with the owner (an owner ask: `ownerAskedAt` set, or `ownerAskCommentPending` true with the label delivered), removing `needs-human` from the Linear ticket while it is not Done or Canceled lets the next sweep's hand-back check clear `ownerAskedAt`, `ownerAskBlocker`, `ownerAskLabelPending`, `ownerAskCommentPending` and `factoryReleaseReason` and reset `attempts` to 0 so remediation resumes.
For a ticket released by `bin/watchdog.sh` or `bin/recover.sh` there is no owner ask, so the hand-back check does not clear its fields or reset `attempts`.
A factory-released pull request restarts in `bin/remediate.sh` while attempts remain, which removes the factory-added `needs-human` label from the ticket and pull request when the fix worker starts, and claiming a released ticket again with `bin/claimctl.sh claim <KEY>` resets `attempts` to 0.
A `security` label is never auto-remediated and always stays with the owner.
**Stop and ask:** Stop and ask the owner for any security label, for any ticket waiting on an owner decision, and before removing `needs-human` unless the cause is fixed.

### An update that failed

**Confirm:** Run `orca-factory update --dry-run` to see what would wait and what would change without writing anything, or without that command run `setup/update.sh --dry-run` from a clone of this repository.
Run `setup/doctor.sh` from a clone of this repository (or `orca-factory doctor` if you have installed the command) to check the install.
**Fix:** A failed upgrade restores its backup and prints the backup path and the one-line restore command.
The pause clears itself on exit, interruption or expiry, and `bin/intake-pause.sh clear` clears a leftover one.
A doctor FAIL exits nonzero without rolling back, so read the FAIL lines before changing anything.
**Stop and ask:** Stop and ask the owner before restoring a backup by hand or ignoring a doctor FAIL.
