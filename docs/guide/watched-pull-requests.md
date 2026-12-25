# Guide: watched pull requests

## Watched pull requests

The top-level `watch` block in `intake-policy.json` names pull requests the factory did not open but must keep up to date with the base branch.
It has three keys: `enabled` (off by default), `label` (default `factory-watch`) and `stateDir` (default `state/watch`).
The label never allows a merge.
Each watched pull request's own state is kept at `state/watch/<slug>/pr-<N>.json` under `~/.orca/software-factory`, and the label is created on the forge on first use.
`bin/event-guard.sh` lets a pull request event chat act on a labelled pull request when watching is on.
`bin/post-merge-check.sh [--dry]` checks one repository per call (set `FACTORY_PROJECT` when the policy has more than one): it covers open `factory/<TEAM>-<N>` branches from this repository (not forks), and with `watch.enabled` true watch-labelled pull requests, skips drafts, forks it cannot push to, and prints `conflict <slug> <PR> <head> <base tip>` for each conflicted pull request whose head or base branch tip changed since its last listing.
It exits 0 when at least one is listed, 1 when there is nothing to do and 2 when a read failed (still printing what it found); `--dry` writes and posts nothing.
A labelled, open, non-draft, conflicted fork the factory cannot push to gets one comment with a hidden marker that only counts in a comment from the factory account, and the script never pushes or updates a branch.
The state file records `lastConflict` (head, base tip and time) and, for that comment, `forkCommentAt` and `forkCommentHead`; updating watched pull requests is still a later change.
An older installation adds the block to its own `intake-policy.json` by hand, because `setup/init.sh upgrade` never touches the policy.
A merged pull request event now starts that post-merge check for the repository within seconds instead of waiting for a sweep, and the health and intake sweeps remain the fallback for a lost event.
After the install, Factory Lead runs one live check, not part of this change: for the next merge made by hand and the next merge made by the factory, compare the merge time with `orca automations runs` and confirm each starts one run within 5 minutes, recording both results on DEV-197.
