# Factory reports JSON contract

This document defines the output of `bin/reports.sh show --json --days 7|30`, the read-only reports command a dashboard plugin or other consumer can run to show the factory's quick reports in one versioned JSON answer.

## What the command is and what it is not

`bin/reports.sh show --json --days 7` and `bin/reports.sh show --json --days 30` print one JSON object that carries three quick reports (`workers`, `mergedPullRequests` and `scores`), the slow reports stored in `state/reports`, the last refresh status and a short daily history.

The command is read only. A bounded `jq` step of at most one second first reads `state/reports/state.json`, `state/reports/history.json` and `intake-policy.json` and cleans the stored names, under its own fixed limit that does not depend on the quick reports. Then it calls `bin/worker-report.sh --json --no-usage --days N` once and `bin/score-summary.sh --json --days N` once out of one shared 9 second budget, with up to 6.5 seconds for the worker report and up to four seconds for the score report. It does not calculate the slow reports a second time, writes no file and no temporary directory, and makes no network, git, forge or Orca call. It does not source `bin/lib.sh` and does not add itself to `state/running`. Running is decided by a shared non-blocking `flock` probe on an existing `refresh.lock` and creates no file.

`bin/reports.sh refresh --json [--daily]` starts or declines a background refresh. `--json` is required and each flag may be given once. Unknown, repeated or missing flags exit `2` with a message on stderr and nothing on stdout. It exits `0` with one JSON object `{schemaVersion, generatedAt, result, message}` where `result` is `started`, `running`, `fresh` or `not-due`: `started` means a detached refresh was started, `running` means one already holds the lock and nothing was started, `fresh` means nothing is due and nothing was started, and `not-due` means `--daily` already started a refresh on this UTC day. It exits `1` with nothing on stdout when `jq` or `perl` is missing or the state folder cannot be written. `bin/reports.sh refresh` passes its arguments to `bin/reports-refresh.sh refresh` with `exec`.

The refresh state lives in `~/.orca/software-factory/state/reports/` with `refresh.lock`, `state.json`, `history.json` and `work/`. The launcher takes a kernel `flock` exclusive lock through `perl`, retrying up to five times 50 milliseconds apart while `show` probes the lock briefly. It forks a detached child in its own session at nice 19 that keeps the lock descriptor open across `exec` and runs `reports-refresh.sh run`. A second request returns `running`. The runner checks again what is due while it holds the lock, so two requests close together never calculate twice. It sources `bin/lib.sh` with `FACTORY_READONLY=1`, `FORGE_READONLY=1` and `FACTORY_DEFER_PROJECT=1`, writes no `state/running` record, takes no factory lock and no check slot, and never calls Orca or an AI model.

Tokens and conversation size are due when the last good result and the last attempt are both at least 10 minutes old. Merge times are due per repository when the last read started at least 60 minutes ago, and that start time is saved before the first forge call so a failed or stopped read counts too. A time in the future counts as due. Repositories come from the policy projects grouped by repository slug, and two projects that share a slug are read once under the first project. Due repositories are attempted oldest attempt first, and a repository skipped because the total time ran out gets no new attempt time, so later repositories are not starved. A normal request with nothing due returns `fresh`; `--daily` skips `fresh` so today's history entry is always written.

One run is limited to 60 minutes and each step gets the smaller of its own limit and the time left: 20 minutes for tokens and cost (`usage.sh --json --days 7`), 20 minutes for conversation size (`context-size.sh --json --days 1`) and 10 minutes per repository for merge times (`merge-metrics.sh --project KEY --days 7 --limit 20 --json`). `FACTORY_REPORTS_STEP_TIMEOUT` and `FACTORY_REPORTS_TOTAL_TIMEOUT` are test hooks in seconds. Steps run one after another and each result is saved as soon as it is ready. The step limiter runs each command in its own process group and kills the whole group on timeout, TERM, INT or HUP and when its parent is gone. `TMPDIR` for the steps is `state/reports/work`, emptied at the start and the end while the lock is held. Before each GitHub repository, `cr_rate_left` reads the remaining core API calls under the same step limiter with a 30 second limit capped by the total time left, and the remaining merge time budget is calculated after that read. Below 2500, which is the 2000 call reserve for intake and merging plus a fixed 500 call budget for the coming read, when the call cannot be read or when it times out, that repository is skipped with the fixed reason `GitHub limit is low`. On GitLab `cr_rate_left` exits `FG_UNSUPPORTED` and the read goes on.

Every answer is checked for its shape with `jq` before use and a wrong shape is a failure. A tokens answer with `complete: false` and `totals: null` from `usage.sh` is also treated as a failed report, so it keeps the last good result and does not write history. A conversation-size answer with no source in `ok` or `partial` and at least one source `unreadable` is treated as a failed report, so it keeps the last good result and does not overwrite history; otherwise it keeps its `complete` flag and each source's `name` and `status` in stored data and history, without source messages, so an unreadable or missing source is never shown as a healthy empty report. Merge time rows for repositories removed from the policy or added to `excludedProjects` are dropped from `state.json` by the refresh runner while it holds the lock, never by a request that returns `fresh`, and `show` lists only rows for repositories in the current policy. When a policy project keeps its repository slug but changes its name, the refresh runner updates the `project` on its stored merge row and `show` uses the current policy project name on missing history days. If the policy is missing, unreadable, not valid JSON or has no `repositories` object, the run records the merge-time problem `policy could not be read`, prunes nothing and ends as `partial` or `failed`, never `ok`. `state.json` and `history.json` are written to a temporary file in the same folder, checked that they parse, and moved into place, so a reader sees the old file or the new one and never a half-written file. A leftover temporary file is ignored. An unreadable `state.json` or `history.json` is renamed to `<name>.bad` and a new one is started. `show` returns `slowReports` as `unavailable` when `state.json` cannot be read or is broken, and `history` as `unavailable` when `history.json` exists but cannot be read or is broken or when the bounded stored-state read fails or times out, while the other fields still answer. Each report keeps `attemptAt`, `outcome` (null while running) and `good` with `calculatedAt`, `period` and `data`; a failed, timed out or stopped attempt changes only the attempt and outcome, never `good`. Stored data keeps numbers and names only and drops free text such as merge metric reasons, source messages, session and dispatch ids and issue lists.

`history.json` holds one factory entry per UTC day for tokens, cost and conversation size and one entry per UTC day and repository for merge times. Results calculated during a refresh are stored under the UTC day of their own `calculatedAt`, so a refresh that crosses midnight writes each result under its calculation day. Each value is the rolling window as of that day, not that day's own total. A later refresh on the same day replaces only the sections that succeeded. After the due check, any missing section for the current UTC day is filled from a stored result that was fresh at the time of that due check (600 seconds for tokens and conversation size and 3600 seconds per repository), even when it was calculated on the previous day, so a daily run just after midnight does not leave a gap even when a later step crosses the freshness window, and a failed recent attempt with old data leaves the day missing. Only days with data are stored, the newest 400 UTC days including today are kept, and `show` adds missing days with `missing: true` and null sections.

The health precheck starts the daily refresh once per UTC day right after its enabled, install lock and `claimctl.sh` checks and before the first path that can exit `0`, with `[ "${FACTORY_REPORTS_SWEEP:-1}" = 0 ] || [ ! -x "$SF/bin/reports.sh" ] || "$SF/bin/reports.sh" refresh --json --daily </dev/null >/dev/null 2>&1 || true`. It never changes the precheck exit code or output and never wakes the AI. The UTC day is saved when a daily run starts, so a failed run is not repeated that day; `running` does not use up the day. `FACTORY_REPORTS_SWEEP=0` is for test suites.

The command accepts `show` first, then `--json` and `--days 7|30` once each in either order. Any other argument, a repeated flag, a missing value or a period other than `7` or `30` exits `2` with a message on stderr and nothing on stdout. It exits `0` whenever an answer is printed, even when every report failed. It exits `1` with nothing on stdout when `jq` is missing or the answer cannot be built.

## Versioning

`schemaVersion` is an integer and is currently `1`.

- Adding a field keeps version `1`.
- Removing a field, renaming a field, or changing the meaning of a field raises `schemaVersion`.
- A consumer supports the current version and the previous version.
- A consumer ignores fields it does not know.
- A consumer renders an unknown `state` or an unknown `message` as plain text instead of failing.

Top-level `days` repeats the requested period, `7` or `30`.

## Time format and periods

Every time in the output uses one UTC format: `YYYY-MM-DDTHH:MM:SSZ`, the format the factory writes with `date -u +%FT%TZ`.

All days are UTC days. The first day of the period and the last day are partial days. A day the log covers with no merges is `0`; a day before the first line of the log is `null`. Null is never the same as zero.

Each report has its own `calculatedAt`, which is when that report's script finished or when the report was checked, and is never `null`. Its `period` has the requested `days`, its `from` time and its `to` time. `from` is the script's `cutoff` when the script answered, otherwise it is computed from the command's own clock. `to` is the report's `calculatedAt`.

## States and messages

Each report carries its own state. One failed report does not hide the other reports. The first matching state wins:

| State | When |
| -- | -- |
| `not-installed` | The report script is not beside `reports.sh` |
| `no-data` | The source file is missing or empty |
| `unavailable` | The source exists but is not a readable regular file (including a dangling link), or has content but no JSON object |
| `unavailable` | The script fails, times out, or gives an answer of the wrong shape, or the report's `data` is over 300000 bytes |
| `no-data` | `log_lines` is `0` for workers and merged pull requests, or `total_entries` is `0` for scores |
| `ok` | Otherwise |

`data` is an object only for `state` `ok`. For every other state `data` is `null`, never zeros.

`message` is `null` for `ok`. For every other state it is one phrase from this closed list, and it never carries stderr, a path or any other free text:

- `report script not installed` for `not-installed`.
- `no data` for `no-data`.
- `report unavailable` for `unavailable`.

An empty period gives `no-data` with `data: null`. An active log with no merges gives `ok` with real zeros and `workersPerMergedPullRequest: null`. Scores where every entry failed give `ok` with empty lists and the `failed` count. `score-summary.sh` answers zeros when the score file is missing or has no entries; `reports.sh` never passes those zeros on as `ok`.

## Field reference

Each field table names the field, its JSON type and its meaning. A Type column ending in ` or null` is the documented nullable set.

### Top level

| Field | Type | Meaning |
| -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` |
| `generatedAt` | string time | When the command generated the output |
| `days` | integer | Requested period, `7` or `30` |
| `reports` | object | The three quick report objects: `workers`, `mergedPullRequests` and `scores` |
| `refresh` | object | Status of the last background refresh |
| `slowReports` | object or string | The stored slow reports, or the string `unavailable` when the state file cannot be read |
| `history` | object or string | Short daily history for the requested 7 or 30 UTC days, oldest first, or the string `unavailable` when the history file cannot be read or is broken |

### `reports.workers`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | State of this report |
| `message` | string or null | Fixed phrase for a non-`ok` state, `null` for `ok` |
| `calculatedAt` | string time | When this report's script finished or was checked |
| `period` | object | Period of this report |
| `data` | object or null | Report data, an object only for `ok` |

### `reports.workers.period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Requested period, `7` or `30` |
| `from` | string time | Start of the period, the script cutoff when it answered, otherwise computed by `reports.sh` |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `reports.workers.data`

| Field | Type | Meaning |
| -- | -- | -- |
| `workersStarted` | integer | Worker starts in the period |
| `workersOnMerged` | integer | Workers on tickets that merged in the period |
| `mergedPullRequests` | integer | Unique merged pull requests in the period |
| `mergedTickets` | integer | Tickets with a merged pull request in the period |
| `workersPerMergedPullRequest` | number or null | Workers on merged tickets divided by merged pull requests, `null` when there are no merges |
| `byStage` | array of objects | Workers per stage, see `reports.workers.data.byStage[]` |

### `reports.workers.data.byStage[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `stage` | string or null | Stage name from the log, cleaned and capped at 100 characters |
| `workers` | integer | Worker starts in that stage |

### `reports.mergedPullRequests`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | State of this report |
| `message` | string or null | Fixed phrase for a non-`ok` state, `null` for `ok` |
| `calculatedAt` | string time | When this report's script finished or was checked |
| `period` | object | Period of this report |
| `data` | object or null | Report data, an object only for `ok` |

### `reports.mergedPullRequests.period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Requested period, `7` or `30` |
| `from` | string time | Start of the period, the script cutoff when it answered, otherwise computed by `reports.sh` |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `reports.mergedPullRequests.data`

| Field | Type | Meaning |
| -- | -- | -- |
| `total` | integer | Unique merged pull requests in the period, equal to both list sums |
| `logStartedAt` | string time or null | Earliest valid timestamp in the whole log, `null` when the log has none |
| `policyRead` | boolean | Whether `intake-policy.json` was read as a JSON object |
| `byDay` | array of objects | Merged pull requests per UTC day, oldest first, see `reports.mergedPullRequests.data.byDay[]` |
| `byRepository` | array of objects | Merged pull requests per project, see `reports.mergedPullRequests.data.byRepository[]` |

### `reports.mergedPullRequests.data.byDay[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `day` | string or null | UTC day, or `null` for the extra row for merges outside the day range |
| `merged` | integer or null | Merged pull requests that day, `null` for a day before the log starts |
| `partial` | boolean | True for the first day, the last day and the day of the log's first line |

There is one row per UTC day from the cutoff day to today, oldest first, so `days + 1` rows. A day the log covers with no merges is `0`; a day before the day of `logStartedAt` is `null`; `partial` is true for the cutoff day, today and the day of the log's first line. A merge whose time is not a valid timestamp inside that range goes in one extra row with `day: null`, only when needed. Both `byDay` and `byRepository` are built from the unique `(issue, pr)` pairs behind `total`: a pair logged twice counts once at its earliest line. Broken log lines are skipped. Two projects can share one repository slug. A project that is not in the policy keeps its name with `repository: null`, and a policy that is missing or not a JSON object sets `policyRead: false` with every `repository` `null`.

### `reports.mergedPullRequests.data.byRepository[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `project` | string or null | Project name from the log, cleaned and capped at 100 characters |
| `repository` | string or null | Repository slug mapped through `intake-policy.json`, `null` when unmapped or unreadable |
| `merged` | integer | Unique merged pull requests for that project |

### `reports.scores`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | State of this report |
| `message` | string or null | Fixed phrase for a non-`ok` state, `null` for `ok` |
| `calculatedAt` | string time | When this report's script finished or was checked |
| `period` | object | Period of this report |
| `data` | object or null | Report data, an object only for `ok` |

### `reports.scores.period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Requested period, `7` or `30` |
| `from` | string time | Start of the period, the script cutoff when it answered, otherwise computed by `reports.sh` |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `reports.scores.data`

| Field | Type | Meaning |
| -- | -- | -- |
| `totalEntries` | integer | Score entries in the period, including failed and no-review entries |
| `validTotal` | integer | Valid score entries in the period |
| `failed` | integer | Failed entries |
| `noReview` | integer | No-review entries |
| `judges` | array of objects | Scores per judge and scorer, see `reports.scores.data.judges[]` |
| `developerModels` | array of objects | Scores per developer model, see `reports.scores.data.developerModels[]` |
| `lowScoreReasons` | array of objects | Most common reasons for low scores, see `reports.scores.data.lowScoreReasons[]` |

### `reports.scores.data.judges[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `judgeModel` | string or null | Judge model from the score, cleaned and capped at 100 characters |
| `scorer` | string or null | Scorer name from the score, cleaned and capped at 100 characters |
| `total` | integer | Valid scores from that judge and scorer |
| `excellent` | integer | Scores labelled `excellent` |
| `good` | integer | Scores labelled `good` |
| `weak` | integer | Scores labelled `weak` |
| `fail` | integer | Scores labelled `fail` |
| `low` | integer | Weak plus fail scores |
| `lowShare` | number | Low scores divided by total, rounded to three decimals |

### `reports.scores.data.developerModels[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `model` | string or null | Developer model from the score, cleaned and capped at 100 characters |
| `total` | integer | Valid scores for that developer model |
| `excellent` | integer | Scores labelled `excellent` |
| `good` | integer | Scores labelled `good` |
| `weak` | integer | Scores labelled `weak` |
| `fail` | integer | Scores labelled `fail` |
| `low` | integer | Weak plus fail scores |
| `lowShare` | number | Low scores divided by total, rounded to three decimals |

### `reports.scores.data.lowScoreReasons[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `reason` | string or null | Cleaned reason, capped at 200 characters, `null` when nothing is left after cleaning |
| `count` | integer | Number of low scores with that reason |
| `shortened` | boolean | True when the cleaned reason was longer than 200 characters before the cap |

The counts are renamed from `score-summary.sh`; `reports.sh` calculates none of them again. The ticket list, cost, fix rounds and token usage are left out.

### `refresh`

| Field | Type | Meaning |
| -- | -- | -- |
| `running` | boolean | True while a refresh holds `refresh.lock` |
| `startedAt` | string time or null | When the last refresh started, `null` before the first one |
| `finishedAt` | string time or null | When the last refresh finished, `null` while running or before the first one |
| `trigger` | string or null | `request` or `daily`, `null` before the first refresh |
| `outcome` | string or null | `ok`, `partial`, `failed`, `timeout`, `stopped`, or `null` while running or before the first refresh. An unfinished run with no lock holder is `stopped`. |

`slowReports` is the string `unavailable` when `state.json` is unreadable or broken or the bounded stored-state read fails or times out. `history` is the string `unavailable` when `history.json` exists but cannot be read or is broken or the bounded stored-state read fails or times out. The other top-level reports still answer, and in all other cases `slowReports` is an object with `tokens`, `conversationSize` and `mergeTimes`.

The reports share the fields in the tables below.

### `slowReports.tokens`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | `ok` whenever a last good result exists, even if the newest attempt failed; otherwise `no-data` before any attempt or `unavailable` after a failed, timed out or stopped one |
| `message` | string or null | `null` for `ok`, `no data` for `no-data`, `report unavailable` for `unavailable` |
| `calculatedAt` | string time or null | When the last good result was calculated, `null` when there is none |
| `ageSeconds` | integer or null | Real age of the last good result in seconds, `null` when there is none |
| `lastAttemptAt` | string time or null | When the newest attempt started, `null` before any attempt |
| `problem` | string or null | `null` or one fixed reason from the closed list below |
| `period` | object or null | Period of the last good result, `null` when there is none |
| `data` | object or null | Report data from the last good result, an object only when a good result exists and the report is `ok` |

### `slowReports.conversationSize`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | Same states as `slowReports.tokens` |
| `message` | string or null | `null` for `ok`, `no data` for `no-data`, `report unavailable` for `unavailable` |
| `calculatedAt` | string time or null | When the last good result was calculated, `null` when there is none |
| `ageSeconds` | integer or null | Real age of the last good result in seconds, `null` when there is none |
| `lastAttemptAt` | string time or null | When the newest attempt started, `null` before any attempt |
| `problem` | string or null | `null` or one fixed reason from the closed list below |
| `period` | object or null | Period of the last good result, `null` when there is none |
| `data` | object or null | Report data from the last good result, an object only when a good result exists and the report is `ok` |

The `problem` field is `null` or one of: `report failed`, `report took too long`, `refresh stopped before it finished`, `GitHub limit is low`, `report script not installed`. It never carries stderr or a path. The `slowReports.mergeTimes.problem` field uses the same list plus `policy could not be read`. A good result stays with `state: ok`, its real `calculatedAt` and `ageSeconds`, and the `problem` of the newest failed attempt.

### `slowReports.tokens.period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Fixed window length, `7` |
| `from` | string time | Start of the period |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `slowReports.tokens.data`

| Field | Type | Meaning |
| -- | -- | -- |
| `complete` | boolean | Whether both usage sources were read completely |
| `totals` | object or null | Token totals, `null` when no source was readable |
| `perMergedPullRequest` | object or null | Token averages per merged pull request, `null` when there are no merges or no totals |
| `rows` | array of objects | Token use by group, stage and model |
| `cost` | object | Estimated list-price cost, or `not available` with null numbers |

### `slowReports.tokens.data.totals`

| Field | Type | Meaning |
| -- | -- | -- |
| `freshInput` | integer | Fresh input tokens |
| `cacheWrite` | integer | Cache write tokens |
| `cacheRead` | integer | Cache read tokens |
| `output` | integer | Output tokens |
| `total` | integer | Sum of the four token counts |

### `slowReports.tokens.data.perMergedPullRequest`

| Field | Type | Meaning |
| -- | -- | -- |
| `all` | object | Average per merged pull request for all usage |
| `merged` | object | Average per merged pull request for merged tickets |
| `notMerged` | object | Average per merged pull request for tickets not merged in the window |
| `coordination` | object | Average per merged pull request for Factory Lead usage |
| `unmatched` | object | Average per merged pull request for unmatched usage |

Each section has the fields `freshInput`, `cacheWrite`, `cacheRead`, `output` and `total`, all numbers.

### `slowReports.tokens.data.rows[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `group` | string | `merged`, `not_merged`, `coordination` or `unmatched` |
| `stage` | string or null | Stage name, cleaned and capped at 100 characters |
| `model` | string or null | Model name, cleaned and capped at 100 characters |
| `freshInput` | integer | Fresh input tokens |
| `cacheWrite` | integer | Cache write tokens |
| `cacheRead` | integer | Cache read tokens |
| `output` | integer | Output tokens |
| `total` | integer | Sum of the four token counts |

### `slowReports.tokens.data.cost`

| Field | Type | Meaning |
| -- | -- | -- |
| `state` | string | `ok` when a usable cost is present, otherwise `unavailable` |
| `label` | string | `estimate at list price` or `not available` |
| `totalUsd` | number or null | Estimated total cost in USD at list price |
| `perMergedPullRequestUsd` | number or null | Estimated cost per merged pull request in USD at list price |
| `unpricedTokens` | integer or null | Tokens on models without a price, never counted as zero |
| `pricesCheckedAt` | string or null | Date the price table was checked |

When the label is `not available`, `state` is `unavailable` and every number is `null`, never zero. The label is `estimate at list price` when `usage.sh` provides a usable cost object with its price date.

### `slowReports.conversationSize.period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Fixed window length, `1` |
| `from` | string time | Start of the period |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `slowReports.conversationSize.data`

| Field | Type | Meaning |
| -- | -- | -- |
| `complete` | boolean | Whether both conversation size sources were read completely |
| `sources` | array of objects | Read status of each conversation size source |
| `limit` | integer | Context size limit from policy or the default |
| `workers` | object | Worker conversation size summary |
| `leads` | object | Factory Lead conversation size summary |

### `slowReports.conversationSize.data.sources[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `name` | string | `opencode` or `claude` |
| `status` | string | `ok`, `missing`, `unreadable` or `partial` |

### `slowReports.conversationSize.data.workers`

| Field | Type | Meaning |
| -- | -- | -- |
| `measured` | integer | Rows that were measured |
| `overLimit` | integer | Measured rows at or over the limit |
| `notMeasured` | integer | Rows that could not be measured |
| `largest` | integer or null | Largest measured context size in tokens, `null` when none was measured |

### `slowReports.conversationSize.data.leads`

| Field | Type | Meaning |
| -- | -- | -- |
| `measured` | integer | Rows that were measured |
| `overLimit` | integer | Measured rows at or over the limit |
| `notMeasured` | integer | Rows that could not be measured |
| `largest` | integer or null | Largest measured context size in tokens, `null` when none was measured |

### `slowReports.mergeTimes`

| Field | Type | Meaning |
| -- | -- | -- |
| `problem` | string or null | `policy could not be read` when the last refresh could not read the policy, otherwise `null` |
| `repositories` | array of objects | One row per repository in the policy |

### `slowReports.mergeTimes.repositories[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `project` | string or null | Current first project name for the repository slug, cleaned and capped at 100 characters; a refresh updates it when the policy renames the project |
| `repository` | string or null | Repository slug, cleaned and capped at 100 characters |
| `state` | string | Same states as the other slow reports |
| `message` | string or null | Same fixed message as the other slow reports |
| `calculatedAt` | string time or null | When the last good result was calculated |
| `ageSeconds` | integer or null | Real age of the last good result in seconds |
| `lastAttemptAt` | string time or null | When the last read started |
| `problem` | string or null | Same fixed reasons as the other slow reports |
| `period` | object or null | Period of the last good result |
| `data` | object or null | Merge time data from the last good result |

### `slowReports.mergeTimes.repositories[].period`

| Field | Type | Meaning |
| -- | -- | -- |
| `days` | integer | Fixed window length, `7` |
| `from` | string time | Start of the period |
| `to` | string time | End of the period, equal to `calculatedAt` |

### `slowReports.mergeTimes.repositories[].data`

| Field | Type | Meaning |
| -- | -- | -- |
| `sampled` | integer | Pull requests sampled within the limit, not a merge count because the limit is 20 |
| `truncated` | boolean | True when the full page of the limit was fetched |
| `updatesFromMain` | object | Updates from main summary |
| `ciRuns` | object | CI runs summary |
| `runnerQueueWaitSeconds` | object | Runner queue wait summary in seconds |
| `approvals` | object | Approvals kept and cancelled counts |
| `openToMergeSeconds` | object | Open to merge seconds summary |
| `approvalToMergeSeconds` | object | Approval to merge seconds summary |

### `slowReports.mergeTimes.repositories[].data.updatesFromMain`

| Field | Type | Meaning |
| -- | -- | -- |
| `mean` | number or null | Mean updates from main per sampled pull request |
| `max` | integer or null | Most updates from main on one sampled pull request |

### `slowReports.mergeTimes.repositories[].data.ciRuns`

| Field | Type | Meaning |
| -- | -- | -- |
| `mean` | number or null | Mean CI runs per sampled pull request |

### `slowReports.mergeTimes.repositories[].data.runnerQueueWaitSeconds`

| Field | Type | Meaning |
| -- | -- | -- |
| `mean` | number or null | Mean runner queue wait in seconds |
| `median` | number or null | Median runner queue wait in seconds |
| `slowestTenth` | number or null | Slowest tenth runner queue wait in seconds |

### `slowReports.mergeTimes.repositories[].data.approvals`

| Field | Type | Meaning |
| -- | -- | -- |
| `kept` | integer or null | Approvals kept while only the base moved |
| `cancelled` | integer or null | Approvals voided or cleared |

### `slowReports.mergeTimes.repositories[].data.openToMergeSeconds`

| Field | Type | Meaning |
| -- | -- | -- |
| `median` | number or null | Median time from opening to merge in seconds |
| `slowestTenth` | number or null | Slowest tenth time from opening to merge in seconds |

### `slowReports.mergeTimes.repositories[].data.approvalToMergeSeconds`

| Field | Type | Meaning |
| -- | -- | -- |
| `median` | number or null | Median time from approval to merge in seconds |
| `slowestTenth` | number or null | Slowest tenth time from approval to merge in seconds |

### `history`

`history` is the string `unavailable` when `history.json` exists but cannot be read, is not valid JSON or lacks the `factory` and `repositories` arrays. Otherwise it is an object with these fields.

| Field | Type | Meaning |
| -- | -- | -- |
| `factory` | array of objects | One entry per UTC day for the requested 7 or 30 days, oldest first |
| `repositories` | array of objects | One entry per UTC day and repository, oldest first |

### `history.factory[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `day` | string | UTC day in `YYYY-MM-DD` form |
| `missing` | boolean | True when no stored entry exists for that day |
| `tokens` | object or null | Rolling window token totals as of that day, `null` when missing |
| `cost` | object or null | Rolling window cost numbers as of that day, `null` when missing |
| `conversationSize` | object or null | Rolling window conversation size data as of that day, `null` when missing |

### `history.factory[].cost`

| Field | Type | Meaning |
| -- | -- | -- |
| `totalUsd` | number or null | Rolling window estimated total cost at list price |
| `perMergedPullRequestUsd` | number or null | Rolling window estimated cost per merged pull request at list price |
| `unpricedTokens` | integer or null | Rolling window unpriced tokens |

`history.factory[].tokens` has the same fields as `slowReports.tokens.data.totals`, and `history.factory[].conversationSize` has the same fields as `slowReports.conversationSize.data`.

### `history.repositories[]`

| Field | Type | Meaning |
| -- | -- | -- |
| `day` | string | UTC day in `YYYY-MM-DD` form |
| `project` | string or null | Project name, cleaned and capped at 100 characters. An existing day keeps the name stored that day; a missing day uses the current first project name for the repository slug |
| `repository` | string or null | Repository slug, cleaned and capped at 100 characters |
| `missing` | boolean | True when no stored entry exists for that day and repository |
| `mergeTimes` | object or null | Rolling window merge times data, `null` when missing |

`history.repositories[].mergeTimes` has the same fields as `slowReports.mergeTimes.repositories[].data`.

## Limits, cleaning and privacy

Each report's `data` is limited to 300000 bytes; a larger report becomes `unavailable` with `data: null`. Lists are never cut to save size, because their sums must still match. The command keeps a 9 second budget across both scripts, report cleaning and final assembly. The worker report may use up to 6.5 seconds of that budget, the score report up to four seconds from what remains, a timeout kills the whole process group, and cleaning or assembly that runs past the remaining budget makes the affected report `unavailable`; if assembly itself cannot finish, the command exits 1 with a message on stderr. `worker-report.sh` is called with `--no-usage`, so token use is not read.

Cleaning applies to `reason` and to every name that comes from a log: `stage`, `project`, `judgeModel`, `scorer` and `model`. It runs in this order:

1. Control characters become spaces.
2. Secrets become `[removed]`: every shape in `setup/lib-secret.sh`, a private key block (including PGP private key blocks) through its END line or the end of the text, `user:password@` (with an optional user) in a URL up to the last `@` before the host, `--password`-style flags with quoted or unquoted values, `Authorization` basic, bearer, token or API key headers, and text after a secret keyword (`password`, `passwd`, `token`, `secret`, `authorization`, `api-key`, `api_key` or `apikey`). The keyword rule is one bounded pattern: any key prefix characters, the keyword, up to 60 characters without a separator, the first separator (`=`, `:`, `,`, `(`, double quote, single quote, backtick, `|`, `>`, `<`, `~` or `!`), a short run of operator characters, and then the rest of the text is cut and replaced by `[removed]`. It covers long keys with any realistic prefix such as `PRODUCTION_PAYMENTS_SERVICE_PRIMARY_DATABASE_PASSWORD=hunterX`, typed assignments, optional markers, subscripts, method calls, markdown, HTML and pipe key wrappers, arrows, compound assignment operators such as `??=`, `?=`, `+=`, `-=`, `.=`, `&&=`, `/=`, `^=` and `%=`, and call fallbacks and comparisons. Two prose forms are out of scope because they have no separator or put the value before the key: `the password was x`, `password x` and `"x" == password`. Closing them would drop most readable reasons that mention tokens or passwords, so it needs an owner decision.
3. Local paths are removed with the same path functions as `bin/status.sh`, including paths after `./` and `//` and paths whose slashes are JSON-escaped, then `~/...` and `$HOME/...` paths are removed.
4. Inputs are cut to a safe bound before the patterns, the patterns are linear so long repeated input stays fast, then spaces collapse, the text is trimmed, and then it is capped: 200 characters for `reason` and 100 for names. Capping is last, so a cut never hides a secret from the patterns.

A reason that is empty after cleaning becomes `null` and keeps its count. The answer carries no message text, no local path and no secret.

## Examples

The invented example answers are `docs/reports-examples/ok.json`, `docs/reports-examples/no-data.json`, `docs/reports-examples/unavailable.json`, `docs/reports-examples/not-installed.json` and `docs/reports-examples/mixed.json`. `mixed.json` has `scores` unavailable and the other two quick reports `ok`, with `cost` labelled `not available` and one missing history day. All five include `refresh`, `slowReports` and `history`. They use invented data only (`acme/...`, `ENG-...`) and are checked by `tests/reports-examples-suite.sh`.
