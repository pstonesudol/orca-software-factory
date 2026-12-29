# Guide: cost

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated).
The merged line from `bin/finish.sh` carries `event:"merged"` and `pr`.
`bin/worker-report.sh [--days N] [--json]` reads the log without writing anything and prints workers per merged pull request, per ticket, per stage and fix rounds by cause (failed check, review finding, conflict, restart, unknown and not recorded fix worker starts), and the summed cost over lines that report one (or "cost: not reported").

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`.
It is read only: it reads the policy, claim state under `state/claims` and the tail of `logs/factory.jsonl` under `~/.orca/software-factory`, plus local Orca workspace directories and read-only Orca automation and worker listings to fill `claims[].worker.live`, `claims[].workspace.name` and `sweeps[]`.
With `--remote` it also reads Linear titles and labels and GitHub pull request state and check summaries through the read-only forge layer, adding `claims[].title`, `claims[].issueUrl`, `ownerQueue` `needs-human` rows and `claims[].pr.state` and `claims[].pr.checks`; GitLab claims keep those pull request fields null.
It writes no factory file or external service, removes its temporary scratch directory on exit, and still exits 0 when Linear or the forge fails or times out, marking only that source `failed`.
A failed or timed-out Orca read marks the `orca` source `failed` with message `orca not reachable` while keeping partial data.
Without `--remote`, the `linear` and `forge` sources report `not-requested` and no Linear or forge call is made.
Environment settings are `FACTORY_STATUS_ORCA_TIMEOUT` (default 8 seconds), `FACTORY_STATUS_REMOTE_TIMEOUT` (default 25 seconds), `FACTORY_STATUS_MAX_LINEAR_LOOKUPS` (default 40) and `FACTORY_STATUS_MAX_FORGE_LOOKUPS` (default 20).
