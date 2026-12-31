# Guide: cost

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated).
The merged line from `bin/finish.sh` carries `event:"merged"` and `pr`.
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

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`.
It is read only: it reads the policy, claim state under `state/claims` and the tail of `logs/factory.jsonl` under `~/.orca/software-factory`, plus local Orca workspace directories and read-only Orca automation and worker listings to fill `claims[].worker.live`, `claims[].workspace.name` and `sweeps[]`.
With `--remote` it also reads Linear titles and labels and GitHub pull request state and check summaries through the read-only forge layer, adding `claims[].title`, `claims[].issueUrl`, `ownerQueue` `needs-human` rows and `claims[].pr.state` and `claims[].pr.checks`; GitLab claims keep those pull request fields null.
It writes no factory file or external service, removes its temporary scratch directory on exit, and still exits 0 when Linear or the forge fails or times out, marking only that source `failed`.
A failed or timed-out Orca read marks the `orca` source `failed` with message `orca not reachable` while keeping partial data.
Without `--remote`, the `linear` and `forge` sources report `not-requested` and no Linear or forge call is made.
Environment settings are `FACTORY_STATUS_ORCA_TIMEOUT` (default 8 seconds), `FACTORY_STATUS_REMOTE_TIMEOUT` (default 25 seconds), `FACTORY_STATUS_MAX_LINEAR_LOOKUPS` (default 40) and `FACTORY_STATUS_MAX_FORGE_LOOKUPS` (default 20).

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
