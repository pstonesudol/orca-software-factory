# Factory reports JSON contract

This document defines the output of `bin/reports.sh show --json --days 7|30`, the read-only reports command a dashboard plugin or other consumer can run to show the factory's quick reports in one versioned JSON answer.

## What the command is and what it is not

`bin/reports.sh show --json --days 7` and `bin/reports.sh show --json --days 30` print one JSON object that carries three reports: workers, merged pull requests and quality scores.

The command is read only. It calls `bin/worker-report.sh --json --no-usage --days N` once and `bin/score-summary.sh --json --days N` once out of one shared 9 second budget, with up to 6.5 seconds for the worker report and up to four seconds for the score report. It does not calculate the same numbers a second time, writes no file and no temporary directory, and makes no network, git, forge or Orca call. It does not source `bin/lib.sh` and does not add itself to `state/running`.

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
| `reports` | object | The three report objects: `workers`, `mergedPullRequests` and `scores` |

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

## Limits, cleaning and privacy

Each report's `data` is limited to 300000 bytes; a larger report becomes `unavailable` with `data: null`. Lists are never cut to save size, because their sums must still match. The command keeps a 9 second budget across both scripts, report cleaning and final assembly. The worker report may use up to 6.5 seconds of that budget, the score report up to four seconds from what remains, a timeout kills the whole process group, and cleaning or assembly that runs past the remaining budget makes the affected report `unavailable`; if assembly itself cannot finish, the command exits 1 with a message on stderr. `worker-report.sh` is called with `--no-usage`, so token use is not read.

Cleaning applies to `reason` and to every name that comes from a log: `stage`, `project`, `judgeModel`, `scorer` and `model`. It runs in this order:

1. Control characters become spaces.
2. Secrets become `[removed]`: every shape in `setup/lib-secret.sh`, a private key block (including PGP private key blocks) through its END line or the end of the text, `user:password@` (with an optional user) in a URL up to the last `@` before the host, `--password`-style flags with quoted or unquoted values, `Authorization` basic, bearer, token or API key headers, and text after a secret keyword (`password`, `passwd`, `token`, `secret`, `authorization`, `api-key`, `api_key` or `apikey`). The keyword rule is one bounded pattern: any key prefix characters, the keyword, up to 60 characters without a separator, the first separator (`=`, `:`, `,`, `(`, double quote, single quote, backtick, `|`, `>`, `<`, `~` or `!`), a short run of operator characters, and then the rest of the text is cut and replaced by `[removed]`. It covers long keys with any realistic prefix such as `PRODUCTION_PAYMENTS_SERVICE_PRIMARY_DATABASE_PASSWORD=hunterX`, typed assignments, optional markers, subscripts, method calls, markdown, HTML and pipe key wrappers, arrows, compound assignment operators such as `??=`, `?=`, `+=`, `-=`, `.=`, `&&=`, `/=`, `^=` and `%=`, and call fallbacks and comparisons. Two prose forms are out of scope because they have no separator or put the value before the key: `the password was x`, `password x` and `"x" == password`. Closing them would drop most readable reasons that mention tokens or passwords, so it needs an owner decision.
3. Local paths are removed with the same path functions as `bin/status.sh`, including paths after `./` and `//` and paths whose slashes are JSON-escaped, then `~/...` and `$HOME/...` paths are removed.
4. Inputs are cut to a safe bound before the patterns, the patterns are linear so long repeated input stays fast, then spaces collapse, the text is trimmed, and then it is capped: 200 characters for `reason` and 100 for names. Capping is last, so a cut never hides a secret from the patterns.

A reason that is empty after cleaning becomes `null` and keeps its count. The answer carries no message text, no local path and no secret.

## Examples

The invented example answers are `docs/reports-examples/ok.json`, `docs/reports-examples/no-data.json`, `docs/reports-examples/unavailable.json`, `docs/reports-examples/not-installed.json` and `docs/reports-examples/mixed.json`. `mixed.json` has `scores` unavailable and the other two reports `ok`. All five are checked by `tests/reports-examples-suite.sh`. They use invented data only (`acme/...`, `ENG-...`).
