# Guide: layout

## Layout

Install it at `~/.orca/software-factory/`:

| Path | What it is |
|---|---|
| `intake-policy.json` | Source of truth: scope, labels, limits, models, merge rules. Copy `policy/intake-policy.example.json` and fill it in. |
| `PLAYBOOK.md` | The procedure the Factory Lead follows. Every sweep and event chat reads it. |
| `playbook/` | The playbook topic files that `PLAYBOOK.md` points to, installed from `docs/playbook/` |
| `bin/` | Scripts: claims, locks, worker launch, PR, merge queue, finish, cleanup, watchdog, restart recovery. |
| `precheck-intake.sh`, `precheck-health.sh`, `precheck-ideas.sh`, `precheck-approvals.sh` | Cheap deterministic gates (from `prechecks/`) that decide whether an AI sweep needs to wake at all: intake counts only unclaimed, unblocked eligible tickets, health asks the real dry-run remediation scripts and inspects `factory/*` pull requests, ideas matches real work lines, and approvals wakes only for an approval signal on an awaiting claim in a covered repository. |
| `bin/sweep.sh <kind>` | Runs the scheduled sweep's routine scripts by script, writes `state/sweeps/<kind>/report.md` and `report.json`, offers a decision or failure report, and never exits 2. |
| `state/sweeps/<kind>/` | Sweep job state: the report and its log, the per-kind job lock, the acknowledgement file and the `offeredAt` stamp; `state/sweeps/caller.json` holds the idle Factory script runner terminal handle. |
| `bin/eligible.sh`, `bin/intake-start.sh`, `bin/handoffs.sh`, `bin/sweep-report.sh` | Shared eligible ticket selection, script-first claim and first stage start, handoff listing and take, and the read-only per-day sessions and tokens comparison. |
| `state/claims/<slug>/<KEY>/state.json` | One directory per ticket. `mkdir` is the atomic claim. |
| `state/watch/<slug>/pr-<N>.json` | One file per watched pull request, holding its own recorded state. |
| `state/locks/` | Lock directories: `pr-<slug>-<N>` (pass `pr-<N>` to `lock.sh`), one per repository `merge-queue-<slug>` (pass `merge-queue` to `lock.sh` with a project selected), `settings` and global `e2e`; hidden `.wait-<name>` directories hold ordered lock waiter tickets for `bin/lock.sh with`. |
| `state/checks/` | One JSON ticket per queued or running local check from `bin/with-check.sh`, present from arrival until the run ends, ordered by arrival number for the shared `limits.maxConcurrentChecks` queue. |
| `state/merge-queue/<slug>-<N>.json` | Advisory merge queue registry state, one file per waiting pull request, holding its readiness facts, repo and queue timestamps; the registry is shared by all repositories and selection compares each entry's repo with the repository running the merge. Not a lock. |
| `state/merge-queue/turns` | Shared merge queue turn log, one JSON line `{seq, id, pr, readySince, repo}` per turn taken under the lock (newest 500 kept), used to count pass-overs within a repository. Not a lock. |
| `state/merge-queue/wake` | Shared merge queue wake marker: one UTC timestamp line written when a waiter detects a gap from process memory since its last check (at the round start, before the prune, before each lock attempt and after taking the lock) up to FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS times in a row (default 3), or when a new waiter registers beside a stale waiting entry (never one with status merging) whose recorded pid is still alive, so peers get one wake grace window (default 60 seconds) before stale entries are pruned and before any waiter takes its repository's queue lock. Not a lock. |
| `state/reports/` | Stored slow dashboard reports and their short daily history: `state.json`, `history.json`, `refresh.lock` and the step `work/` folder. `bin/reports.sh refresh --json [--daily]` updates them in the background and `show` only reads them. |
| `logs/factory.jsonl` | One JSON line per action. |

## ofs/ folder

`ofs/` describes this factory in the Open Factory Spec v0.1 format.
It is documentation and a portability layer only: Orca runs the factory from `intake-policy.json`, the `SOUL.md` files, `PLAYBOOK.md` and the Orca automations, and nothing in Orca reads `ofs/`.
It does not load in Warp Factories (Warp requires `v1alpha1` and rejects `0.1`).
See `ofs/README.md` for what was checked and what would have to change.
