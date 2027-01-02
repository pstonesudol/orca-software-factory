# Guide: merge

## Merge mode choices

| Choice | Policy | What the bots do |
|---|---|---|
| auto | `merge.mode` auto, `merge.allowBotMerge` true, repository `allowBotMerge` missing or true | Squash merge once every `merge.requires` condition holds (CI green, review comment APPROVED for the latest head, no unresolved threads, no changes-requested review still standing from any reviewer other than the factory account, no conflicts, no `needs-human` or `security` label). |
| onApproval | `merge.mode` onApproval, `merge.allowBotMerge` true, repository `allowBotMerge` missing or true | Stop at a green, reviewed PR/MR (claim stage `awaiting-approval`). Merge only after the owner adds the `merge-approved` label or comments exactly `merge.approval.command` (`/merge` by default on GitHub, a plain word by default on GitLab). Approval survives base-only updates while the PR's own change keeps the same patch id, changed files, hunk count and order and file mode headers (including a new file's own mode); the @@ section context text is ignored because a base edit above the hunk can change it, and the base-window check remaps every hunk's old start line through the base's actually edited line spans in the base's own commits, even when the raw hunk headers are unchanged, to confirm it equals the new start line; with no base movement the exact hunk line numbers must also match, and a hunk moved in a file the base did not touch, or a shift not produced by the base's own edits at those positions, voids the approval. A malformed or truncated base hunk whose body line counts do not match its header is never trusted: its whole header old range is treated as edited and an overlap voids the approval. Before giving up with `patch id differs` or `patch shape differs`, a new head that is only a clean, automatic merge of the base branch into the approved head keeps the review and the approval with the reason `clean merge of the base branch, no new code`; every commit on the first-parent line from the approved head to the new head must be a two-parent merge whose second parent is on the base branch, merge without conflict under `git merge-tree --write-tree`, and produce the tree the merge commit actually has, while anything else (another commit, a conflict, a different tree, a rebase, a force push, a missing object, a git older than 2.38 or a failed read or fetch) voids as today, checks must still pass on the new head, every other merge condition is unchanged, and GitLab, which rebases instead of merging, never matches. Per ticket, the Linear label `merge-approval-required` forces this and `auto-merge-ok` forces auto. |
| bots never merge | `merge.allowBotMerge` false, or repository `allowBotMerge` false | The bots open and maintain the PR and report it ready. A human merges. This is the default and needs no carve-out. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/merge-approval.dark.svg">
  <img alt="The PR is green, reviewed and waiting. The owner approves it. The factory updates the branch and checks CI, review and diff again, then either squash merges or, if the diff changed, asks for approval again." src="../assets/merge-approval.light.svg" width="420">
</picture>

[Static view: what happens at merge approval](../assets/merge-approval.still.svg)

Each repository under `repositories` may also set its own `allowBotMerge` (true or false).
Both the global switch and the repository value must allow a merge, so a repository can be stricter than the global switch, never looser.
A missing repository value follows the global switch, so existing policies work unchanged, and any unreadable or invalid value means no merge.
With the global `merge.allowBotMerge` off, or the repository's own `allowBotMerge` false, the factory never merges: `bin/merge.sh` checks the policy before every merge and stops at the ready-for-approval step instead.
A repository set to false still builds, reviews and readies the PR, then stops and says the owner merges by hand; `merge-approved`, `/merge` and the ticket label `auto-merge-ok` do not override it, and a policy change during the wait counts on the next check.
A PR merged by hand in a forbidden repository still finishes its ticket.
With bot merging off, `bin/merge.sh` never starts the optional `preMergeStatus` run (it never adds the label), so once `tests macOS` is required the owner must add the `ci: macos` label to the pull request by hand before merging.
Setting `preMergeStatus` in the running policy and adding `tests macOS` to the required checks in branch protection are both owner actions, not part of the example policy.
See [the pre-merge test guide](pre-merge-test.md) for the optional extra Mac or Windows test, the policy keys and example workflows.

Rebuild it with `bash docs/assets/build-merge-approval.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0).
It regenerates the three SVGs from docs/assets/src/merge-approval.ofk.

If your global agent instructions say agents must never merge, add a narrow carve-out for the first two choices.
Wording used here:

> Exception (approved by the owner on <date>): Software Factory.
Bots run from ~/.orca/bots may merge a pull request in <github-owner>/<repo> only when ~/.orca/software-factory/intake-policy.json has merge.allowBotMerge true, the repository's own allowBotMerge is not false (a missing repository value follows the global switch; both must allow a merge, and an unreadable or invalid value means no merge), the policy's enabled flag is true, and every condition in merge.requires holds.
Squash merges only.
When the policy sets merge.mode to onApproval, or the ticket carries the Linear label merge-approval-required (and not auto-merge-ok), a bot may merge only after the owner approves by adding the PR label merge-approved or by commenting exactly /merge on the PR.
Auto-merge and bypassing branch protections remain forbidden.
This exception applies to nothing else.

## Merge modes and owner approval

`merge.mode` in the policy is `auto` (merge as soon as every `merge.requires` condition holds) or `onApproval`.
A Linear label per ticket overrides it: `merge-approval-required` forces `onApproval`, `auto-merge-ok` forces `auto` (if both are present, `onApproval` wins; if the labels cannot be read, `onApproval`).
Create both labels in the team, and the two PR/MR labels below in the repository, before using the mode.

In `onApproval` mode the bot does everything up to a green, reviewed, conflict-free PR or MR, then stops.
It adds the label `awaiting-merge-approval`, comments on the PR/MR and the Linear issue, and leaves the claim in stage `awaiting-approval` (no watchdog timeout; it holds a concurrency slot).
Bots push as the owner, so a GitHub "Approve" cannot be used, and GitLab's own approval feature is not used either.
The owner approves by adding the `merge-approved` label or by commenting exactly `merge.approval.command` on the PR/MR (`/merge` by default on GitHub, a plain word such as `factory-approve` by default on GitLab; see "Forge layer" in [guide/forge.md](forge.md) for why).
`bin/approvals.sh`, run at the start of every sweep, detects the signal, re-verifies every condition on the latest head, updates the branch, re-tests, squash merges, marks Linear Done and releases the claim.
Approvals are carried over only when the diff changed because the base branch moved underneath the PR/MR and the base branch's own history confirms it: the PR's own change (merge-base..head) must keep the same patch id (`git patch-id --verbatim`), the same changed files, hunk count and order and file mode headers (including a new file's own mode); the @@ section context text is ignored because a base edit above a hunk legitimately changes it, as happened on pull request 74, and hunk positions are proven separately by the base-window check.
That check reads each head's merge-base against the current base branch; if both merge-bases are the same commit, the exact unnormalized hunk headers (line numbers included) must also match, and if they differ, the base branch's own diff between them must explain each hunk's new start line by remapping the old start line through the base's own edits in that file, even when the raw hunk headers are identical.
Each base hunk's edited old-line span is derived from its body (the first and last edited old line, with an insertion counted as the gap just before the old line it precedes), so a PR hunk whose start line lies in a base hunk's unchanged leading or trailing context is remapped by the offset accumulated before it; only a base edit whose edited span actually covers the PR hunk's start line is an unexplained overlap.
A base hunk whose body old or new line counts do not match its header is malformed or truncated and is never trusted: its whole header old range is treated as edited, so an overlap voids.
Every file whose raw hunk line ranges moved must also appear in the base branch's own changed-file list between the two merge-bases, so a hunk moved in a file the base did not touch, or a shift not produced by the base's own edits at those positions, voids the approval.
When all checks pass, the review approval is carried over, the owner's approval is kept, and the PR or MR merges.
If the PR's own change differs, or the patch id or structural shape is missing or cannot be computed, or the base-window check fails, the approval is void and the owner is asked again; the log line and the PR/MR comment name the reason (patch id differs, patch shape differs, hunk headers changed with no base movement, base did not touch `<file>`, hunk position not explained in `<file>`, compare refused, or a missing or unreadable fingerprint).
Before giving up with `patch id differs` or `patch shape differs`, the factory also checks whether the new head is only a clean, automatic merge of the base branch into the approved head: every commit from the approved head to the new head on the first-parent line must be a two-parent merge whose second parent is on the base branch, each one must merge without conflict (`git merge-tree --write-tree`), and the tree git would write must equal the tree the merge commit actually has.
When that holds, the review and the approval are kept and the reason `clean merge of the base branch, no new code` is logged.
Anything else (another commit, a conflict, a different tree, a rebase, a force push, a missing object, a git older than 2.38 or a failed read or fetch) is treated exactly as today and never counts as the same, checks must still pass on the new head, every other merge condition is unchanged, and GitLab, which rebases instead of merging, never matches.
If a merge-base, the base's changed-file list or the base's own diff cannot be fetched after retries, or that diff cannot be parsed, `merge.sh` exits 6 and keeps the approval for the next sweep instead of voiding it or merging.
The one exception: if the diff of the owner-approved head itself can never be read (force-push or rebase made it unreachable), that is not transient, so it voids the approval instead of retrying forever.
When a pr-maintenance fix or other automatic push changes the PR or MR's own code, `bin/clear-approval.sh <KEY> <PR>` runs immediately after the push and before the PR or MR goes back to code review: it voids the recorded code review (sets `reviewApproved` false and posts a comment that the earlier review is void and a new review is needed) as well as clearing the owner's approval, removes `merge-approved` and restores `awaiting-merge-approval` in one forge call (`cr_label_swap`, never a separate remove and add) and refreshes the awaiting baseline, and its clearance comment and log name the same reason.
`bin/merge.sh`'s own void path at the approval re-check uses the same single-call swap.
A push that leaves the PR or MR's own change unchanged, whether only a branch update was added or only the base branch moved, keeps both the review and the approval.
Bots never add `merge-approved` and never post a comment that is only the approval command.
The owner can also record approval from the dashboard through `bin/owner-approve.sh`, which is off unless `dashboard.actions.approve` is true.
That command only adds the `merge-approved` label after checking the switch, the claim and the head and diff the dashboard showed, and it never merges.
Bots must never run `bin/owner-approve.sh`.

### Waiting for automated reviews (`merge.reviewWait`)

`merge.reviewWait` is optional, either globally under `merge` or per repository under `repositories[name]` (the repository value wins).
Shape: `{"checks":["Claude review"],"bots":["chatgpt-codex-connector[bot]"],"maxMinutes":20}`.
With no `reviewWait` the behaviour is unchanged.
`setup/validate-policy.sh` checks the shape and `setup/doctor.sh` shows the effective value per repository.

Before `bin/merge.sh` parks a green, reviewed PR for owner approval, it waits until every listed check has completed on the current head (`pass`, `fail` or another terminal state, and no newer pending run of that check is still present) and every listed bot has submitted a review (any state) whose commit is that head.
A listed bot also counts as done when any comment by that account has, as its last `codex-review-state:v1` line, `status` `completed` for the current head, or when a comment by that account created after the head push carries the Codex usage-limit answer (`You have reached your Codex usage limits for code reviews`) (logged).
That comment only ends the wait and is never an approval: open review threads still block the merge.
None of these counts: a comment by another account, a comment for another commit, a comment still running, an unparsable comment, or a comment that only discusses usage limits and is not that answer.
The head also counts as settled once `maxMinutes` have passed since it was pushed; the push time comes from the repository activity feed, falling back to first observation when it cannot be read, never from the commit's own date, so a commit made offline or pushed late still gets the full window.
While it is not settled the PR is not parked: the claim keeps its stage, nothing is marked needs-human, no label or comment is posted, and `bin/merge.sh` exits 7 (`bin/watchdog.sh` reruns it on every health sweep while `reviewWaitUntil` is set, so a review landing mid-window parks at once without charging an attempt or releasing the claim; the deadline is pinned per head so rechecks cannot extend it; `bin/recover.sh` skips the claim).
A non-wait failure from `bin/merge.sh` and a successful merge (exit 0) clear the wait fields so normal recovery and stale-claim handling resume; if the owner approves during the wait and `bin/watchdog.sh`'s rerun merges successfully, the next recovery sweep finishes the claim rather than leaving it in stage `merging` with stale wait fields.
On timeout `bin/merge.sh` parks the PR anyway, and both the PR comment and the Linear message name each missing check or review and any GitHub read error that prevented settling.
Read errors count as not settled and then as a timeout with the reason given, so they never block forever.

The wait applies only to the parking step.
Findings posted during the wait go through the existing paths: unresolved threads go to pr-maintenance, and a formal CHANGES_REQUESTED review is handled by DEV-263.
An approved PR, including a base-only update that keeps the approval, never waits again.
On GitLab `reviewWait` is ignored with a log line.

Rollout: the template repository ships with `reviewWait` unset.
Set it for the running orca-software-factory policy only after the owner approves; leave pdcdemscheckin and honeysummer unset until asked.

### CI wait limits in the merge queue (`merge.ciTotalWaitMaxMinutes`)

`bin/merge.sh`'s wait for the required checks on the new head uses two limits.
The ordinary CI timeout is 40 minutes of time during which at least one required check is actually running or stuck; time while every unfinished required check is only waiting for a machine does not count toward it, so a required job that stays queued past 40 minutes no longer fails the merge.
On GitHub a run counts as queued when its status is `QUEUED` or `REQUESTED`; `IN_PROGRESS`, `WAITING`, `PENDING`, `EXPECTED` and a missing status are not queued.
On GitLab a job counts as queued when its status is `pending` or `waiting_for_resource`; `created` (which can also mean the job is waiting for an earlier stage rather than a runner), `preparing`, `running`, `scheduled` and `waiting_for_callback` are not queued.
A name with both a queued run and a running run is treated as running, so a queued sibling never shelters an active or stuck check from the 40 minute clock.

`merge.ciTotalWaitMaxMinutes` is an optional global setting under `merge` that caps the whole wait, including queued time.
It defaults to 60 minutes when missing, null, non-numeric, fractional or below 1, and a value smaller than the 40 minute active timeout never shortens today's wait.
When the total limit ends the wait while the required jobs are still queued, the failure message says `CI queue timeout after <N> minutes: required jobs never got a machine` and names the checks instead of the usual `CI timeout` message, and the pull request still ends as needs human as before.
`setup/validate-policy.sh` fails when the value is present and not a whole number of at least 1, and warns when it exceeds `limits.ciWaitMaxMinutes` (default 60): the watchdog stops heartbeating and releases a claim once pending CI passes that limit, so a total wait longer than it would be cut short by the watchdog rather than ending with the queue timeout message.

Two rules for the owner's part:

- The lead may repair claim state without asking only through `bin/claimctl.sh` where it can express the repair (a raw edit of `state.json` only when it cannot), after confirming no worker is live on that claim (check `dispatchId` and confirm with `orca orchestration worker-show --dispatch <dispatchId> --json` that the worker is settled) and no other sweep is mid-write on it (for example, the claim's `updatedAt` is not from the last few seconds); the `claim-<PROJECT_SLUG>-<KEY>` lock does not exclude `bin/claimctl.sh`'s set-stage, release, heartbeat, set-field and skip, which do read-modify-write without taking it (for example, `bin/watchdog.sh` calls the unlocked release command), so holding that lock does not protect a raw edit.
  The lead backs the file up next to it as `state/claims/<slug>/<ISSUE>/state.json.bak-<timestamp>`, appends a line to `logs/factory.jsonl`, and tells the owner afterwards.
  For re-claiming a released or done ticket, the lead calls `bin/claimctl.sh claim <KEY>` directly and does not take the `claim-<PROJECT_SLUG>-<KEY>` lock first: the command acquires that same lock internally and exits 1 if it cannot.
  This covers claim state only: never the policy, the scripts, approval labels or merges, and never approval-related fields (stage `awaiting-approval`, any recorded approved head or patch-id/fingerprint, or the review record such as `reviewApproved`, `botVerdict`, `botHead`), which still go through the scripts (`review-stage.sh`, which sets `reviewApproved`, `botVerdict` and `botHead`, and `approvals.sh`/`merge.sh`/`watchdog.sh`, which handle the awaiting-approval stage).
- The lead asks the owner for an action only when work is blocked on the owner's decision.
  Offers and ideas go in the normal report, not as action items.

## Batch merges (`merge.batch`)

Batch merging lets the factory take two or more approved, ready pull requests of one repository, build one temporary branch from the base branch, run the required checks once on that branch, and then squash merge each pull request separately so every ticket keeps its own commit on main.
It is off by default with `"batch": {"enabled": false, "maxSize": 5}` under `merge`, and a repository's `repositories.<project>.batch` object replaces the whole global object when present.
The optional `checksRe` and `requiredCheckCount` keys inside a batch object override the repository's own values for the batch run only, for repositories whose required checks include contexts that only a pull request can report.
Batching is GitHub only and GitLab logs one line and never batches.
Every pull request still needs its own review, passing checks, no unresolved review threads, no changes-requested review, no blocking label, recorded review approval, the owner's approval signal and matching approval diff fingerprints before it enters a batch.
A candidate whose claim carries a live or unreadable `startInProgress` mark is left out of the batch without touching the claim, and before any kept claim moves to stage merging the same check discards the batch so no claim moves with a live or unreadable mark; an interrupted or stopped batch also leaves the claim of a member it cannot reset to merge-queue unchanged for the next sweep.
Its merge state must also be `clean` or `behind`, with `unknown` retried a few times first; any other state leaves the candidate out for the single path and logs the state.
A failed, empty or malformed read of the ticket's labels from Linear is an API error to retry, never "no blocking label", in both the batch and the single merge path.
A batch starts only while the base branch is reported as `loose` by `cr_base_strict`.
While the base branch still requires branches to be up to date, batching stays off with the log line `batching off: <base> still requires branches to be up to date`, and when the rule cannot be read it logs `batching off: <base> could not be read`; either way single merges work as they do today and nothing in this feature changes the branch rule.
`cr_base_strict` treats the rules endpoint as loose only for a readable array without strict, and classic protection as loose only for a readable non-strict object or a 404 whose message is `Branch not protected`; a plain 404 or any other error stays unknown, and strict on either endpoint wins.
The repository needs CI to run on pushes to `factory/batch/**`, because `bin/merge-batch.sh` builds on the unwatched `factory/batch-build/<slug>-<epoch>-<pid>` prefix and then creates the watched `factory/batch/<slug>-<epoch>-<pid>` branch at the finished build tip so exactly one run starts on the complete batch.
The `<epoch>-<pid>` suffix carries the batch process id, so two runs of one repository never share a temporary branch name and a delete cannot hit another run's branch.
The batch check wait reads both check runs and commit statuses of the batch commit, including the newest status per context, and a failed read of either fails the wait instead of passing or returning an empty list.
Approved pull requests are ordered oldest approval first by the `merge-approved` label event time, falling back to the claim's `awaitingSince`, and capped at `maxSize`.
The batch tries the repository's merge queue lock only when `mq_next` picks one of its own waiting entries, as the single merge path does, including fresh peer handling, the wake grace window and the forced and `maxPassOvers` rules, with the same wait limit, and after taking the lock it records one merge queue turn for the lead.
The lock uses the normal owner form `merge-<lead key>-pr<lead PR>-<pid>` with the first pull request of the batch as the lead, keeps that name until the batch ends even if the lead is dropped later, and the batch's queue entries count as alive while the `merge-batch.sh` process with their PID runs, so `status.sh --json` keeps a non-null `mergeLine` during a batch with the lead merging and the other members in the line and other repositories' lines unchanged.
A candidate left out by a conflict, a verification failure or `maxSize` is released and started on the normal single path once the batch finishes with exit 0, 2 or 9 and has released the merge queue lock, while a busy candidate is left alone because another process holds its lock; exit 8 starts nothing itself because the caller starts every candidate.
When the batch checks fail or a later check of main or any batched pull request shows a change, the batch merges nothing, deletes both temporary branches, releases its locks and starts today's single path for the candidates, so a bad pull request stops alone.
During a gated batch wait, open review threads are read every 180 seconds (FACTORY_THREAD_POLL_SECONDS overrides the interval for tests), and an unreadable thread read for one member is logged while the other members are still read and the wait continues.
When a new unresolved thread blocks one or more kept members of a gated batch, only those members are left out and reported with NEEDS HUMAN under their own ticket keys, their locks and queue entries are released at once so repair does not wait for the group, they are never marked dropped or started on the single path, and their claims keep their stage.
The batch cancels this group's macOS run when it is still pending on that batch commit, deletes both temporary branches, keeps its queue lock and builds the next round with a fresh base tip and a -rN suffix after the PID when two or more members remain, while fewer than two remaining members discard the batch with exit 9 so the single path starts the remaining member.
A conflict in a later round that leaves fewer than two members also discards with exit 9 and never exit 8.
Each pull request is then squash merged pinned to its verified head; if a merge call fails or does not complete, the pull request is read again and counts as merged if it did merge after all.
A merge whose state is really read as open or closed is not merged, while one whose state still cannot be read after the polls and the re-read is unknown, for a successful and for a failed merge call.
When a merge call fails and the re-read shows the pull request open with an unchanged head and the base tip is still what this batch left there (`BASE_TIP` before the first merge, otherwise the merge commit of the previous member), the batch waits briefly (`GH_TRY_FAST=1` skips the wait) and calls the merge once more pinned to the same head; every other case, and a second refusal, stops as today, and an unknown state is never retried.
On an unknown member the batch stops the loop, never calls it open or not merged and never starts it on the single path, leaves its claim where `bin/recover.sh` picks it up on a later sweep, gives one NEEDS HUMAN output, one log line and one Linear comment naming it unknown and saying the base branch may hold an untested part of the tested group, and exits 2 even when no member merged.
Members already merged get the existing partial report and are finished (`bin/finish.sh`), and members never tried whose state is open go to the single path as today.
If only part of the tested group was merged without an unknown member, the batch reports NEEDS HUMAN in its output, logs it and comments once per merged ticket in Linear that only part of the tested group was merged so that combination on the base branch was not tested, still finishes the merged tickets, starts the single path for the rest and exits 2; when none was merged it keeps the exit 9 fallback.
On INT, TERM or HUP once the merges have started, the batch reads the real state of every tested member and uses the same unknown handling, including the NEEDS HUMAN report, log line and Linear comment when no other member is known to be merged; a member whose state cannot be read is never called merged or open and is never started on the single path.
If only part of the tested group merged it gives the same partial-batch report as a refusal, finishes the merged tickets and starts the confirmed open ones on the single path while keeping the signal's exit code; when every member merged it runs the same tree comparison as the normal end of the run, with the same output, comments and finishing, once, reading the trees before the temporary branches are deleted, and still keeps the signal's exit code; it deletes the temporary branches and releases its locks as before, reports nothing when none merged and none is unknown and never reports twice.
After every pull request in the batch merged, the factory compares the tree of the new base tip with the tree of the tested batch branch, finishes the merged tickets either way, and on a difference logs NEEDS HUMAN, comments once per ticket in Linear and exits 2.
If the tip or tree cannot be read after the retries, the batch treats it like a difference: it reports NEEDS HUMAN in the output and log, comments once per ticket that the comparison could not be made, finishes all merged tickets and exits 2.
The temporary branches are deleted in every case, and a failed delete is retried with the normal retry helper.
When a branch is still there after the retries, one output line and one log line name it and say `bin/cleanup.sh` removes it later, without changing the exit code.
`bin/cleanup.sh` takes the repository's merge queue lock without waiting only when a leftover `factory/batch/*` or `factory/batch-build/*` branch exists, and releases that lock on every exit.
While cleanup holds that lock with the owner `cleanup-orphan-<pid>`, `bin/status.sh --json` still reports the repository's merge line instead of null.
Cleanup deletes nothing when the lock is held or when the branch listing fails, and prints and logs a failed listing while continuing its other work.
`setup/doctor.sh --offline` passes `--offline` to `setup/validate-policy.sh` and `bin/validate-policy.sh`, which skips the base branch rule probe and prints one WARN line that the rule was not checked because of offline mode; without `--offline` nothing changes.
A dry run of `bin/cleanup.sh` takes no lock and deletes nothing.
After the owner switches the up to date rule off, a merge by hand is no longer forced to retest, while single merges by the factory still require an up to date, tested branch and still update and retest before merging.
GitHub's own merge queue is not available on a repository owned by a personal account, and the factory does not switch it on; it would replace this feature if the repository ever moved to an organization, at the cost of `merge_group` support, one merge method and the factory's own approval gates.

## Testing ready changes while they wait for approval (`testWhileWaiting`)

With `testWhileWaiting` true inside the effective batch object, `bin/early-batch.sh` tests reviewed green pull requests before the owner approves them.
It starts only when the merge line and test machines are idle, there are at least two ready reviewed green pull requests, the base branch rule is loose and the forge is GitHub.
It builds `factory/batch/early-<slug>-<epoch>-<pid>` with up to five ready changes and records what it tested under `state/early-batch/`.
When approved work takes the merge-queue lock it cancels a trial in progress at once, including a trial in another repository.
A changed member, a changed base or a changed candidate list voids the result.
When the owner approves exactly the tested set on the same main tip, `bin/merge-batch.sh` adopts the recorded commit and still re-verifies approval, review, checks and heads before merging.
Any other case uses the normal batch or single path.
Turning the key off voids an existing trial on the next tick.
