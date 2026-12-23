# Guide: watched pull requests

## Watched pull requests (settings only)

The top-level `watch` block in `intake-policy.json` names pull requests the factory did not open but must keep up to date with the base branch. It has three keys: `enabled` (off by default), `label` (default `factory-watch`) and `stateDir` (default `state/watch`). The label never allows a merge. Each watched pull request's own state is kept at `state/watch/<slug>/pr-<N>.json` under `~/.orca/software-factory`, and the label is created on the forge on first use. `bin/event-guard.sh` now lets a pull request event chat act on a labelled pull request when watching is on; checking and updating them is still a later change. An older installation adds the block to its own `intake-policy.json` by hand, because `setup/init.sh upgrade` never touches the policy.
