# Guide: cost

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated).
The merged line from `bin/finish.sh` carries `event:"merged"`, `pr`, `title`, `repository`, `url`, `mergedAt`, `additions` and `deletions`.
`bin/worker-report.sh [--days N] [--json] [--no-usage]` reads the log without writing anything and prints workers per merged pull request, per ticket, per stage and fix rounds by cause (failed check, review finding, conflict, restart, unknown and not recorded fix worker starts), and the summed cost over lines that report one (or "cost: not reported").
By default it also reads token usage from Claude Code session records under `~/.claude/projects` and from the OpenCode database at `~/.local/share/opencode/opencode.db`, both read only.
It prints tokens per merged pull request (fresh input, cache write, cache read, output and total) for all usage, then by stage and model for merged tickets, then one line each for tickets not merged, Factory Lead usage and unmatched usage.
Each usage row is put in one of four groups: `merged` for a dispatch in the log whose ticket merged in the window, `not_merged` for a dispatch whose ticket did not merge in the window, `coordination` for Factory Lead chat and sweeps without a dispatch id, and `unmatched` for usage that cannot be matched to a stage.
Unmatched usage is listed with its reason (`no-dispatch`, `unknown-dispatch` or `ambiguous`) and its place (`bot:<name>`, `workspace` or `other`).
The report never prints prompt text, a full path or a credential.
A Claude session that appears in both sources is counted once, and OpenCode reasoning tokens are added to output tokens.
A missing or unreadable source is named and the totals are marked `incomplete`; with no readable source the report prints `tokens: not reported` rather than zero.
`--no-usage` skips reading token records and leaves `.usage` null in `--json`.
`FACTORY_USAGE_CLAUDE_DIR` and `FACTORY_USAGE_OPENCODE_DB` override the two source locations, `FACTORY_USAGE_LEAD_RE` overrides the Factory Lead bot folder pattern, and `FACTORY_LOG` and `FACTORY_SF` work as in `worker-report.sh`.
`bin/usage.sh [--days N] [--json]` prints the token document directly, and `worker-report.sh --json` includes it as `.usage`.
Limits: tokens used before the window are not counted for a ticket merged inside it, and follow-up chat in a worker session counts toward that session's last dispatch.

`bin/usage.sh` also prices each usage row from a dated list-price table held in `bin/usage.sh`, and the report labels the result as an estimate at list price that may differ from the real bill.
The report prints the estimated cost per merged pull request by stage and model, and by model for Factory Lead usage and unmatched usage, along with the price date and both source links.
Update the rates, the checked date and the sources together in the one table in `bin/usage.sh`; prices go stale, so the report always prints the date they were checked.
Where a Claude record carries the 5 minute and 1 hour cache write split, each write is priced at its own rate; all other cache writes, including all OpenCode usage and DeepSeek V4.1 Flash writes, are counted at the normal input price for that model, and the report states the affected token count.
A model without a price is listed as unpriced with a reason and is never counted as zero; Haiku 5.5 has no rate or source in the table, so it is unpriced, and prompts over 100,000 tokens cost more, so it needs a price per request.
The ten most expensive merged tickets are listed by estimated cost, with tickets that include an unpriced model ranked below priced tickets and marked as unpriced.
Ticket cost covers only usage inside the window that matched a dispatch.
The `cost` field on factory log lines is still provider-reported and never estimated, and is separate from this list-price estimate.

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`.
It is read only: it reads the policy, claim state under `state/claims`, the tail of `logs/factory.jsonl` and one whole-log pass over `logs/factory.jsonl` for shipped tickets under `~/.orca/software-factory`, plus local Orca workspace directories and read-only Orca automation and worker listings to fill `claims[].worker.live`, `claims[].workspace.name`, `sweeps[]` and `shipped[]`.
With `--remote` it also reads Linear titles and labels and GitHub pull request state, check summaries and line counts through the read-only forge layer, adding `claims[].title`, `claims[].issueUrl`, `ownerQueue` `needs-human` rows, `claims[].pr.state`, `claims[].pr.checks`, `claims[].pr.additions` and `claims[].pr.deletions`; GitLab claims keep those pull request fields null.
It writes no factory file or external service, removes its temporary scratch directory on exit, and still exits 0 when Linear or the forge fails or times out, marking only that source `failed`.
A failed or timed-out Orca read marks the `orca` source `failed` with message `orca not reachable` while keeping partial data.
Without `--remote`, the `linear` and `forge` sources report `not-requested` and no Linear or forge call is made.
Environment settings are `FACTORY_STATUS_ORCA_TIMEOUT` (default 8 seconds), `FACTORY_STATUS_REMOTE_TIMEOUT` (default 25 seconds), `FACTORY_STATUS_MAX_LINEAR_LOOKUPS` (default 40) and `FACTORY_STATUS_MAX_FORGE_LOOKUPS` (default 20).
`bin/reports.sh show --json --days 7|30` prints the dashboard reports document defined in `docs/REPORTS-JSON.md`.
It calls `bin/worker-report.sh --no-usage` and `bin/score-summary.sh` once each within one shared 9 second budget, with up to 6.5 seconds for the worker report and up to four seconds for the score report, writes nothing and makes no network, forge, Orca or git call.
It also includes `refresh`, `slowReports` and `history` beside the quick reports, reading `state/reports/state.json` and `state/reports/history.json` in one bounded `jq` step.
`bin/reports.sh refresh --json [--daily]` starts a detached background refresh of tokens and cost from `bin/usage.sh --json --days 7`, conversation size from `bin/context-size.sh --json --days 1`, and merge times per repository from `bin/merge-metrics.sh --project KEY --days 7 --limit 20 --json`.
A refresh runs at nice 19 with a 20 minute limit for tokens and conversation size, a 10 minute limit per repository and a 60 minute total limit, one refresh at a time under a kernel `flock`.
Results younger than 10 minutes and repository reads from the last hour are not calculated again, GitHub reads start only with at least 2500 calls left, the 2000 call reserve plus a 500 call budget for the coming read, and skip a repository with the fixed reason `GitHub limit is low` below that, and a failed or stopped refresh keeps the last good result with its real age and one fixed problem reason.
The stored history has one entry per UTC day for the factory and one per UTC day and repository, keeps 400 days and marks days without data as missing.

## Sweep cost comparison
`bin/sweep-report.sh [--days N] [--since DATE --until DATE] [--json]` is read only and prints Factory Lead sessions and tokens per day for Claude and OpenCode plus `sweep_run` outcomes from `logs/factory.jsonl`.
It selects only counters, dates and identifiers, never message text, and it counts one Claude message per message id; a missing source prints `not reported`, never 0.
Use `--since 2026-12-22 --until 2026-12-28` for the before figure and compare it with a later week after the script-first sweeps are live.

## Memory size

The Factory Lead `MEMORY.md` file loads into every session, so its size is paid on every run.
Keep it within 20 KB (20480 bytes) and move existing history to files under `memory/` that are read only when needed; new run results from sweeps go to the factory log, not to memory.
`bin/memory-size.sh` is read only and prints one line for each Factory Lead folder that has a `MEMORY.md`, either `Factory Lead memory is <n> bytes, within the 20 KB limit: <path>` or `Factory Lead memory is over the 20 KB limit: <n> bytes in <path>; move existing history to files under memory/ and remove lines with orca bot memory forget`.
It exits 0 when nothing is over the limit, 1 when at least one file is over the limit (over lines are still printed, and a 2 wins over a 1) and 2 when it cannot check, with the reason on stderr.
The health sweep runs the check and reports an oversized file without editing memory.
It never wakes the sweep on its own: the health precheck is unchanged, so the next sweep that wakes for real work reports it.

## Conversation size

The conversation size counted here is the context of the latest step: fresh input tokens plus cache read tokens plus cache write tokens.
Output tokens are not counted, and the latest step is what decides whether a run is at or over the limit, while the peak is only shown for reference.
The setting `limits.maxContextTokens` holds the limit, with 200000 as the default when the policy or the key is missing or invalid.
Run `bin/context-size.sh [--days N] [--dispatch ID] [--json]` to measure the last N days (one by default) or one dispatch at any age against that limit.
Worker runs and Factory Lead chats are read from the two record sources, the OpenCode database and Claude Code project files; OpenCode sessions on a Claude model are counted once.
The command is read only, changes nothing and prints no message text, title or full path.
Right after a compaction the size stays at the old value until the next step.
Nothing acts on the limit yet: it only measures, and a worker hand-over and a Factory Lead chat refresh are later changes DEV-833 and DEV-834.

## Prompt cache time

The policy value `promptCache.ttl` holds a switchable prompt cache time per role, with allowed values `5m` and `1h`.
The seven keys are `architect` and `idea-design` for planning, `spec-validator` and `idea-criteria` for plan check, `scoring-judge` for scoring, and the standing `code-reviewer-bot` and `architect-bot`.
The default is `1h` for every role, and the example policy ships `1h` for all seven.
Set a role back to `1h` or remove it to switch it back, and there is no per-repository override.
Nothing uses this setting yet because `orca orchestration worker-start` has no per-worker environment option and a computer-wide setting is not allowed, so every worker and bot stays on the one-hour cache.
Live checks and the cost comparison come in a later change.
