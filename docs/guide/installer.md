# Guide: installer

## Installer role

The Installer bot is a maintenance role, not a pipeline stage.
It carries one merged fix from this template repository into the live factory at `~/.orca/software-factory` with `bin/install-fix.sh <PR or commit>`, run from the template checkout at the merged commit.
Pull requests and `main` are tested on Linux, and a merge requires a passing full macOS run on the pull request head, reported as the `tests macOS` commit status.
Install only from a merged pull request whose `tests macOS` run passed (inspect the status on the pull request head commit or the `CI macOS` workflow run for that pull request); the squash merge put that tested tree on `main`.
The script does not check this itself.
Copy `bots-rendered/installer/SOUL.md` into its `~/.orca/bots/` folder like the other bots.

The owner approves each install on its Linear ticket by adding the label `install-approved`; the label `install-approval-required` blocks the install until the owner removes it.
The Installer only reads Linear labels and never adds `install-approved` itself.
Pass the ticket as the second argument or set `INSTALL_TICKET`; for a PR only the branch name may supply it, and the PR URL must appear in the ticket's Linear attachments.
The approved head SHA is recorded in `state/install-approvals/<TICKET>.json` and a different head is refused.
The command takes the atomic `install` lock for the whole run, refuses while any implementation or idea claim is active or while any repository's `merge-queue-<slug>` lock (or a legacy `merge-queue` lock), the `e2e` lock, a fresh `settings` lock or any per-PR lock is held, and new pr-<N>, merge-queue, merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock acquisitions refuse while that lock is held, backs up every changed file and the prior manifest under `backups/install-<UTC-stamp>/`, applies only the installer-owned files of that fix through `setup/init.sh upgrade`, runs the template tests, dry-runs the sweeps and prechecks, and restores the backup on any failure.
The scan skips a record that is gone when it is read, blocks on a record that exists but cannot be read, and blocks on a `state/running` folder that cannot be listed or searched, naming it.
It also refuses while any recorded factory script is running, naming the script, before it changes any file and without a rollback, including when one starts before the upgrade.
It checks the script records whatever scan mode the compatibility numbers choose, including when the fix changes `bin/lib.sh`, at the first gate and again just before the upgrade.
It prints the backup path and a one-line rollback command on success and after a failure that changed files; a refusal before any change prints neither.
It never touches `intake-policy.json`, `logs/` or the owner's bot folders.
See `playbook/installer.md`, "Installer role", for the full checklist.

## Intake pause and one-command update

To update the live factory without watching for a quiet moment, run from the template checkout:

```bash
setup/orca-factory.sh update --dry-run
setup/orca-factory.sh update
```

`update` (also available as `setup/update.sh`) pauses new intake, waits for running work to finish, takes the `install` lock and checks for running work again, backs up the files the upgrade changes, runs `setup/init.sh upgrade`, runs `setup/doctor.sh` and turns intake back on.
`--dry-run` shows what it would wait for and what the upgrade would change and writes nothing.
`--timeout-minutes` defaults to 120, and after that limit the command gives up, changes nothing and names what blocked it.
`--poll-seconds`, `--reason` and `--offline` adjust polling, the recorded reason and doctor's offline mode.
A real run needs a terminal or `--yes`, so an automation cannot install on its own.

The pause is its own flag at `state/intake-pause.json` with an owner, a reason, a set time and an expiry, separate from `intake-policy.json`; `enabled` is never set to false, so running stages, reviews, fixes and approved merges keep working.
`bin/claimctl.sh claim`, `bin/idea-claim.sh`, `precheck-intake.sh` and `precheck-ideas.sh` obey it, and the intake and idea sweep prompts tell their bots to stop while it is live.
`bin/intake-pause.sh set OWNER REASON MINUTES`, `show`, `active` and `clear [OWNER]` manage it.
An expired pause clears itself on the next read, a pause owned by somebody else is left alone, and the pause expires automatically after the timeout plus a margin if a run is interrupted.
A failed upgrade restores the backup and prints the backup path and restore command; a doctor FAIL exits nonzero without rolling back.
On the first upgrade from an install that predates `bin/intake-pause.sh`, the old gates ignore the pause, so new claims can still start and extend the wait; the install lock is rechecked before the upgrade, so replacing files still waits for that running work.

## Changing an allowed setting

`bin/settings.sh show --json` reads the four allowed settings and `bin/settings.sh set --json --key KEY [--repo SLUG] --old VALUE --new VALUE` changes one of them with a lock, a backup, a policy check and one rename.
The output contract is in [SETTINGS-JSON.md](../SETTINGS-JSON.md).
Changes stay off until `dashboard.actions.settings` is the JSON value `true`, and turning on bot merging needs global bot merging and `onApproval` mode.
A repository with `repositories.<project>.allowBotMergeLocked` true refuses changes to its `allowBotMerge`, and lowering a limit never stops running work.
The policy check lives in `bin/validate-policy.sh` and `setup/validate-policy.sh` remains a wrapper for it, so install this change with the normal `setup/init.sh upgrade` or `orca-factory update` rather than `bin/install-fix.sh`.

## Factory report

`orca-factory report` writes one local markdown file with allowlisted facts about this machine and this install: versions, the doctor result, policy switches and limits, claim counts by stage and hold kind, and recent error categories.
It leaves out repository names, ticket titles and text, people's names, emails, home folder paths, links, prompts and worker output, and replaces anything outside the field allowlist with neutral placeholders.
It uploads nothing and prints the file path with a reminder to read the file before sharing it.
It refuses to write the file when the existing secret check matches the draft or when a private value from the policy would appear in it.
