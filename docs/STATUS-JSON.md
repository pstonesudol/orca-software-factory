# Factory status JSON contract

This document defines the output of `bin/status.sh --json`, the read-only status command a dashboard plugin or other consumer can run to show what the factory is doing.

## What the command is and what it is not

`bin/status.sh --json` implements version 1 of this contract. The example files under `docs/status-examples/` are invented outputs of that contract.

The command is read only. It reads factory files under `~/.orca/software-factory` (policy, claims and logs), local Orca workspace, worker and automation listings, the Factory Lead's `needs-you` cards and their per-card `orca bot item show` asked times, and on `--json --remote` also Linear titles and labels and forge check results. It writes nothing, starts no worker, stops no worker, changes no label, and merges nothing. Without `--remote` it makes no network call and runs no git command; to check an approved review it may read the local branch ref file `refs/heads/factory/<KEY>` directly from the repository checkout named by policy or a matching local Orca workspace when that file is readable.

A consumer that cannot run the command must report that the status command is missing. It must not read `~/.orca/software-factory` internals directly or infer status from internal files.

## Modes

The command has two modes:

| Mode | Reads | Suggested use |
| -- | -- | -- |
| `--json` | Factory files and local Orca | Every 30 seconds while the page is open, less often when the page is hidden |
| `--json --remote` | The above, plus Linear titles and labels and GitHub or GitLab checks | Every 5 minutes, and on an explicit Refresh |

One measured Orca workspace list took about 1.7 seconds and returned about 490 KB. A plugin answer is limited to 1 MB. The command must therefore trim heavily: it projects only the fields in this contract and never passes Orca or forge payloads through unchanged.

The `Mode` column in the field reference uses `both` for fields filled in `--json` and `--json --remote`, and `--remote` for fields filled only when `--remote` is passed.

## Current implementation

The current implementation fills the `factory-files` source from the policy, claim state, the `logs/factory.jsonl` tail and one whole-log pass over `logs/factory.jsonl` for merged events under `~/.orca/software-factory`, and reads local Orca in `--json` with read-only calls to fill `claims[].worker.live`, `claims[].workspace.name` and the five `sweeps[]` rows. The whole-log pass fills `shipped` in both modes with one local read and no lookup per ticket. Events written before this change have null `title` and null counts and use the event time as `mergedAt`. The per-claim worker lookup calls `orca orchestration worker-show --dispatch <id> --json --full` so it can read the dispatch finish time, and accepts both the full and concise response shapes. The `orca` source reports `ok` or `failed` with `readAt` equal to `generatedAt`; a failed or timed-out Orca read marks it `failed` with message `orca not reachable` and keeps the partial data that was read, while the command still exits 0. Independently of the `orca` source, the command reads the Factory Lead's `needs-you` cards with `orca bot item list --bot "Factory Lead" --status needs-you --limit 50 --json`, follows up to `FACTORY_STATUS_MAX_QUESTION_PAGES` (default 5) pages and reads at most `FACTORY_STATUS_MAX_QUESTION_LOOKUPS` (default 25) per-card `orca bot item show <uid> --json` asked-time lookups inside the `FACTORY_STATUS_QUESTIONS_TIMEOUT` (default 6 seconds) budget, with the later card rounds overlapping the `orca automations runs` round and, in `--remote` mode, the Linear and forge round, the card worker being awaited only just before the final `jq`; these fill `questions` and the `orca-questions` source row only and never change the `orca` row, `claims`, `sweeps` or the exit code. `claims[].workspace.name` comes from the workspace directory lookup under `~/orca/workspaces/<repo>/` matched on the lowercased issue key, so it still fills when Orca is closed.

With `--remote`, Linear titles and URLs fill `claims[].title`, `claims[].issueUrl`, `ownerQueue[].title` and `ownerQueue[].url`, open `needs-human` Linear tickets add `ownerQueue` rows (including tickets with no claim), and GitHub pull request state, check summaries and line counts fill `claims[].pr.state`, `claims[].pr.checks`, `claims[].pr.additions` and `claims[].pr.deletions` through the read-only forge layer. For a claim at stage `review` with `reviewApproved` true, `--remote` also reads the current pull request head sha through the read-only forge layer so rule 9b can compare it with `reviewPostedHead`. Linear and the forge are read independently: either one can fail or time out while the other keeps its data, only its own `sources[]` row becomes `failed` with `linear read failed` or `github checks read failed`, and the command still exits 0. A GitLab repository claim keeps `pr.state`, `pr.checks`, `pr.additions` and `pr.deletions` null even with `--remote`, because GitLab pipeline state is not read yet and open GitLab merge request counts are not looked up. The pull request head push time is not read yet either, so the `--json` timing fallback still applies in `--remote`. Per-claim lookup caps (`FACTORY_STATUS_MAX_LINEAR_LOOKUPS`, default 40, and `FACTORY_STATUS_MAX_FORGE_LOOKUPS`, default 20) leave further claims with null Linear and pull request fields. Without `--remote`, the `linear` and `forge` sources stay `not-requested`, `claims[].title`, `claims[].issueUrl`, `ownerQueue[].title` and `ownerQueue[].url` are `null`, and `claims[].pr.state`, `claims[].pr.checks`, `claims[].pr.additions` and `claims[].pr.deletions` are `null`.

With Linear available on `--remote`, rules 2, 3 and 4 decide released claims: a closed ticket is `done`, an open ticket with `needs-human` is `needs-you-gave-up`, and an open ticket without `needs-human` is `requeued`. Without `--remote`, or when Linear fails, a released claim keeps `status`, `statusReason`, `needsOwner` and `ownerAction` null. With worker liveness available, rule 10's worker stage clause (a worker stage with no live worker is `stuck`), rule 11 for a live worker stage past 70 percent of its limit (`at-risk`) and rule 12 (`working` with reason `worker live`) are decidable. A worker stage whose liveness could not be read keeps a null `status` rather than guessing. A worker stage waiting on pending checks within the CI limit is decidable from local files: rule 10's CI exemption applies, so it reports `at-risk` past 70 percent of the CI limit and `working` otherwise. `ownerQueue` carries `needs-human` rows from Linear plus the locally decidable `approve-merge` and `decision` rows. Open Orca cards are listed in `questions` instead and never change `ownerQueue`, `needsOwner`, `ownerAction` or `claims`.

## Versioning

`schemaVersion` is an integer and is currently `1`.

- Adding a field keeps version `1`.
- Removing a field, renaming a field, or changing the meaning of a field raises `schemaVersion`.
- A consumer supports the current version and the previous version.
- A consumer ignores fields it does not know.
- A consumer renders an unknown `stage` or an unknown `status` as plain text instead of failing.
- The top-level `features` array is a list of feature flags added in version `1`. Adding a feature name keeps version `1`. A missing `features` field means an older factory, so a consumer treats it as empty. The per-ticket detail contract is in [TICKET-DETAIL-JSON.md](TICKET-DETAIL-JSON.md).

## Time format

Every time in the output uses one UTC format: `YYYY-MM-DDTHH:MM:SSZ`, the format the factory already writes with `date -u +%FT%TZ`.

The claim field `reviewWaitUntil` in `state.json` is stored as an integer epoch in seconds by `bin/merge.sh` and is read that way by `bin/watchdog.sh`. The command must convert it to the UTC string format before emitting it in both `claims[].review.waitUntil` and, when a review wait is active, `claims[].timeoutAt`. An integer epoch must never appear in the JSON output, and no field other than those two carries a value sourced from `reviewWaitUntil`.

## Unknown values

An unknown value is `null`, never a guess and never an empty string.

- A scalar the command could not determine is `null`.
- An unknown line count is `null`, never `0`. A real `0` stays `0`; when any part of a change count is unknown, both `additions` and `deletions` are `null`.
- A list that could not be read is `null`.
- `[]` means the list was read successfully and is empty, except that `ownerQueue` can be `[]` or partial when Linear is unavailable; see `ownerQueue` rules.
- A failed source is never rendered as "nothing to do". `claims` is `null` only when the claims source could not be read; `claims: []` means the claims were read and there are none. In `--remote` mode a `linear` or `forge` failure can accompany a valid empty `claims` list, so consumers must inspect `sources[]` before showing an empty state and report the failed source alongside any partial data.
- A claim `status` is `null` when a rule needed to compute it depends on a source that is `failed` or `not-requested` and the available data cannot decide the rule. In particular, a released claim needs Linear to decide between `needs-you-gave-up`, `done` and `requeued`, so its `status` is `null` when Linear is not available. A source that is `failed` or `not-requested` never falls through to a later rule that would guess.
- When `bin/status.sh` is missing, the consumer says the command is missing and does not read internal files instead.

## Field reference

Each row names the field, its JSON type, its meaning, the mode that fills it, and what `null` means there.

### Top level

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` | both | Never null |
| `generatedAt` | string time | When the command generated the output | both | Never null |
| `features` | array of strings | Feature flags supported by the installed factory, currently `ticket-detail`, `merge-line`, `ticket-detail-remote`, `owner-approve` and `questions`, plus `actions`; `merge-line` is present when `mergeLine` is present; `owner-approve` is present when `bin/owner-approve.sh` exists and is described in [OWNER-APPROVE-JSON.md](OWNER-APPROVE-JSON.md); `owner-release` is present when `bin/owner-release.sh` exists and is described in [OWNER-RELEASE-JSON.md](OWNER-RELEASE-JSON.md); `reports` is present when `bin/reports.sh` exists and is described in [REPORTS-JSON.md](REPORTS-JSON.md); `actions` is present when the report carries the `actions` object; `questions` is present when the report carries the `questions` list; `shipped` is present when the report carries the `shipped` list; `line-counts` is present when `claims[].pr` carries `additions` and `deletions`; a missing field means an older factory, so treat it as empty | both | Never null |
| `actions` | object | Dashboard action availability block | both | Never null; individual fields are never null |
| `factory` | object | Factory settings block | both | Never null; individual fields may be null |
| `limits` | object | Policy limits block | both | Never null; individual fields may be null |
| `repositories` | array of objects or null | Configured repositories | both | Policy could not be read |
| `claims` | array of objects or null | One entry per claim `state.json` under `state/claims`: every active claim, plus at most the 50 most recently updated `done` and `released` claims, newest first by `lastProgressAt` | both | Claims could not be read |
| `ownerQueue` | array of objects or null | Tickets waiting on the owner, one row per ticket; can be empty or partial when Linear is unavailable (see `ownerQueue` rules) | both | Policy or claims could not be read |
| `questions` | array of objects or null | The Factory Lead's open `needs-you` cards, oldest first (see `questions[]` and `questions rules`) | both | The open questions could not be read |
| `mergeLine` | array of objects or null | Live merge lines per repository: each repository's merging pull request first, then its live waiting pull requests in queue order, grouped by repository slug (see `mergeLine[]`) | both | Merge line could not be read, for example a malformed entry, an unreadable queue or lock directory, an unparsable lock owner or a missing queue library; the cleanup owner `cleanup-orphan-<pid>` is recognised and counts as nobody merging, so it gives a line rather than null, while any other owner that does not fit the lock pattern still gives null |
| `sweeps` | array of objects or null | The five factory automations and their last run | both | Orca could not be read |
| `recent` | array of objects or null | Newest entries from the tail of `logs/factory.jsonl`, at most 20, newest first | both | Logs could not be read |
| `shipped` | array of objects or null | Recently shipped tickets from merged events in `logs/factory.jsonl`, at most 50, newest first (see `shipped[]`) | both | Logs could not be read |
| `sources` | array of objects | Per-source read result; always an array so a failure is visible | both | Never null |

### `factory`

Origin: `intake-policy.json`, the install manifest and `state/intake-pause.json`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `enabled` | boolean or null | Policy `enabled` master switch | both | Policy unreadable or value missing or invalid |
| `intakePause` | object or null | Live pause of new work, with `owner`, `reason`, `setAt` and `expiresAt` | both | No live pause, or the pause file is missing, invalid or unreadable |
| `templateCommit` | string or null | Commit of the installed factory template | both | No install manifest or commit unknown |
| `version` | string or null | Installed factory template version, `X.Y.Z` from the install manifest | both | No install manifest, or the recorded version is missing or invalid |

`version` is additive under version `1`. It is read from `version` in `snapshot/manifest.json`, is reported only when it is an `X.Y.Z` value, and is `null` otherwise, including while an interrupted upgrade has not advanced the recorded version.

### `factory.intakePause`

Origin: `state/intake-pause.json`, written by `bin/intake-pause.sh` and the owner commands `bin/owner-pause.sh start 1|4|12` and `bin/owner-pause.sh stop`.

`intakePause` is additive under version 1. It is `null` when there is no live pause, or when the pause file is missing, invalid or unreadable. The command reads the pause file read-only: it never takes the pause lock and never clears an expired pause, so an expired pause file stays in place for `bin/intake-pause.sh` to clear on its next read and reads as `null` here. A consumer shows `owner` and `reason` as plain text with a length limit and must not render them as markup.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `owner` | string | Pause owner from `owner`, control characters replaced by a space, any `/Users/` or local home directory path removed, and capped at 200 characters | both | Never null when `intakePause` is an object |
| `reason` | string or null | Pause reason from `reason`, control characters replaced by a space, any `/Users/` or local home directory path removed, and capped at 200 characters | both | Missing, non-string or empty after cleaning |
| `setAt` | string time or null | When the pause was set, from `setAt` | both | Missing or malformed |
| `expiresAt` | string time | When the pause ends, from `expiresAt`, strictly after `generatedAt` | both | Never null when `intakePause` is an object |

### `actions`

Origin: `intake-policy.json` `dashboard.actions.approve` plus the presence of `bin/owner-approve.sh` beside `bin/status.sh`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `approve` | boolean | Whether the dashboard may offer the Approve button, which still goes through `bin/owner-approve.sh` as described in [OWNER-APPROVE-JSON.md](OWNER-APPROVE-JSON.md) | both | Never null |

`approve` is `true` only when the policy value `dashboard.actions.approve` is the JSON boolean `true` and `bin/owner-approve.sh` exists beside `bin/status.sh`.
Any other value, including the string `"true"` or the number `1`, a missing key, a missing or malformed `dashboard` or `actions` object, a missing `bin/owner-approve.sh`, or an unreadable policy gives `false`.
`approve` is never null.

`actions` is additive under version 1.
The release switch `dashboard.actions.release` is not part of `actions`; `bin/owner-release.sh list --json` reports it in `releaseEnabled`, as described in [OWNER-RELEASE-JSON.md](OWNER-RELEASE-JSON.md).
A consumer treats a missing `actions` object as all false.
With a readable policy that has a `repositories` map and with `bin/owner-approve.sh` present, `bin/status.sh` applies the same switch rule as `bin/owner-approve.sh`, so a `false` here predicts its `switch-off` refusal.
Otherwise the answer can differ: an unreadable policy makes `bin/owner-approve.sh` answer `policy-unreadable`, a missing `bin/owner-approve.sh` leaves nothing to answer, and a valid policy object without a `repositories` map is reported here as `approve: false` even when the switch is true, while `bin/owner-approve.sh` reads only the switch and does not require the map.

### `limits`

Origin: `intake-policy.json` `limits` and the active claim summary.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `slots` | integer or null | Policy `limits.maxConcurrentImplementations` | both | Policy unreadable |
| `slotsUsed` | integer or null | Active implementation claims that are not held, from `bin/claimctl.sh active --summary` | both | Policy or claims unreadable |
| `held` | integer or null | Held implementation claims from `bin/claimctl.sh active --summary` | both | Policy or claims unreadable |
| `maxHeld` | integer or null | Policy `limits.maxHeldClaims` | both | Policy unreadable |
| `stageTimeoutMinutes` | integer or null | Policy `limits.stageTimeoutMinutes`, default 45 | both | Policy unreadable |
| `ciWaitMaxMinutes` | integer or null | Policy `limits.ciWaitMaxMinutes`, default 60 | both | Policy unreadable |
| `maxAttempts` | integer or null | Policy `limits.maxRemediationAttempts` when it is a whole number of at least 1, otherwise 3 (missing, non-integer or 0 also gives 3) | both | Policy unreadable |
| `maxClashRounds` | integer or null | Policy `limits.maxClashRounds` when it is a whole number of at least 1, otherwise 10 (missing, non-integer or 0 also gives 10) | both | Policy unreadable |

### `repositories[]`

Origin: each key under policy `repositories`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `name` | string | Repository policy key | both | Never null |
| `slug` | string or null | Repository `slug` used in state paths | both | Slug missing or unreadable |
| `forge` | string or null | `github` or `gitlab`, default `github` | both | Repository entry unreadable |
| `url` | string or null | Repository URL built from `github` or the GitLab host and project path | both | Forge owner or project missing |
| `mergeMode` | string or null | Effective merge mode: `auto`, `onApproval` or `never` | both | Policy unreadable |

`mergeMode` is the repository-level effective merge mode. It starts from the per-repository `mergeMode` override when present, falling back to policy `merge.mode`, then the default `auto`, the same precedence as `repo_value '.mergeMode // $policy.merge.mode // "auto"'` in `bin/lib.sh`. The bot merge switches then gate it: when the global `merge.allowBotMerge` is false or the repository's own `allowBotMerge` is false, the effective value is `never`. A missing per-repository `allowBotMerge` follows the global switch, and any unreadable or non-boolean switch means `never`, matching `allow_bot_merge` in `bin/lib.sh`.

Per-ticket Linear labels are not part of `repositories[].mergeMode`. `effective_mode` in `bin/lib.sh` applies `merge.approval.ticketLabels.forceApproval` (default `merge-approval-required`, which forces `onApproval`) and `merge.approval.ticketLabels.forceAuto` (default `auto-merge-ok`, which forces `auto`) at merge time for one ticket. `forceApproval` wins if both labels are present, and unreadable labels fail safe to `onApproval`. A status command must not read Linear labels to compute `repositories[].mergeMode`; the repository field never reflects these per-ticket overrides.

### `claims[]` identity

Origin: claim directory name, `state.json`, contract metadata and on `--remote` Linear.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `issue` | string | Ticket key, for example `ENG-101` | both | Never null |
| `title` | string or null | Linear issue title | --remote | Not fetched in `--json`, or Linear failed, or ticket not found |
| `issueUrl` | string or null | Linear issue URL | --remote | Not fetched in `--json`, or Linear failed, or ticket not found |
| `kind` | string or null | `impl` or `idea`, default `impl` when absent | both | Claim state unreadable |
| `repository` | string or null | Repository slug the claim belongs to | both | Repository mapping missing |

Each claim also carries five nested objects: `blockedBy`, `review`, `pr`, `worker` and `workspace`.

### `claims[]` state

Origin: claim `state.json` and the status rules below.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `stage` | string or null | Current claim stage, for example `dev`, `review`, `awaiting-approval`, `done` | both | Claim state unreadable |
| `status` | string or null | Shown-as value computed by the status rules | both | A needed source is unavailable so no rule can be decided |
| `statusReason` | string or null | Short fixed phrase naming the matched rule | both | `status` is null |
| `needsOwner` | boolean or null | True when the status starts with `needs-you-` | both | `status` is null |
| `ownerAction` | string or null | Short phrase telling the owner what to do; when `stage` is `awaiting-approval`, select it by the repository `mergeMode` as described below | both | No owner action applies |
| `attempts` | integer or null | Recovery attempts from `state.json` `attempts` | both | Field absent or claim state unreadable |
| `clashRounds` | integer or null | Base branch clash repair rounds from `state.json` `clashRounds`, 0 when absent | both | Claim state unreadable or stored value is not an integer |
| `skipped` | array of strings or null | Stage names skipped for this claim from `state.json` `skipped` | both | Claim state unreadable |

`ownerAction` uses one of these phrases, or `null`:

- `merge the pull request by hand` when `stage` is `awaiting-approval` and the repository `mergeMode` is `never`. Bot merging is off, so the approval label and comment have no effect: `bin/merge.sh` parks the claim and asks the owner to merge by hand, and `bin/approvals.sh` waits for a manual merge.
- `add <approvedLabel> or comment <approvalCommand>` when `stage` is `awaiting-approval` and the repository `mergeMode` is not `never`. `<approvedLabel>` is the effective `merge.approval.approvedLabel` (default `merge-approved`), and `<approvalCommand>` is the effective approval command from `approval_cmd` in `bin/lib.sh`: per-repository `approval.command`, then `merge.approval.commandByForge.<forge>`, then `merge.approval.command`, defaulting to `/merge` on GitHub and `factory-approve` on GitLab. The defaults produce `add merge-approved or comment /merge`. Both parts are policy-configurable, so the phrase is a template, not a fixed constant.
- `answer the open question on the ticket` for `needs-you-decision`.
- `review the needs-human label` for `needs-you-gave-up`.
- `null` when no owner action applies.

### `claims[]` times

Origin: claim `state.json`, converted to the single UTC format.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `startedAt` | string time or null | Claim creation time from `startedAt` | both | Field absent or claim state unreadable |
| `stageStartedAt` | string time or null | Time the current stage began from `stageStartedAt` | both | Field absent or claim state unreadable |
| `lastProgressAt` | string time or null | Newest of `heartbeatAt`, `stageStartedAt`, `updatedAt`, `startedAt` and `reviewRouteAt` | both | None of those fields is present |
| `waitingSince` | string time or null | When the current wait began, from `awaitingSince` for stage `awaiting-approval`, `releasedAt` for a released claim, or `stageStartedAt` otherwise. An on hold claim records no hold time, and a review wait stores only its deadline (`reviewWaitUntil`) and head (`reviewWaitHead`), not its start, so both use `stageStartedAt`. A claim at stage `review` with an approved review and no live worker is waiting for the tests or the merge queue, so it also uses `stageStartedAt` | both | Claim is not waiting or the start time is unknown |
| `timeoutAt` | string time or null | When the current stage, CI wait or bot reply limit ends: `lastProgressAt` plus `stageTimeoutMinutes` for an ordinary active stage, or the PR head push time plus `stageTimeoutMinutes` on `--remote` when that push time is later (the fresh-push exemption), the CI limit for `ci-wait` or any other active stage whose pull request has pending checks, the review wait deadline converted from `reviewWaitUntil`, or `botSentAt` plus the bot reply timeout, clamped to the worker hard cap when that is smaller, for stage `review` with `reviewRoute` `bot` and no `botReplyAt`, or plus the worker hard cap when `botWorkingAt` is at or after `botSentAt` | both | No timeout applies or the deadline is unknown |

Stages `awaiting-approval`, `done` and `released` never time out. A held claim on `onHold: true` is exempt from the stage timeout. A claim with an active review wait uses the review wait deadline as `timeoutAt` and is not stalled while that wait runs.

A claim in stage `review` with `reviewRoute` `bot` and no `botReplyAt` is on the bot reply timer, not the ordinary stage timeout: `timeoutAt` is `botSentAt` plus `bot_reply_timeout` in `bin/lib.sh` (policy `stageRouting.botReplyTimeoutMinutes`, default 10 minutes), clamped to `worker_hard_cap` when that is smaller, converted to the UTC string format, or `botSentAt` plus `worker_hard_cap` in `bin/lib.sh` (policy `limits.workerHardCapMinutes`, default 180 minutes) when `botWorkingAt` is present and at or after `botSentAt`. `bin/recover.sh` names the reply window explicitly ("bot review running inside stageRouting.botReplyTimeoutMinutes") and waits past it while the bot chat is still working (last turn state `open`, with `running` also accepted) or cannot be read, up to the hard cap; once the chat is stopped (closed or missing) or silent (not closed and no active turn), or at the hard cap, a claim with no live worker switches `reviewRoute` to `worker-fallback` and relaunches the stage rather than leaving the bot wait open indefinitely. `timeoutAt` is `null` when `botSentAt` is missing.

For `ci-wait`, and for any other active stage whose pull request has pending checks, the CI limit is `limits.ciWaitMaxMinutes` measured from the PR head push time read from the forge on `--remote`, falling back to the claim's `ciWaitStartedAt` when the push time cannot be read (and in `--json` mode, where the forge is not read). The fallback timer is tied to `ciWaitHead`: in `--remote` mode `ciWaitStartedAt` applies only when `ciWaitHead` equals the PR head read from the forge; when `ciWaitHead` is missing or names a different head, the old timer is stale and is not used, so the start time is unknown and `timeoutAt` is `null` until a new cycle starts. In `--json` mode the forge head is not read, so a recorded `ciWaitStartedAt` is used as recorded. `bin/watchdog.sh` and `bin/recover.sh` call `ci_wait_info` for any stage with a PR that has pending checks, not only `ci-wait`, so a `fix`, `review` or `pr-maintenance` claim waiting on CI is held to this limit rather than `stageTimeoutMinutes`. In `--json` mode the forge is not read, so pending checks are known only when the claim records a usable `ciWaitStartedAt`: a `ci-wait` claim without one has an unknown deadline, reports `timeoutAt` `null` and is not marked stuck or at risk from the ordinary stage limit, while any other active stage without one uses the ordinary stage limit. That same start time defines both `timeoutAt` and the 70 percent at-risk threshold for every claim on the CI limit. `lastProgressAt` and `heartbeatAt` never move the CI deadline, because `bin/watchdog.sh` writes a heartbeat on each sweep while checks are pending. If neither the push time nor `ciWaitStartedAt` is known, the `ci-wait` deadline is unknown and `timeoutAt` is `null`.

`bin/watchdog.sh` and `bin/recover.sh` also exempt a claim from release or relaunch when its pull request head was pushed within `limits.stageTimeoutMinutes` (`CI_PUSH_AGE` within the stage limit). That fresh-push exemption extends the ordinary stage deadline to the PR head push time plus `stageTimeoutMinutes` when the push time is later than `lastProgressAt` and is read on `--remote`; in `--json` mode the push time is not read, so the ordinary stage deadline stays `lastProgressAt` plus `stageTimeoutMinutes`.

### `claims[].blockedBy`

Origin: claim `state.json` `overlapPr`, `overlapIssue`, `blockerIssue`, `waitingForPr` and `waitingForIssue`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `pr` | integer or null | Pull request number this claim overlaps or waits for, from `overlapPr` or, when that is null, `waitingForPr` (only while `onHold` is true) | both | No overlapping or waiting pull request recorded |
| `issue` | string or null | Ticket key this claim overlaps, depends on or waits for, from `overlapIssue` or, when that is null, `blockerIssue`, or from `waitingForIssue` when both are null (only while `onHold` is true) | both | No overlapping, blocking or waiting ticket recorded |

A hold on other work is recorded when `pr` or `issue` is non-null. `blockerIssue` is a ticket dependency hold (for example a stage that waits for another ticket to finish first), distinct from the file-overlap hold `bin/overlap.sh` records in `overlapPr` and `overlapIssue`. `waitingForPr` and `waitingForIssue` are a recorded wait set by hand on a hold with `onHold: true` to say what the claim waits for without handing it to the automatic release sweep, and they fill `blockedBy` only while `onHold` is true. `hold_kind` in `bin/lib.sh` treats all five the same way for an owner decision: none of them is an owner decision, and an overlap or blocker field wins over a recorded wait when both are set. Unlike an overlap or blocker hold, a recorded wait is never lifted, timed out or relaunched by a sweep, so the owner or Factory Lead resumes it by hand. Resuming with `onHold false` or `bin/findings.sh resume` deletes `waitingForPr` and `waitingForIssue`, and a round-limit stop by `bin/findings.sh record` deletes them too, so a claim that is not on hold never reports a recorded wait in `blockedBy`.

### `claims[].review`

Origin: claim `state.json` review fields.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `route` | string or null | Review route. The bot route stores `bot` in `reviewRoute`, and the bot timeout fallback stores `worker-fallback`. The default worker route never writes `reviewRoute` (see `tests/review-suite.sh`), so a null `route` means the default worker route; the command does not emit `worker` | both | No `reviewRoute` stored, which means the default worker route |
| `verdict` | string or null | Recorded bot review verdict mapped to lowercase from `botVerdict`: `APPROVED` becomes `approved` and `CHANGES_REQUESTED` becomes `changes-requested`. Only the bot route writes `botVerdict`; the worker route stores no verdict field (an approved worker review sets `reviewApproved` only), and `worker-fallback` stores no verdict unless a late bot reply switches the route back to `bot`, so `verdict` is null on the worker routes | both | No `botVerdict` recorded, including any worker route review |
| `approved` | boolean or null | Recorded code review approval from `reviewApproved`; `bin/review-comment.sh` sets it true on an APPROVED review on either route, and `bin/clear-approval.sh` sets it false when the pull request diff changed after the review. Rule 9b also requires the approval to be fresh for the current head when that head is known (see `reviewPostedHead` in rule 9b) | both | Not recorded or not applicable |
| `waitUntil` | string time or null | Review wait deadline, converted from the integer epoch `reviewWaitUntil` | both | No review wait is active |

### `claims[].pr`

Origin: claim `state.json` `prNumber` and the forge on `--remote`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `number` | integer or null | Pull request or merge request number from `prNumber` | both | No pull request yet |
| `url` | string or null | Forge pull request or merge request URL | both | No pull request or repository URL unknown |
| `state` | string or null | Forge state: `open`, `merged`, `closed` or `draft` | --remote | Not fetched in `--json`, forge failed or no pull request |
| `checks` | string or null | Short check summary: `passing`, `pending`, `failing` or `none` | --remote | Not fetched in `--json`, forge failed or no pull request |
| `additions` | integer or null | Lines added in the pull request, from the forge totals | --remote | Not fetched in `--json`, forge failed, no pull request, unknown, GitLab or past the lookup cap |
| `deletions` | integer or null | Lines removed in the pull request, from the forge totals | --remote | Not fetched in `--json`, forge failed, no pull request, unknown, GitLab or past the lookup cap |

`checks` is a summary string, never a per-check list. `none` means the forge reported no checks for the pull request.
`additions` and `deletions` are filled for any looked-up pull request whatever its state, and stay null in plain `--json`, for GitLab claims, past the lookup cap and when the view fails.
An unknown count is `null`, never `0`; if either count is not a non-negative integer, both are `null`, while a real `0` stays `0`.

### `claims[].worker`

Origin: policy `models`, claim `dispatchId`, `logs/factory.jsonl` and local Orca.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `role` | string or null | Role expected for the current stage or the last worker role | both | The stage has no worker role or it is unknown |
| `live` | boolean or null | True when Orca reports the current dispatch as not settled | both | Orca could not be read |
| `model` | string or null | Model id from the `worker_start` log line or policy: `models[<role>][0]`, or `ideas.models.design[0]` for `idea-design` and `ideas.models.criteria[0]` for `idea-criteria` | both | No worker model recorded |

### `claims[].workspace`

Origin: `worktree_of()` in `bin/lib.sh` (a local Orca workspace directory lookup under `~/orca/workspaces/<repo>/` matched on the lowercased issue key) and the claim branch. `state.json` has no `worktree` field; `bin/run.sh` resolves the workspace through `worktree_of()` the same way.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `name` | string or null | Worktree directory name from `worktree_of()` | both | No matching workspace directory found |
| `branch` | string or null | Claim branch, usually `factory/<issue>`; null for idea claims, which create no branch | both | No matching workspace directory or branch recorded |

### `mergeLine[]`

Origin: live entries under `state/merge-queue` and the holders of each repository's `state/locks/merge-queue-<slug>` lock (or the legacy shared `state/locks/merge-queue` lock while a repository has no per-repository lock directory).

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `place` | integer | Position in the line of its repository, starting at `1` with no gaps. It is the order as things stand now, because test results and pass-overs can change it. Consumers must use `status`, not `place`, to tell what is merging. Each repository has its own line and places restart at `1` for each repository, so several entries can be merging at once, one per repository; rows are grouped by repository slug in ascending order. | both | Never null |
| `status` | string | `merging` for the lock holder or `waiting` for a live waiting entry | both | Never null |
| `issue` | string | Ticket key, for example `ENG-101` | both | Never null |
| `repository` | string or null | Repository slug used in `claims[].repository`. For an entry it is the entry id without its final `-<pr>`. For a holder of a per-repository lock it is that lock's repository slug; for a holder of the legacy shared lock with no entry it comes from the single matching claim | both | A legacy shared-lock holder has no entry and no single claim matches its issue and pull request |
| `pr` | integer | Pull request number | both | Never null |
| `waitingSince` | string time or null | When the pull request became ready for approval: `readySince` for both merging and waiting entries. For a lock holder whose entry is gone, the newest line in `state/merge-queue/turns` whose full id is `<slug>-<pr>` for the lock's repository, or for the legacy lock the single matching claim's repository slug, or when no single claim settles the slug, the time only when exactly one configured repository has such a line; then the matching claim's `awaitingSince`, then `reviewPostedAt`. It counts from when the pull request became ready for approval, so it includes the time until the owner approved, and it is not the time the pull request joined the line. | both | Time unknown or unusable |

The lock holder decides what is merging in its repository. It appears at place 1 of that repository's line with status `merging` even when its queue entry was already pruned or still says `waiting`. An entry that says `merging` without holding the lock is left out. With no lock in a repository nothing there is merging and its first live waiting entry is place 1, so consumers read `status`, not `place`, to tell what is merging.

Entries of dead processes are left out by checking the process and its command line, not `updatedAt`, so a machine sleep does not make live entries look dead. A dead lock holder is left out too, and its repository's waiting entries keep their order starting at place 1 as `waiting`.

`mergeLine: []` means the merge queue was read and is empty. `mergeLine: null` means the line could not be read, never an empty line for unreadable data: a malformed entry, an unreadable queue or lock directory, an owner that does not fit the lock pattern, or a missing `bin/merge-queue.sh` gives `null` after a retry. The cleanup owner `cleanup-orphan-<pid>` is recognised and counts as nobody merging, so it gives a line rather than `null`, while any other owner that does not fit the lock pattern still gives `null`. A missing queue directory gives `[]`. A single malformed entry makes the whole line `null` rather than silently shifting every place, and an entry that disappears between listing and reading simply leaves the line. A bad `readySince` alone keeps the entry with `waitingSince: null`.

The line reflects live merge processes and does not have to agree with `claims[].status` or `claims[].stage`: a claim can show `merging` from its stage while its merge process is gone, or before it takes the lock, so DEV-683 checks against this list rather than claim stages. `mergeLine` carries no process id, no process command line, no pull request title and no estimate of the remaining time. The line is announced by `merge-line` in the top-level `features` array; a plugin that requires it shows "Update the factory to use this" when the name is absent. Each repository has its own line: rows are grouped by repository slug, places count from `1` within each repository, and several repositories can show a merging entry at the same time with the same fields.

### `ownerQueue[]`

Origin: claims in `awaiting-approval`, claims parked on an owner hold, and the Linear `needs-human` label on an open ticket.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `type` | string | Queue reason: `needs-human`, `decision` or `approve-merge` | both | Never null for a queue row |
| `issue` | string | Ticket key, unique across the queue | both | Never null |
| `title` | string or null | Linear issue title | --remote | Not fetched, Linear failed or ticket not found |
| `since` | string time or null | When the item entered the queue | both | Entry time unknown |
| `url` | string or null | Link to the Linear ticket | both | Linear failed or not requested, or the ticket has no URL |

### `questions[]`

Origin: the Factory Lead's `needs-you` cards from `orca bot item list --bot "Factory Lead" --status needs-you --limit 50 --json` and the per-card asked time from `orca bot item show <uid> --json`.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `botId` | string | Bot id from the card list `result.botId` | both | Never null when a row is present |
| `number` | integer | Card number `item.number`, a positive integer | both | Never null when a row is present; a card without one is left out |
| `title` | string | Card title `item.title`, control characters collapsed, paths removed and capped at 200 characters; an empty string when missing, non-string or empty after cleaning | both | Never null |
| `text` | string or null | First question `question.decisions[0].question` when it is a non-empty string, otherwise `question.gist`, cleaned the same way and capped at 500 characters | both | The card has no usable question text |
| `askCount` | integer | Length of `question.decisions` when it is a non-empty array, otherwise `1`; never below `1` | both | Never null |
| `issue` | string or null | Ticket key matched from the card's own links in the order Linear issue, pull request of the claim, current worker of the claim (see `questions rules`) | both | No link matched or links conflict at the matching level |
| `since` | string time or null | Time of the event whose id equals `question.eventId`, from `orca bot item show <uid> --json`, converted to UTC | both | Asked time could not be read, the card has no `question.eventId`, or the lookup cap was reached |
| `asks` | array of objects or null | Every open question of the card in card order (see `questions[].asks[]` and `questions[].asks[].choices[]`); missing in an older factory | both | The card's questions could not be read |

### `questions[].asks[]`

Origin: `question.decisions` of the card in order, or one plain-text question from `question.gist` or `question.text` when the card asks without decisions. All text and choices are untrusted plain text.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `id` | string | Opaque 32 lowercase hex character id for exactly this question; compare it as a whole | both | Never null when an ask is present |
| `text` | string or null | Question text cleaned to plain text and capped at 500 characters | both | Nothing was left after cleaning |
| `shortened` | boolean | True when the cleaned question text was longer than its 500 character cap | both | Never null |
| `choices` | array of objects | Answer choices in the card's order, each described in `questions[].asks[].choices[]`; `[]` when the question has no choices | both | Never null |
| `multiple` | boolean | Whether several choices may be picked | both | Never null |
| `freeText` | boolean | Whether a free text answer is allowed; always `true` because Orca always lets the owner answer in their own words | both | Never null |

### `questions[].asks[].choices[]`

Origin: `replies` of a decision in their original order. Choice text is untrusted plain text.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `label` | string or null | Choice label cleaned to plain text and capped at 200 characters | both | Nothing was left after cleaning |
| `detail` | string or null | Optional choice detail cleaned to plain text and capped at 500 characters | both | The choice has no detail or nothing was left after cleaning |
| `recommended` | boolean | Whether this choice is recommended; true on at most one choice | both | Never null |
| `shortened` | boolean | True when the cleaned label or detail was longer than its cap | both | Never null |

### `sweeps[]`

Origin: the five automations named in `automations/README.md` and the local Orca automation list.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `name` | string | `intake-sweep`, `health-sweep`, `idea-sweep`, `approval-sweep` or `score-summary-sweep` | both | Never null |
| `enabled` | boolean or null | Whether the automation is enabled in Orca | both | Orca unreachable or automation not listed |
| `lastRunAt` | string time or null | Last run time from Orca | both | Never ran or Orca unreachable |
| `lastStatus` | string or null | Last run outcome: `ok`, `failed`, `skipped` or `running` | both | Never ran or outcome unknown |

### `recent[]`

Origin: the tail of `logs/factory.jsonl`, newest first, capped at 20 entries.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `time` | string time | Log line time from `time` | both | Never null |
| `issue` | string or null | Ticket key from `issue` | both | Log line has no issue |
| `type` | string | Log line event mapped to `worker_start`, `merged` or `action` | both | Never null |
| `stage` | string or null | Stage or action name from `stage` | both | Log line has no stage |

`recent[].type` is not stored on the log line. A `logs/factory.jsonl` line carries an `event` field only for `worker_start` and `merged`; every other line has no `event`, which means its `type` is `action`. An unrecognized `event` value also maps to `action`.

### `shipped[]`

Origin: the `merged` events in the whole `logs/factory.jsonl` log, read in one local pass in both `--json` and `--json --remote` with no forge call.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `issue` | string | Ticket key, for example `ENG-101` | both | Never null |
| `title` | string or null | Linear issue title recorded when the ticket finished, control characters collapsed, local paths removed and capped at 200 characters | both | Event recorded before this field existed, or nothing left after cleaning |
| `repository` | string or null | Repository slug used in `claims[].repository` | both | Not recorded and `project` did not match a policy repository name |
| `pr` | integer | Merged pull request or merge request number | both | Never null |
| `url` | string or null | Pull request or merge request link | both | Not recorded and could not be built from a matching repository URL |
| `mergedAt` | string time | Forge merge time when recorded, otherwise the event time | both | Never null |
| `additions` | integer or null | Lines added in the pull request | both | Unknown when the ticket finished, or recorded before this field existed |
| `deletions` | integer or null | Lines removed in the pull request | both | Unknown when the ticket finished, or recorded before this field existed |

`shipped` is limited to the last 3 days and at most 50 rows, newest `mergedAt` first with ticket key as the tie break; `[]` means no shipped rows were found or the log file does not exist yet, and `null` means the log or the pass over it could not be read, which also marks the `factory-files` source failed.
Each ticket and pull request pair appears once, even when `bin/finish.sh` logged the merge more than once: the newest non-null value supplies each field, the two counts are taken together from one event, and `mergedAt` is the newest recorded forge merge time or else the earliest event time.
Events written before this change have null `title`, `additions` and `deletions` and use the event time as `mergedAt`; a recorded `repository` or plain `https://` `url` is used when present, otherwise they come from the policy repository whose name equals the event's `project`.
Unknown counts are `null`, never `0`, and a real `0` stays `0`; if either count is unknown, both are `null`.

### `sources[]`

Origin: each read the command performs.

| Field | Type | Meaning | Mode | Null meaning |
| -- | -- | -- | -- | -- |
| `name` | string | `factory-files`, `orca`, `orca-questions`, `linear` or `forge` | both | Never null |
| `state` | string | `ok`, `failed` or `not-requested` | both | Never null |
| `readAt` | string time or null | When the source was read or attempted | both | State is `not-requested` or the read never started |
| `message` | string or null | Short fixed phrase from the closed list in `sources[] rules` | both | State is `ok` |

## Enumerations

A consumer must tolerate any unknown value in every closed list and render it as plain text instead of failing.

- `sources[].state`: `ok`, `failed`, `not-requested`.
- `claims[].status`: `done`, `needs-you-gave-up`, `needs-you-approve-merge`, `needs-you-decision`, `waiting-other-work`, `waiting-reviews`, `merging`, `stuck`, `at-risk`, `working`, `requeued`.
- `claims[].worker.role`: `triage`, `architect`, `spec-validator`, `developer`, `qa-validator`, `code-reviewer`, `pr-maintenance`, `factory-lead`, `installer`.
- `claims[].pr.state`: `open`, `merged`, `closed`, `draft`.
- `claims[].pr.checks`: `passing`, `pending`, `failing`, `none`.

Known `claims[].stage` values are `claimed`, `triage`, `architect`, `spec`, `dev`, `qa`, `review`, `fix`, `ci-wait`, `pr-maintenance`, `merge-queue`, `merging`, `awaiting-approval`, `done`, `released`, `idea-design` and `idea-criteria`. Stages that need a worker are `triage`, `architect`, `spec`, `dev`, `qa`, `review` on the worker routes (`review.route` null, meaning the default worker route, or `worker-fallback`), `fix`, `idea-design` and `idea-criteria`. `pr-maintenance` is handled by `bin/recover.sh` as a merge-queue-like stage and does not require a live worker.

Other small closed lists:

- `claims[].review.route`: `worker-fallback` or `bot`; null means the default worker route. The command does not emit `worker`.
- `claims[].review.verdict`: `approved`, `changes-requested`, or null. The stored `botVerdict` values `APPROVED` and `CHANGES_REQUESTED` map to `approved` and `changes-requested`; raw uppercase values are never emitted. The worker routes store no verdict field, so their `verdict` is null.
- `ownerQueue[].type`: `needs-human`, `decision`, `approve-merge`.
- `repositories[].mergeMode`: `auto`, `onApproval`, `never`.
- `sweeps[].lastStatus`: `ok`, `failed`, `skipped`, `running`.
- `recent[].type`: `worker_start`, `merged`, `action`.

## Status rules

The status rules below are the contract, built from the factory code and settled against it. Evaluate them in order and take the first match. A letter suffix marks a rule added after the first numbering, and the table is still read top to bottom, so the existing numbers 1 to 12 and every reference to them stay valid. The 70 percent at-risk threshold is the one part of this table still open to tuning; see the note after the table.

| Order | Shown as | `claims[].status` | Rule | Factory evidence |
| -- | -- | -- | -- | -- |
| 1 | Done | `done` | Stage is `done` | `bin/finish.sh` releases the claim as `done` after a verified merge |
| 2 | Needs you: gave up | `needs-you-gave-up` | Released, Linear is `ok`, ticket still open, with `needs-human` label on it | `bin/watchdog.sh` and `bin/recover.sh` release with `needs-human`; the Linear label and open state identify a real owner handoff |
| 3 | Done | `done` | Released, Linear is `ok`, and the ticket is closed | A closed ticket is finished and inactive regardless of its labels |
| 4 | Requeued | `requeued` | Released, Linear is `ok`, ticket still open, and it does not carry `needs-human` | A released claim is not finished while its ticket is still open; for example `bin/recover.sh` resets a claim with no pull request and returns the issue to Todo with no label so intake can claim it again |
| 5 | Needs you: approve merge | `needs-you-approve-merge` | Stage is `awaiting-approval` | `bin/merge.sh` stops at `awaiting-approval` until the owner approves with the effective label or command, or merges the pull request by hand when bot merging is off (`mergeMode` `never`, where `bin/approvals.sh` ignores the label and command) |
| 6 | Needs you: decision | `needs-you-decision` | On hold with no overlap, blocker or recorded wait: `overlapPr`, `overlapIssue` and `blockerIssue` all null, and `waitingForPr` and `waitingForIssue` also null | `onHold: true` with none of those five reason fields (`hold_kind` `owner` in `bin/lib.sh`) |
| 7 | Waiting: other work | `waiting-other-work` | On hold with an overlap or blocker recorded | `onHold: true` with `overlapPr` or `overlapIssue` non-null from `bin/overlap.sh`, or `blockerIssue` non-null for a ticket dependency hold (`hold_kind` `overlap-pr`, `overlap-issue` or `blocker` in `bin/lib.sh`) |
| 7b | Waiting: other work | `waiting-other-work` | On hold with a recorded wait for another pull request or ticket: no overlap or blocker field is set, and `waitingForPr` or `waitingForIssue` is non-null | `onHold: true` with `waitingForPr` or `waitingForIssue` set by hand (`hold_kind` `waiting-pr` or `waiting-issue` in `bin/lib.sh`); `blockedBy` names what the hold waits for only while `onHold` is true, and `bin/release-holds.sh`, `bin/watchdog.sh` and `bin/recover.sh` never lift, time out or relaunch it, so the owner or Factory Lead resumes it by hand and the resume deletes `waitingForPr` and `waitingForIssue` |
| 8 | Waiting: reviews | `waiting-reviews` | Review wait still running, or bot review requested with no reply yet and still inside the bot reply timeout, or past it while the bot chat is still working and inside the hard limit | `reviewWaitUntil` is in the future, or stage `review` has `reviewRoute` `bot` with no `botReplyAt` and `now` is before `botSentAt` plus the bot reply timeout (`bot_reply_timeout` in `bin/lib.sh`, clamped to the hard cap when that is smaller), or before `botSentAt` plus the hard cap (`worker_hard_cap` in `bin/lib.sh`) when `botWorkingAt` is at or after `botSentAt`; past that deadline `bin/recover.sh` falls the claim back to `worker-fallback` instead of leaving it waiting |
| 9 | Merging | `merging` | Stage is `merge-queue` or `merging`, and not past its time limit | `bin/merge.sh` sets `merge-queue`, then `merging` before the squash merge; `bin/watchdog.sh` and `bin/recover.sh` apply the same idle-time check to these stages as any other, releasing or relaunching a merge-queue or merging claim that made no progress for `limits.stageTimeoutMinutes` (subject to the same pending-CI and fresh-push exemptions as rule 10), so these stages are not exempt from timing out |
| 9b | Merging | `merging` | Stage is `review`, `worker.live` is not true, not past its time limit, and the recorded approval is fresh: `reviewApproved` is true and either the current head is not known or `reviewPostedHead` is a non-empty string equal to the current head | `bin/review-comment.sh` records `reviewApproved` true and `reviewPostedHead` when a review approves the pull request for the current head; `bin/recover.sh` treats an approval as fresh only when `reviewPostedHead` equals the current PR head, and `bin/merge.sh` and `bin/clear-approval.sh` refresh `reviewPostedHead` when a base-only update keeps the approval, recording the local branch head they superseded in `reviewPostedLocalHead`. The current head comes from the forge on `--remote` and from a readable local `refs/heads/factory/<KEY>` ref otherwise; without `--remote`, while that local ref still equals `reviewPostedLocalHead` and differs from `reviewPostedHead`, the recorded forge head is used so a forge-only branch update does not look stale until the local ref moves. When the current head is known and `reviewPostedHead` is null, missing or different, the approval is stale and rule 9b does not match, so the ticket is never reported as merging; when the current head is not known, the claim file alone decides and rule 9b reports the recorded approval. Once fresh, stage `review` needs no worker, so the claim waits for the automatic checks or its turn in the merge queue; a live worker still reports `working` with reason `worker live`, and a claim past `limits.stageTimeoutMinutes` falls through to rule 10 `stuck` |
| 9c | Working | `working` | Stage is `qa` with a draft pull request open (claim `draftOpen` true, or on `--remote` the forge reports the pull request is a draft), not past its time limit, and the worker is not known to be gone | `bin/pr.sh --draft` sets `draftOpen` true and stage `qa` while QA runs on the draft; `bin/pr.sh --ready` clears `draftOpen` and marks the pull request ready after QA passes, and the draft stays draft on `QA: FAIL` |
| 10 | Stuck | `stuck` | A worker stage with no live worker, or an active claim past its time limit, except while the claim is healthy work in flight: pending checks within the CI limit, a pull request head pushed within `limits.stageTimeoutMinutes` (the fresh-push exemption), or an active review wait | A worker stage from the list above has `worker.live` false, or an active claim is past `timeoutAt`, unless the pull request has pending checks within `limits.ciWaitMaxMinutes`, its head was pushed within `limits.stageTimeoutMinutes` on `--remote` (`CI_PUSH_AGE`), or a review wait is running; `bin/watchdog.sh` and `bin/recover.sh` keep such claims alive instead of releasing or relaunching them |
| 11 | At risk | `at-risk` | Past 70 percent of the limit, for example 31 of 45 minutes | Elapsed time from the applicable start is past 70 percent of the applicable limit: `lastProgressAt` or, on `--remote`, the PR head push time when it is later (the fresh-push exemption), for an ordinary active stage; the CI wait start for `ci-wait` or any other active stage whose pull request has pending checks |
| 12 | Working | `working` | Everything else: any active claim that matched no earlier rule | Includes a healthy claim with no live worker in `ci-wait`, `claimed`, `review` after the bot reply, or a worker stage waiting on pending checks within the CI limit or on a recent push, and any other active claim with a live worker that matched no earlier rule |

Rule 10 has a short handover window: a worker stage with no live worker whose stage, worker finish or review route changed within the last 120 seconds reports `working` with `statusReason` `handing over to the next worker` instead of `stuck`, while `worker.live` stays false and `needsOwner` stays false. The three timestamps are `stageStartedAt`, the current worker's `dispatch.completedAt` read from `orca orchestration worker-show --dispatch <id> --json --full`, and the claim's `reviewRouteAt` written by `bin/claimctl.sh set-field` when `reviewRoute` changes value; `lastProgressAt`, `heartbeatAt`, `updatedAt` and the log are not used. A time more than 10 seconds in the future is ignored, a time up to 10 seconds in the future counts as now, and a claim past its time limit is stuck at once even inside the window.

Rules 2, 3 and 4 need Linear. If Linear is `failed` or `not-requested`, a released claim has `status` `null` because the available data cannot decide between `needs-you-gave-up`, `done` and `requeued`. No later rule replaces that null.

Rule 7b covers a hold with `waitingForPr` or `waitingForIssue` and no overlap or blocker field. Such a hold is waiting on the named pull request or ticket in the report, and an overlap or blocker field still wins over a recorded wait when both are set, so an existing overlap or blocker hold keeps rule 7 and its reason. The recorded wait is never released by `bin/release-holds.sh`, never timed out by `bin/watchdog.sh` and never relaunched by `bin/recover.sh`; the owner or Factory Lead records `onHold false` by hand after doing the work it waited for, which deletes `waitingForPr` and `waitingForIssue`, and a round-limit stop in `bin/findings.sh record` deletes them too, so `blockedBy` is empty once the claim is resumed.

Rule 9c reports a claim at stage `qa` whose pull request is still a draft as `working` with reason `draft pull request open while QA runs` while it is not past its time limit and the worker is not known to be gone; the worker stage timeout and hard cap still apply when QA stalls. Then rule 9b reports a fresh approved review at stage `review` with no live worker as `merging` with reason `review approved, waiting for the tests or the merge queue`, because the approval is finished work and the claim is waiting for the automatic checks or its turn in the merge queue. A live worker, for example a late fix push, still reports `working` with reason `worker live`. When the current pull request head is known, from the forge on `--remote` or a readable local branch ref without `--remote`, `reviewPostedHead` must be present and equal to it; a different head or a null or missing `reviewPostedHead` is a stale approval and the claim falls through to the later rules instead of `merging`. A base-only update carried over by `bin/merge.sh` or `bin/clear-approval.sh` records the local branch head at that time in `reviewPostedLocalHead`, so without `--remote` an unchanged local ref still behind the forge head trusts `reviewPostedHead` instead of reporting the claim as working or stuck, and once that local ref moves it is compared with `reviewPostedHead` again. When the current head is not known, the report does not guess: rule 9b reports the recorded `reviewApproved` from the claim file, so `merging` then means the claim records an approval and no readable head contradicts it, not that the approval was checked against the latest push. A review that is really running still shows the reviewer: on the bot route with no `botReplyAt` yet and inside the bot reply timeout the claim is `waiting-reviews` with reason `bot review requested, no reply yet` and `review.route` `bot`, and on the worker route with a live worker it is `working` with reason `worker live` and `worker.role` `code-reviewer`; `worker.role` stays null for the bot route.

Rule 12 is the fallback for every active claim that matched no earlier rule. It extends the ticket's rule "Everything else with a live worker" to also cover a healthy claim without a live worker in `ci-wait`, `claimed` or `review` after the bot reply: the ticket's rule left those unmatched, and they are Working, not Stuck. Rule 3 keeps Done for a released claim whose ticket is closed, not only for a released claim with the `needs-human` label removed. Rule 4 adds the Requeued status for a released claim whose ticket is still open without the `needs-human` label, since `bin/recover.sh` can reset a claim back to Todo with no label for intake to claim again, which is neither Done nor a `needs-you-` status. These are settled parts of the contract, decided from how `bin/watchdog.sh`, `bin/recover.sh` and `bin/finish.sh` actually behave, not open proposals.

Rules 8 and 9 are themselves bounded by a deadline, so neither leaves a claim waiting forever. A bot review reply wait (rule 8's second clause) ends at `botSentAt` plus the bot reply timeout, clamped to the worker hard cap when that is smaller, or plus the worker hard cap when `botWorkingAt` is at or after `botSentAt`; once that deadline passes and the claim still has no live worker, it no longer matches rule 8 and instead falls to rule 10 (Stuck), matching `bin/recover.sh`, which relaunches the stage on the worker-fallback route once the chat is stopped (closed or missing) or silent (not closed and no active turn) or the hard limit is reached rather than leaving the bot wait open. A `merge-queue` or `merging` claim (rule 9) stops matching rule 9 once it is past its time limit and falls to rule 10 the same way `bin/watchdog.sh` and `bin/recover.sh` release or relaunch it after the ordinary idle check, subject to the same pending-CI and fresh-push exemptions rule 10 already carries. Rule 10's exemptions for pending CI within its budget and for a recent push are not proposals: `bin/watchdog.sh` and `bin/recover.sh` keep a claim alive under both conditions today, for every active stage including `merge-queue` and `merging`, so a status command that reports those claims stuck without checking the exemptions would disagree with the running factory.

For an ordinary active stage, the applicable limit is `limits.stageTimeoutMinutes` (45 minutes) measured from `lastProgressAt`, or from the PR head push time on `--remote` when that push time is later, matching the fresh-push exemption in `bin/watchdog.sh` and `bin/recover.sh`; the at-risk threshold is 70 percent of it (about 31 of 45 minutes). For `ci-wait`, and for any other active stage whose pull request has pending checks, the applicable limit is `limits.ciWaitMaxMinutes` (60 minutes), measured from the PR head push time read from the forge, or from the claim's `ciWaitStartedAt` when the push time cannot be read and `ciWaitHead` matches the current head, as `ci_wait_info` in `bin/lib.sh` measures it. `bin/watchdog.sh` and `bin/recover.sh` apply that limit to any stage with a pending-check pull request, so a `fix`, `review` or `pr-maintenance` claim waiting on CI is not judged against `stageTimeoutMinutes`. The CI at-risk threshold is 70 percent of 60 minutes (42 minutes). Neither the CI deadline nor its threshold moves with `lastProgressAt` or `heartbeatAt`. In `--json` mode the forge is not read, so the fresh-push time is unknown and the fresh-push exemption is not applied; pending checks are known only when the claim records `ciWaitStartedAt`, and a `ci-wait` claim without a usable `ciWaitStartedAt` has an unknown deadline instead of the ordinary stage limit.

The thresholds are a starting proposal, not a fixed constant. In the measured run, 90 percent of build stages reached the next recorded event within 23.6 minutes, yet five of ten active tickets were past 31 minutes when that was measured. Expect to tune the 70 percent threshold later; tuning it is a documented change and not a contract break.

`statusReason` names the matched rule with a short fixed phrase:

| `status` | `statusReason` |
| -- | -- |
| `done` | `stage is done` or `released, ticket closed` |
| `needs-you-gave-up` | `released, ticket open with needs-human label` |
| `requeued` | `requeued, ticket open without needs-human label` |
| `needs-you-approve-merge` | `stage is awaiting-approval` |
| `needs-you-decision` | `on hold, no overlap or blocker recorded` |
| `waiting-other-work` | `on hold, overlap or blocker recorded` or `on hold, waiting for a recorded pull request or ticket` |
| `waiting-reviews` | `review wait still running` or `bot review requested, no reply yet` |
| `merging` | `stage is merge-queue` or `stage is merging` or `review approved, waiting for the tests or the merge queue` |
| `stuck` | `worker stage with no live worker` or `past the time limit` |
| `at-risk` | `past 70 percent of the stage time limit` or `past 70 percent of the CI wait limit` |
| `working` | `worker live`, `active claim, no earlier rule matched`, `handing over to the next worker` or `draft pull request open while QA runs` |

`needsOwner` is true for `needs-you-gave-up`, `needs-you-approve-merge` and `needs-you-decision`, and false otherwise. It is computed from `claims[].status` alone, so no Orca card sets it and the new `questions` list never changes it.

## The three traps

### A finished worker is not always a problem

A worker can finish normally and exit while its pull request sits in bot review. A missing worker is stuck only in a stage that needs one: `triage`, `architect`, `spec`, `dev`, `qa`, `review` on the worker routes (`review.route` null or `worker-fallback`), `fix`, `idea-design` and `idea-criteria`. Do not mark a claim stuck in `review` on the bot route, `claimed`, `awaiting-approval`, `merge-queue`, `merging`, `ci-wait`, `pr-maintenance`, `done` or `released` just because no live worker is present. Do not mark a worker stage stuck while its pull request has pending checks within `limits.ciWaitMaxMinutes` or its head was pushed within `limits.stageTimeoutMinutes` (the fresh-push exemption). The product observation behind this rule was a ticket whose last worker had finished normally while its pull request was in bot review.

### "NEEDS HUMAN" in the log is not a request to the owner

`bin/merge.sh` writes `NEEDS HUMAN` to `logs/factory.jsonl` for every failed merge condition. It appeared 153 times in 14 days, mostly for routine fixes. The owner signal is the Linear `needs-human` label on an open ticket (including ops-only tickets with no claim), not the log text. Status rules and `ownerQueue` never treat a `NEEDS HUMAN` log line as an owner request.

### CI has a longer limit

Running checks can extend the wait to `limits.ciWaitMaxMinutes`, which is 60 minutes from the last push, as `ci_wait_info` measures it. A `ci-wait` claim, and any other active claim whose pull request has pending checks, is judged against that limit and must not be marked stuck or at risk using `stageTimeoutMinutes` (45 minutes). `bin/watchdog.sh` and `bin/recover.sh` apply `ci_wait_info` to any stage with a pending-check pull request, so a `fix`, `review` or `pr-maintenance` claim can be on the CI limit too. The deadline and the at-risk threshold of 70 percent of the CI limit run from the PR head push time read from the forge, falling back to `ciWaitStartedAt` only when `ciWaitHead` matches the current head, and never from a heartbeat that `bin/watchdog.sh` writes while checks are pending. A claim whose pull request head was pushed within `limits.stageTimeoutMinutes` is also kept alive by `bin/watchdog.sh` and `bin/recover.sh` (the fresh-push exemption), so a recent push is not stuck just because `lastProgressAt` is older.

## `ownerQueue` rules

`ownerQueue` lists each ticket once, even when two sources report the same ticket.

Sources:

- `needs-human`: an open Linear ticket with the `needs-human` label, whether or not it has a released claim. This includes ops-only child tickets created by `bin/idea-split.sh`, which adds `needs-human` so intake never claims them.
- `decision`: a claim parked on `onHold: true` with none of `overlapPr`, `overlapIssue`, `blockerIssue`, `waitingForPr` or `waitingForIssue` (`hold_kind` `owner` in `bin/lib.sh`). A recorded wait with `waitingForPr` or `waitingForIssue` is not a `decision` and does not appear in `ownerQueue`.
- `approve-merge`: a claim in stage `awaiting-approval`.

When more than one source points at the same ticket, keep one row and choose `type` by this precedence, first match wins:

1. `needs-human`
2. `decision`
3. `approve-merge`

Rows are de-duplicated by `issue`. `title` and `url` are null when Linear was not requested or failed; the row is still present when a local source such as a claim in `awaiting-approval` or on an owner hold reports it. A failed Linear source is not evidence that no ticket carries the `needs-human` label.

`ownerQueue` can be `[]` or partial when Linear is `failed` or `not-requested`. Local claims still contribute rows that do not need Linear. A consumer must check `sources[]` before treating `[]` as no owner work; for this list, `[]` means the command emitted no rows, not that every contributing source was read successfully.

## `questions` rules

`questions` lists the Factory Lead's open `needs-you` cards, oldest first by `since` and then by `number` ascending, with rows whose `since` is null last ordered by `number`. It is `null` when the cards cannot be read and `[]` when the read succeeded and no card is open. A failed, timed-out, non-`ok` or wrong-shaped page read, an unusable `botId`, an invalid `nextCursor`, a repeated `nextCursor`, or a cursor still left after `FACTORY_STATUS_MAX_QUESTION_PAGES` pages makes the list `null` and sets `sources[]` `orca-questions` to `failed` with message `orca questions read failed`; a truncated list is never emitted as a complete one. A failed, timed-out or wrong-shaped `orca bot item show <uid> --json`, a card without a matching event id, and a card past `FACTORY_STATUS_MAX_QUESTION_LOOKUPS` leave only that card's `since` null while `orca-questions` stays `ok`. When more cards need a lookup than `FACTORY_STATUS_MAX_QUESTION_LOOKUPS` allows, the cards with the oldest numeric `createdAt` timestamp from the list are looked up first, and cards without a numeric `createdAt` follow in list order, so the newest cards past the cap keep `since` null instead of hiding older cards.

Each row's `asks` carries every open question of the card in card order, or one plain text question from `question.gist` or `question.text` when the card asks without decisions. A missing `asks` key means an older factory, so the choices are unknown; the consumer falls back to the row's `text` and `askCount` and never shows the card as having no open question. `asks` is `null` when that card's questions could not be read: a card without a `question` key, a non-object `question`, an unsafe or missing `uid` or `question.eventId`, `partiallyAnswered` true, a `waitingAsk` that differs from `question.eventId`, a `decisions` value that is present but not an array, any malformed decision or choice, more than one recommended choice in one decision, or a failure while computing ids. One unreadable card gives `asks: null` on that row while the `orca-questions` source stays `ok`. `asks` is `[]` only when the card was read and really asks nothing, including a `question` that is null with no `waitingAsk`. A failed card list still reports `questions: null` and a failed `orca-questions` source. `askCount` keeps its meaning and is `1` even when `asks` is `[]` or `null`; the other existing fields stay as they were.

Each ask has an opaque `id` of 32 lowercase hex characters, built from the raw card and question values before cleaning and shortening: the card `uid`, `question.eventId`, question index, raw question text, raw choices and `multiple`. Compare ids as a whole and store the whole id with an answer. The same card gives the same id between runs, including when another card is listed before it. The id changes when the question text, any choice label or detail, choice order, the recommendation, `multiple` or `eventId` changes, including a change past a length cap or inside a removed path, and when the question is asked again. If any ask of a card has no valid id, that card's `asks` is `null`.

Question text and choices are untrusted plain text. `text`, `label` and `detail` are cleaned like `title` and `text` so control characters and filesystem paths are removed, and capped at 500, 200 and 500 characters; each becomes `null` when nothing is left after cleaning, and `detail` is also null when the choice has no detail. `shortened` is true exactly when the cleaned value before the cap was longer than its cap; removing a path does not count as shortening. On a choice it is true when the label or the detail was shortened. `choices` is `[]` when the question has no choices, `recommended` is true on at most one choice, `multiple` says whether several choices may be picked, and `freeText` is always `true` because Orca always lets the owner answer in their own words.

The command reads page 1 with `orca bot item list --bot "Factory Lead" --status needs-you --limit 50 --json` in the same parallel round as the other Orca reads, runs the later card rounds up to `FACTORY_STATUS_MAX_QUESTION_PAGES` (default 5) pages together with the `orca automations runs` round and, in `--remote` mode, alongside the Linear and forge round so they never add a serial round to the Orca or remote reads, waits for the card worker only just before the final `jq`, treats a repeated cursor as an incomplete read, and reads asked times in one parallel round of `orca bot item show <uid> --json` for at most `FACTORY_STATUS_MAX_QUESTION_LOOKUPS` (default 25) cards inside the shared `FACTORY_STATUS_QUESTIONS_TIMEOUT` (default 6 seconds) budget. The slowest local path is therefore the first round of at most 8 seconds plus the longer of the 8 second automations runs round and the 6 second questions budget, 16 seconds with the defaults and local work, inside the 20 second plugin limit.

A card's `issue` is matched only through the card's own links, level by level; the first level that resolves wins, and a conflict at that level gives `null` without falling through. Level 1 is Linear links (`kind` `url` matching `^https://linear\.app/[A-Za-z0-9._~%-]+/issue/([A-Za-z0-9]+-[0-9]+)`), where one distinct ticket key wins and two or more give `null`. Level 2 is pull request links (`kind` `pr` with ref `<owner>/<repo>#<n>` or a GitHub pull request URL), matched against claims whose pull request number is `<n>` and whose own owner and repository equal the link's owner and `<repo>` case-insensitively (taken from the claim's pull request URL or its repository, never the policy slug); one distinct claim key wins and two or more give `null`. Level 3 is worker links (`kind` `dispatch` with ref matching `^ctx_[A-Za-z0-9]{1,64}$`), matched against the claims' current `dispatchId`; one distinct claim key wins and two or more give `null`. A level that needs claims gives `null` when the claims read failed.

An open Orca card is reported in `questions` only: it is never an `ownerQueue` row, never sets `needsOwner` and never changes `ownerAction`. The read fills `questions` and the `orca-questions` source row only and never changes the `orca` row, `claims`, `sweeps` or the exit code. Title, text and `asks` carry no control characters or filesystem paths from `$HOME`, `/Users`, `/home`, `/var`, `/private`, `/tmp` and other standard roots. Choices now appear in `asks` only; comments, attachments, chat ids, descriptions and link refs are still never emitted. Path cleaning starts where one of those roots, or `$HOME` when the home folder lies elsewhere, begins at a word boundary, after `:`, `=`, an opening bracket, a quote, a backtick or a Markdown `_` or `*`, or after a `file://` or `file://localhost` prefix, which is removed together with its path. From there everything up to the next whitespace, quote, backtick or angle bracket belongs to the path and is removed, whatever the characters are: hidden names such as `.ssh` and `.env`, `..`, dots, commas and brackets inside a name, and non-ASCII letters. Only trailing sentence punctuation (`.`, `,`, `;`, `:`, `!`, `?`) and a closing bracket that was not opened inside the path are given back, so `(/tmp/a(1).txt).` leaves `().` and prose after a comma or other punctuation is kept. A space ends the path with two exceptions: a space escaped with a backslash, and a directory name of two or three words that each start with a capital letter or digit, do not end in punctuation and are followed by `/`, as in `/Users/alice/My Project/.env`. Web links, including ones that contain `/home/` or `/tmp/`, relative paths such as `docs/guide.md` and slash words such as `and/or`, `A/B` and `24/7` are unchanged. Known limits: a path with an unescaped space in its last name, or in a directory name that is lowercase or longer than three words, is removed only up to the space. Two or three capitalised or numbered words directly after a path that has no punctuation behind it are removed with it when the last one contains a slash, as in `/tmp/Cache 24/7`. Text glued to a path without whitespace is removed with it, including Markdown markers and characters such as `…` or `|`. A `~/` path is not treated as a path, and a bare root such as `/tmp` with nothing after it is kept. The local home folder path is also removed wherever else it appears, even inside a web link. `title` is always a string, empty only when nothing usable remains after cleaning.

## `sources[]` rules

`sources[]` always has one row for each of `factory-files`, `orca`, `orca-questions`, `linear` and `forge`.

- `factory-files`: policy, claims and logs under `~/.orca/software-factory`. Read in both modes.
- `orca`: local Orca workspace, worker and automation listings. Read in both modes.
- `orca-questions`: the Factory Lead's `needs-you` cards and per-card asked-time lookup. Read in both modes.
- `linear`: Linear titles, labels and issue state. Read only with `--remote`; otherwise state is `not-requested`.
- `forge`: GitHub checks or GitLab pipeline state. Read only with `--remote`; otherwise state is `not-requested`.

`message` is one short fixed phrase from this closed list, or `null` when `state` is `ok`:

- `factory files read failed`
- `orca not reachable`
- `orca questions read failed`
- `linear read failed`
- `github checks read failed`
- `gitlab checks read failed`
- `remote not requested`

`message` is never raw stderr, never a token, never a URL and never a ticket title. A failed source is never shown as "nothing to do": the consumer checks `sources[]` and reports the failure alongside any partial data.

## Size budget

The output must stay far under the 1 MB plugin answer limit:

- `claims[]` includes every active claim and at most the 50 most recently updated finished claims.
- `recent[]` holds at most the 20 newest entries.
- `shipped[]` holds at most 50 rows; its titles come from the local log, cleaned and capped at 200 characters.
- `claims[].pr.checks` is one short summary string, not a per-check list.
- No free text field carries worker output, logs, issue descriptions, diffs or error output.
- Only the fields in this contract are emitted; Orca and forge payloads are never passed through.
- Titles are the only free text carried per claim or queue row, and the claim and queue titles come only from Linear on `--remote`.

## Example outputs

All example files are complete outputs of the documented shape. All data in them is invented: ticket keys use the `ENG-` prefix and repositories use `acme/storefront` and `acme/billing`. No real ticket key, real repository, real title or secret appears in them.

| Example file | What it shows |
| -- | -- |
| [working.json](status-examples/working.json) | Working: a live developer on a build stage, a bot code review awaiting its reply, a claim in a merge-stage review wait with a converted review wait deadline, an approved review waiting for the tests or the merge queue, and a two-row merge line with one merging and one waiting pull request |
| [at-risk.json](status-examples/at-risk.json) | At risk: a live worker past 70 percent of the stage time limit |
| [stuck.json](status-examples/stuck.json) | Stuck: a worker stage with no live worker |
| [on-hold.json](status-examples/on-hold.json) | On hold: one claim needing an owner decision, one waiting on other work because of a file overlap, one waiting on other work because of a blocker ticket dependency, and one waiting on other work on a recorded pull request wait |
| [awaiting-approval.json](status-examples/awaiting-approval.json) | Waiting for approval: a green reviewed pull request in `awaiting-approval` on an `onApproval` repository, and a second one on an `auto` repository where a per-ticket label forced approval |
| [gave-up.json](status-examples/gave-up.json) | Gave up: a released claim whose open ticket carries `needs-human` |
| [nothing-active.json](status-examples/nothing-active.json) | Nothing active: `claims: []` with every source `ok` and a live owner pause in `factory.intakePause` |
| [failed-source.json](status-examples/failed-source.json) | Failed source: a failed Linear source with claims present and their `title` and `issueUrl` null, and `mergeLine` null |
