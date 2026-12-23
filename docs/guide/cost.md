# Guide: cost

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated). The merged line from `bin/finish.sh` carries `event:"merged"` and `pr`. `bin/worker-report.sh [--days N] [--json]` reads the log without writing anything and prints workers per merged pull request, per ticket and per stage, and the summed cost over lines that report one (or "cost: not reported").

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`. It is read only: it reads the policy, claim state under `state/claims` and the tail of `logs/factory.jsonl` under `~/.orca/software-factory`, creates no directory or file, and makes no Orca, Linear or forge call. Orca workspace, worker and automation data, Linear titles and labels, and forge checks are not filled yet: the `orca`, `linear` and `forge` sources report `not-requested`, `sweeps` is `null`, and `--remote` is refused with exit 2.
