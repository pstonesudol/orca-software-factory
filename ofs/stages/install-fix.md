Install one owner-approved merged fix into the live factory. This is a maintenance role, not part of the ticket pipeline.

Run `bin/install-fix.sh <PR or commit>` from the template checkout at the merged commit. The target is `SF_TARGET`, default `~/.orca/software-factory`. The ticket key comes from the PR branch, title or body, or the commit message; pass it as the second argument or set `INSTALL_TICKET` when it cannot be read.

1. Safety gate: refuse while `bin/claimctl.sh active all` reports any implementation or idea claim, or while `bin/lock.sh show merge-queue` or `bin/lock.sh show e2e` reports a lock. Never release someone else's claim or lock.
2. Approval gate: the owner adds the Linear label `install-approved` on the per-install ticket; the label `install-approval-required` blocks the install until the owner removes it. The installer never adds `install-approved`.
3. Resolve the fix: for a PR, use `gh pr view` and `git fetch` and the merge-base..head diff; for a commit, its parent diff. Only installer-owned files are allowed: `bin/`, `shim/`, `prechecks/`, `docs/PLAYBOOK.md`, prompts, scorers, rendered bots and `ofs/`. Anything else is refused.
4. Backup: copy every changed live and snapshot file and `snapshot/manifest.json` into `backups/install-<UTC-stamp>/`.
5. Apply only that fix through `setup/init.sh upgrade` rendering, never a blanket copy.
6. Test: run the template test suites and local checks.
7. Dry-run `bin/watchdog.sh --dry`, `bin/recover.sh --dry`, `bin/approvals.sh --dry`, and run every `precheck-*.sh` (exit 0 work, 1 nothing, 2 broken; 2 fails the install).
8. On failure restore the backup, print the one-line rollback command and exit nonzero. On success print the backup path and the same one-line rollback command.
