# Playbook: installer

## Installer role
The Installer is a maintenance role, not a ticket-pipeline stage.
It carries one owner-approved merged fix from the template repository into the live factory at ~/.orca/software-factory.
Its SOUL.md is bots/installer/SOUL.md (installed copy bots-rendered/installer/SOUL.md), and its command is bin/install-fix.sh <PR or commit> [TICKET] run from the template checkout at that merged commit.
Template pull requests and main are tested on Linux, and a merge requires a passing full macOS run on the pull request head reported as the tests macOS commit status, so install only from a merged pull request whose tests macOS run passed: check the commit status on the pull request head commit or the CI macOS workflow run for that pull request, and stop when that run is missing, unfinished, cancelled or failed.
The target defaults to ~/.orca/software-factory and SF_TARGET overrides it for tests.

Owner approval mirrors the merge gate.
Each install needs the owner's Linear label install-approved on its per-install ticket, and the label install-approval-required blocks the install until the owner removes it.
The installer reads Linear labels only and never adds install-approved itself.
Pass the ticket as the second argument or set INSTALL_TICKET.
For a PR, the installer may take the ticket from the PR branch name only when the branch names exactly one ticket; it never reads the PR title, PR body or a commit message for the approval ticket.
A PR ticket must be linked to the PR: the PR URL must appear in the Linear issue's attachments (read with orca linear issue <TICKET> --attachments --json).
The installer records the approved head SHA in state/install-approvals/<TICKET>.json and refuses when the PR or commit head SHA differs from that record or when the same ticket is reused for a different PR or commit.

Runbook and checklist:
1. Safety gate: take the atomic state/locks/install lock for the whole install and refuse while bin/claimctl.sh active all reports any implementation or idea claim, or while bin/lock.sh show reports a held lock for e2e, a fresh settings lock, any per-repository merge-queue-<slug> (or a legacy merge-queue) found under state/locks/merge-queue* or any per-PR lock under state/locks/pr-*.
   The logical merge-queue name maps to this repository's merge-queue-<slug> lock, and the scan covers every merge-queue* directory so an install refuses while any repository is merging.
   The scan judges each on-disk lock name itself (lock.sh show-dir) with no project selected, and any lock state that cannot be read counts as held.
   The settings lock is judged with its 5 minute max age, matching bin/settings.sh.
   Re-check claims and locks immediately before setup/init.sh upgrade.
   The scan skips a record that is gone when it is read, blocks on a record that exists but cannot be read, and blocks on a `state/running` folder that cannot be listed or searched, naming it.
   The install also refuses while any recorded factory script is running, naming the script, including one that starts before the upgrade.
   It checks the script records whatever scan mode the compatibility numbers choose, including when the fix changes `bin/lib.sh`, at the first gate and again just before the upgrade.
   That refusal happens before any file changes, prints no failed upgrade or rollback and leaves the live factory untouched.
   The install lock is released by an EXIT trap.
   New pr-<N>, merge-queue, merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock acquisitions refuse while the install lock is held, so another actor cannot start during the upgrade, checks or rollback.
   Never release another actor's claim or lock; wait until the factory is idle.
2. Approval gate: confirm the owner added install-approved and removed install-approval-required on the install ticket, confirm the linked PR URL in the ticket's attachments, and confirm the recorded approved head SHA matches.
3. Resolve the fix: for a PR, gh pr view and git fetch give the changed files.
   For a merged PR whose head is already an ancestor of the base branch, use the recorded merge commit and its pre-merge parent, or the forge changed-file list; the merge-base..head diff remains valid for open and squash-merged PRs.
   For a commit, use its parent diff.
   Only installer-owned files are allowed: scripts under bin/, shim/, prechecks/, docs/PLAYBOOK.md and docs/playbook/, prompts, scorers, rendered bots (bots-rendered/) and ofs/.
   Anything outside that set is refused; fix the scope or install by hand.
4. Backup: the command copies every changed live and snapshot file and the prior snapshot/manifest.json into backups/install-<UTC-stamp>/ preserving relative paths, creating the snapshot backup folder even for a fix that only adds new files.
5. Apply only that fix: re-render only the affected files through the setup/init.sh upgrade path, never a blanket copy.
   The staged forge helpers are only there to run setup/init.sh and are excluded from the upgrade file set unless the fix selects them.
6. Test: the template test suites (tests/*-suite.sh) and local checks must pass.
   Each template suite runs through bin/with-check.sh with FACTORY_SF set to the target, removes FACTORY_SF for the suite itself with env -u FACTORY_SF, writes the suite output to a log file inside the wrapped command, and keeps the last 20 lines on failure so the queue waiting line stays visible.
   The install lock is refreshed while the install runs, including while a template suite waits in the check queue, so a long wait does not make it stale.
   Every other local check runs as bin/with-check.sh -- <command>, with bash -c for a compound command.
7. Dry-run the sweeps: bin/watchdog.sh --dry, bin/recover.sh --dry, bin/approvals.sh --dry, bin/release-holds.sh --dry, bin/remediate.sh --dry, and run every precheck-*.sh.
   Exit code 0 or 1 is fine; exit 2 means broken and fails the install.
8. On any failure the command restores the backup automatically, prints the one-line rollback command and exits nonzero.
   On success it prints the backup path and the same one-line rollback command.
   Report both on the ticket and in the Installer bot channel.

The installer never changes intake-policy.json, logs/ or the owner's bot folders under ~/.orca/bots/.
It writes only the install lock under state/locks/ and its approval record under state/install-approvals/.
The merge gate still uses the PR label merge-approved or the /merge comment; the install and merge approvals are separate.

## Intake pause and one-command update
`orca-factory update` (or `setup/update.sh` from the template checkout) pauses new intake, waits for running work, takes the install lock and checks again, backs up the files the upgrade will change, runs `setup/init.sh upgrade`, runs `setup/doctor.sh` and turns intake back on.
`--dry-run` shows what it would wait for and what would change without writing anything; `--timeout-minutes` defaults to 120 and gives up without changes after that limit; a real run needs a terminal or `--yes`.

The pause lives in `state/intake-pause.json` with an owner, reason and expiry, managed by `bin/intake-pause.sh set OWNER REASON MINUTES`, `show`, `active` and `clear [OWNER]`.
It never changes `intake-policy.json` `enabled`, because `bin/merge.sh` needs `enabled` true to finish running work.
`bin/claimctl.sh claim`, `bin/idea-claim.sh`, `precheck-intake.sh` and `precheck-ideas.sh` refuse or skip while a live pause exists; approvals, health, stages, reviews, fixes and approved merges keep running.
An expired pause clears itself on the next read, a pause owned by somebody else is never cleared or overwritten, and a failed upgrade restores the backup and prints the restore command.
On the first upgrade from an install that predates `bin/intake-pause.sh`, the old gates ignore the pause, so new claims can still start and extend the wait; the install lock is rechecked before the upgrade, so replacing files still waits for that running work.

## Changing an allowed setting

`bin/settings.sh show --json` reads the four allowed settings and `bin/settings.sh set --json --key KEY [--repo SLUG] --old VALUE --new VALUE` changes one with a lock, a backup, a policy check and one rename.
The output contract is in [SETTINGS-JSON.md](../SETTINGS-JSON.md).
Changes stay off until `dashboard.actions.settings` is the JSON value `true`, `allowBotMergeLocked` true refuses that repository's merge change, and turning on bot merging needs global bot merging and `onApproval` mode.
Lowering a limit stops no running work, and the policy check lives in `bin/validate-policy.sh` with `setup/validate-policy.sh` as its wrapper, so install this change with the normal update rather than `bin/install-fix.sh`.

## Factory report
`orca-factory report` writes one local markdown file with allowlisted facts about this machine and this install: versions, the doctor result, policy switches and limits, claim counts by stage and hold kind, and recent error categories.
It leaves out repository names, ticket titles and text, people's names, emails, home folder paths, links, prompts and worker output, and replaces anything outside the field allowlist with neutral placeholders.
It uploads nothing and prints the file path with a reminder to read the file before sharing it.
It refuses to write the file when the existing secret check matches the draft or when a private value from the policy would appear in it.
