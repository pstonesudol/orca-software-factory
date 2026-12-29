# Guide: cost

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated).
The merged line from `bin/finish.sh` carries `event:"merged"` and `pr`.
`bin/worker-report.sh [--days N] [--json]` reads the log without writing anything and prints workers per merged pull request, per ticket and per stage, and the summed cost over lines that report one (or "cost: not reported").

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`.
It is read only: it reads the policy, claim state under `state/claims` and the tail of `logs/factory.jsonl` under `~/.orca/software-factory`, plus local Orca workspace directories and read-only Orca automation and worker listings to fill `claims[].worker.live`, `claims[].workspace.name` and `sweeps[]`.
With `--remote` it also reads Linear titles and labels and GitHub pull request state and check summaries through the read-only forge layer, adding `claims[].title`, `claims[].issueUrl`, `ownerQueue` `needs-human` rows and `claims[].pr.state` and `claims[].pr.checks`; GitLab claims keep those pull request fields null.
It writes no factory file or external service, removes its temporary scratch directory on exit, and still exits 0 when Linear or the forge fails or times out, marking only that source `failed`.
A failed or timed-out Orca read marks the `orca` source `failed` with message `orca not reachable` while keeping partial data.
Without `--remote`, the `linear` and `forge` sources report `not-requested` and no Linear or forge call is made.
Environment settings are `FACTORY_STATUS_ORCA_TIMEOUT` (default 8 seconds), `FACTORY_STATUS_REMOTE_TIMEOUT` (default 25 seconds), `FACTORY_STATUS_MAX_LINEAR_LOOKUPS` (default 40) and `FACTORY_STATUS_MAX_FORGE_LOOKUPS` (default 20).

## Sweep cost comparison
`bin/sweep-report.sh [--days N] [--since DATE --until DATE] [--json]` is read only and prints Factory Lead sessions and tokens per day for Claude and OpenCode plus `sweep_run` outcomes from `logs/factory.jsonl`.
It selects only counters, dates and identifiers, never message text, and it counts one Claude message per message id; a missing source prints `not reported`, never 0.
Use `--since 2026-12-22 --until 2026-12-28` for the before figure and compare it with a later week after the script-first sweeps are live.
