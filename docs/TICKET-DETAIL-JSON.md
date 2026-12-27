# Ticket detail JSON contract

This document defines the output of `bin/ticket-detail.sh KEY --json`, the read-only command a dashboard plugin or other consumer can run to show one ticket's worker sessions and code review rounds and findings, and with `--remote` also the change request, its checks, its unresolved review threads and whether the ticket is ready to approve.

## What the command is and what it is not

`bin/ticket-detail.sh KEY --json` implements version 1 of this contract. Every example in this document is invented data.

The command is read only. It reads the policy, one claim `state.json`, `logs/factory.jsonl` and read-only local Orca worker listings under `~/.orca/software-factory`. With `--remote` it also reads the change request, checks and review threads through the read-only forge layer with `FORGE_READONLY=1`. It writes no factory file, starts no worker, stops no worker, changes no label, and merges nothing. It never calls `git`. Without `--remote` it never calls `gh` or `glab`; with `--remote` it calls only the read-only `cr_*` functions of the forge layer. It removes its temporary scratch directory on exit.

A consumer discovers whether the installed factory has this command from the top-level `features` array of `bin/status.sh --json`, which contains `ticket-detail` while this command exists and `ticket-detail-remote` while the `--remote` mode exists. A missing `features` field or a list without `ticket-detail-remote` means the installed factory is older, and the consumer shows that the factory must be updated before using this mode. The status contract is in [STATUS-JSON.md](STATUS-JSON.md).

Ticket, review and comment text is untrusted. It is shown as plain text with the length limits below and is never evaluated or passed to a command.

## Modes and arguments

The command has two modes.

| Invocation | Reads | Notes |
| -- | -- | -- |
| `bin/ticket-detail.sh KEY --json [--repo SLUG] [--sf DIR]` | Factory files and local Orca | Read-only local detail output |
| `bin/ticket-detail.sh KEY --json --remote [--repo SLUG] [--sf DIR]` | Factory files, local Orca and the forge | Adds the `remote` object with change request, checks, threads and ready state |

`KEY` must match `^[A-Za-z0-9]+-[0-9]+$`. `SLUG` must match `^[A-Za-z0-9_][A-Za-z0-9_.-]*$`. `--repo SLUG` or `--repo=SLUG` selects one repository when the same key exists in more than one repository. `--sf DIR` or `--sf=DIR` selects the factory folder, defaulting to `~/.orca/software-factory`. `--json` is required, so `--remote` without `--json` exits 2 with usage. `-h` and `--help` print usage and exit 0.

Both `KEY` and `SLUG` are checked against those patterns before use. Ticket and finding text is never placed in a command.

A consumer should always pass `--repo SLUG` when `claims[].repository` from `bin/status.sh --json` is not null. That keeps the lookup unambiguous.

## Versioning

`schemaVersion` is an integer and is currently `1`.

- Adding a field keeps version `1`.
- Removing a field, renaming a field, or changing the meaning of a field raises `schemaVersion`.
- A consumer supports the current version and the previous version.
- A consumer ignores fields it does not know.
- A consumer renders an unknown `stage`, `role`, `kind`, `running` or source `state` as plain text instead of failing.

This contract has its own `schemaVersion`, separate from the status contract version.

## Time format

Every time in the output uses one UTC format: `YYYY-MM-DDTHH:MM:SSZ`, the format the factory already writes with `date -u +%FT%TZ`. A value that does not match that format becomes `null`.

## Unknown values

An unknown value is `null`, never a guess and never an empty string.

- A scalar the command could not determine is `null`.
- `[]` means a list was read successfully and is empty, except that `sessions` is also `[]` for a new claimed ticket with no session yet. `sessionHistory` says whether older sessions may be missing.
- `review: null` means no review rounds are recorded, or the recorded `reviewRounds` was malformed. It never means "no findings" on a recorded review.
- `remote: null` without `--remote` means the forge was not read. With `--remote`, `remote` is always an object; a part of it that could not be read is `null`, never an empty list and never "no comments".
- A failed source is never rendered as "nothing happened". A consumer checks `sources[]` before treating an empty list or a missing review as final.
- When `sessionHistory.state` is `incomplete`, older sessions were not recorded in the log; `sessions` still lists the sessions that are known. When it is `unknown`, the log could not be read; sessions known from the claim are still listed.

## Field reference

Each row names the field, its JSON type, its meaning, and what `null` means there.

### Top level

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` | Never null |
| `generatedAt` | string time | When the command generated the output | Never null |
| `error` | object or null | Error object on failure; always `null` on success | Never null on success |
| `issue` | string | Ticket key passed as `KEY` | Never null on success |
| `repository` | string or null | Repository slug the claim belongs to | No configured repository slug |
| `kind` | string | `impl` or `idea`; `idea` when the claim `kind` is `idea` or the stage is `idea-design` or `idea-criteria` | Never null on success |
| `stage` | string or null | Current claim stage | Stage missing or invalid |
| `sessions` | array of objects | Worker sessions for this ticket in this repository, newest first, at most 100 | Never null |
| `sessionsOmitted` | integer | Number of known sessions left out by the 100 row limit | Never null |
| `sessionHistory` | object | Whether older sessions may be missing from the log | Never null |
| `review` | object or null | Recorded review rounds and findings | No review rounds recorded, or `reviewRounds` malformed |
| `remote` | object or null | Change request, diff counts, checks, unresolved threads and ready state; present only with `--remote` | `--remote` not given |
| `sources` | array of objects | Per-source read result, always four rows in fixed order | Never null |

### Failure response

On exit 3 or 4, and on exit 1 for `factory-unreadable`, stdout carries this object and stderr carries `error.message` on one line.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` | Never null |
| `generatedAt` | string time | When the command generated the output | Never null |
| `error` | object | Failure details | Never null on failure |

### `error`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `code` | string | `not-found`, `ambiguous` or `factory-unreadable` | Never null |
| `message` | string | Short fixed phrase; `no factory claim for KEY` for `not-found`, `multiple factory claims for KEY` for `ambiguous`, `factory files could not be read` for `factory-unreadable` | Never null |
| `repositories` | array of strings or null | Matching repository slugs for `ambiguous`, sorted; `null` for the other codes | Not an ambiguity error |

Argument errors and a missing `jq` print no JSON. Argument errors exit 2 with usage on stderr only. A missing `jq` exits 1 with stderr only.

### `sessions[]`

Origin: matching `worker_start` lines of `logs/factory.jsonl` and dispatch ids recorded on the claim. One row per dispatch id.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `dispatchId` | string or null | Worker dispatch id | Missing or invalid dispatch id |
| `role` | string or null | Role for the stage: `triage`, `architect`, `spec-validator`, `developer`, `qa-validator`, `code-reviewer`, `pr-maintenance`, `judge` for stage `score` | Unknown stage or no stage |
| `stage` | string or null | Stage recorded for the session | Stage missing or invalid |
| `model` | string or null | Model id recorded on the `worker_start` line | Claim-only row, or model missing or invalid |
| `startedAt` | string time or null | Start time from the log line | Claim-only row, or time missing or invalid |
| `running` | string | `yes`, `no` or `unknown`; see the running rule | Never null |
| `source` | string | `log` for a log-derived row, `claim` for a dispatch id known only from the claim | Never null |

Ordering is newest first for log-derived rows. A claim-only row for the current claim `dispatchId` comes first. Other claim-only rows come last. A claim-only row has `model` and `startedAt` null, stage from `dispatchStage` for the current `dispatchId` and null for the others, and its `role` follows that stage. The command never guesses a start time.

Log lines are matched on both ticket key and resolved repository. The log line's `project` is a Linear project name, a policy repository key, or a registered project name from `state/projects.json`; it is resolved through `repository_key` and `verified_projects` in `bin/projects.sh`. A line for another repository is ignored. A line with this key whose project is missing or cannot be resolved is not attached and makes `sessionHistory` incomplete.

### `sessionHistory`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `state` | string | `complete`, `incomplete` or `unknown` | Never null |
| `message` | string or null | `older sessions not recorded` when `incomplete`; `session log could not be read` when `unknown`; otherwise `null` | Never null when not complete |

`state` is `incomplete` with message `older sessions not recorded` when any of these is true:

- A dispatch id on the claim (`dispatchId`, `stoppedDispatchId`, `staleDispatchIds`, legacy `staleDispatchId`) has no matching log line.
- The claim `startedAt` is missing or earlier than the oldest valid log line.
- An unparseable log line contains this key, or a line has this key with an unresolved project.
- The log is missing or empty.

One exception applies to a new claim: a claim in stage `claimed` with no dispatch id on it and no session lines is `complete` with `sessions: []` when the log is readable, missing or empty.

A log that exists but cannot be read gives exit 0, `state` `unknown`, message `session log could not be read`, and the `factory-log` source state `failed`. Sessions known from the claim are still listed.

The whole log is read, not a tail.

### `review`

Origin: the claim `reviewRounds` object written by `bin/findings.sh`. `review` is `null` when no review rounds are recorded. A malformed `reviewRounds` also gives `null` and sets the `factory-files` source to `failed`.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `pr` | integer or null | Pull request or merge request number | Not recorded or invalid |
| `stopped` | boolean | True when the claim `reviewRounds.stop` is true, else false | Never null |
| `rounds` | array of objects | Review rounds, oldest first, at most the newest 50 | Never null when `review` is not null |
| `roundsOmitted` | integer | Number of older rounds left out by the 50 round limit | Never null |
| `findings` | array of objects | Findings in stored order, at most 100 with open findings kept first | Never null when `review` is not null |
| `findingsOmitted` | integer | Number of findings left out by the 100 finding limit | Never null |

### `review.rounds[]`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `round` | integer or null | Round number | Missing or invalid |
| `verdict` | string or null | `approved` for stored `APPROVED`, `changes-requested` for stored `CHANGES_REQUESTED` | Any other stored value |
| `head` | string or null | Reviewed commit head, 7 to 64 hexadecimal characters | Missing or invalid |
| `at` | string time or null | Round time | Missing or invalid |
| `count` | integer or null | Finding count reported for the round | Missing or invalid |
| `blocking` | integer or null | Blocking finding count reported for the round | Missing or invalid |
| `new` | integer or null | New finding count reported for the round | Missing or invalid |
| `repeated` | integer or null | Repeated finding count reported for the round | Missing or invalid |

### `review.findings[]`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `id` | string or null | Finding id, for example `F1` | Missing or invalid |
| `blocking` | boolean or null | True for a blocking finding | Missing or invalid |
| `status` | string or null | `open` or `closed` as stored | Any other stored value |
| `text` | string or null | Finding text, cleaned and cut to 2000 characters | Missing or not a string |
| `textShortened` | boolean | True when `text` was cut at 2000 characters | False when `text` is null |
| `answer` | string or null | Fix or no-fix answer, cleaned and cut to 2000 characters; keeps its stored `fixed - ` or `not fixed - ` start | Missing or not a string |
| `answerShortened` | boolean | True when `answer` was cut at 2000 characters | False when `answer` is null |
| `note` | string or null | Latest reviewer remark when a finding is repeated by id, cleaned and cut to 2000 characters | Missing or not a string |
| `noteShortened` | boolean | True when `note` was cut at 2000 characters | False when `note` is null |
| `firstRound` | integer or null | First round the finding appeared in | Missing or invalid |
| `lastRound` | integer or null | Last round the finding appeared in | Missing or invalid |

`whyMissed` is internal process text and is left out of the output.

Text handling for `text`, `answer` and `note`, in this order:

1. Turn control characters and line breaks into spaces.
2. Replace absolute and home paths starting with `/Users/`, `/home/`, `/private/`, `/var/`, `/tmp/` or `~/` and their remainder with `[path]`.
3. Cut to at most 2000 characters, counted by `jq` `length`.

The matching shortened boolean records only whether the cut happened. No marker text is added, so the text is never altered by a marker.

The path match starts at the marker itself, so a path glued to other text, such as `-I/Users/bob/inc`, is still redacted and becomes `-I[path]`.
A repository-relative path or a web address with no marker segment in it, such as `bin/status.sh` or `https://github.com/acme/widgets/blob/main/src/app.py`, has nothing to match and stays.
A relative path or web address that happens to contain one of the marker segments is redacted too, the same as a glued path that cannot be told apart from it, so `src/home/page.tsx` becomes `src[path]` and `https://example.com/home/docs` becomes `https://example.com[path]`.

Known limit: the path remainder stops at the first space, so a path segment with an embedded space only has its first word redacted, except for the literal folder name `Application Support`, which is matched whole so a macOS `~/Library/Application Support/...` path does not leak its second word.
For example, `/Users/bob/Library/Application Support/orca/x.json` becomes `[path]`, and `/Users/bob/Library/Application Support today` becomes `[path] today`.
Any other folder name with a space keeps the limit: `/Users/bob/My Documents/notes.txt` becomes `[path] Documents/notes.txt`.
A rule that kept matching across every space would also swallow ordinary sentence words after an unrelated path, so this command stops at the first space instead, other than that one named exception.

### `remote`

Present as `null` when `--remote` is not given. With `--remote`, `remote` is an object with these fields. The forge target comes from the matched claim's configured repository: the policy `forge` (`github` or `gitlab`), the repository id (`github` for GitHub or the project URL for GitLab) and the claim `prNumber`, each validated before any call. Every read runs through the read-only forge layer with `FORGE_READONLY=1`, and `FORGE` is taken from the policy so GitLab repositories are read through `glab`.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `pullRequest` | object or null | Change request state and head | No pull request on the claim, or the `cr_view` read failed or was malformed |
| `diff` | object or null | Changed file and line counts from `cr_view` `files` | No pull request on the claim, or the `cr_view` read failed or was malformed |
| `checks` | array of objects or null | Checks, at most the newest 50 by `at`, newest first | The `cr_checks` read failed, timed out or was malformed, or no pull request |
| `checksOmitted` | integer or null | Number of checks left out by the 50 check limit | The `cr_checks` read failed, timed out or was malformed, or no pull request |
| `checksSummary` | string or null | `passing`, `failing`, `pending` or `none`, using the same vocabulary as `parse_prchecks` in `bin/status.sh` but judged only on the required checks exactly as `bin/merge.sh` judges them (see the check rule below) | The `cr_checks` read failed, timed out or was malformed, no pull request, the repository check configuration is missing or invalid (including a `checksRe` that is not a valid regular expression), or `bin/checks.sh` could not be loaded |
| `threads` | array of objects or null | Unresolved review threads only, oldest first, at most 50 | The `cr_list_review_threads` read failed, timed out or was malformed, or no pull request |
| `threadsOmitted` | integer or null | Number of unresolved threads left out by the 50 thread limit | The `cr_list_review_threads` read failed, timed out or was malformed, or no pull request |
| `unresolvedThreads` | integer or null | Full unresolved thread count before the cap | The `cr_list_review_threads` read failed, timed out or was malformed, or no pull request |
| `approval` | object | Ready to approve state and reason | Never null when `remote` is not null |

A read that fails, times out, returns a malformed shape or an unparseable body sets only that read's fields to `null`; it never produces an empty list and never claims there are no comments. The command still exits 0, `approval.ready` is `null` with reason `the forge read could not be completed`, and the `forge` source row is `failed` with message `forge read failed`.

### `remote.pullRequest`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `number` | integer | Pull request or merge request number from the claim | Never null when `pullRequest` is an object |
| `url` | string or null | Change request web address | Forge did not report a string |
| `state` | string or null | `open`, `draft`, `closed` or `merged`, using the `parse_prview` mapping in `bin/status.sh` | Forge reported another value |
| `headSha` | string or null | Current head commit, 7 to 64 hexadecimal characters, lowercased | Missing or invalid |
| `headShaShort` | string or null | First 12 characters of `headSha` | `headSha` is null |
| `approvalLabel` | boolean | Whether the policy approval label (`merge.approval.approvedLabel`, default `merge-approved`) is on the change request | Never null when `pullRequest` is an object |

### `remote.diff`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `files` | integer | Number of changed files | Never null when `diff` is an object |
| `additions` | integer or null | Sum of additions across changed files | A file did not report a numeric addition count |
| `deletions` | integer or null | Sum of deletions across changed files | A file did not report a numeric deletion count |

No file list is emitted, only counts.

### `remote.checks[]`

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `name` | string or null | Check name, cleaned and cut to 200 characters | Check did not report a string name |
| `state` | string | `pass`, `fail`, `pending` or `other` | Never null |
| `at` | string time or null | Start time in UTC format | Missing, invalid or the zero timestamp |

### `remote.threads[]`

Only unresolved threads (`isResolved` false) are listed, oldest first by the first comment's `createdAt`, with unknown times last.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `id` | string or null | Thread id | Missing or invalid |
| `author` | string or null | First comment author, cleaned and cut to 64 characters | Missing or not a string |
| `authorIsBot` | boolean | Whether the forge classifies the author as a bot | Never null |
| `path` | string or null | File path, cleaned, redacted and cut to 300 characters | Missing or not a string |
| `line` | integer or null | Line number | Missing or invalid |
| `body` | string or null | First comment text, cleaned and cut to 1000 characters | Missing or not a string |
| `bodyShortened` | boolean | True when `body` was cut at 1000 characters | False when `body` is null |
| `replyCount` | integer | Number of replies after the first comment | Never null |
| `repliesOk` | boolean | False when the replies could not all be read | Never null |
| `url` | string or null | Link to the original comment, kept only when it matches `^https://[A-Za-z0-9][A-Za-z0-9.-]*/[A-Za-z0-9._~%/#?=&-]*$` | Invalid or missing |

Text handling for `body`, `author` and `path` is the same cleaner used for finding text, with the shorter limits above: control characters and line breaks become spaces, and paths starting with `/Users/`, `/home/`, `/private/`, `/var/`, `/tmp/` or `~/` are replaced with `[path]`. No marker text is ever added to a body. A thread `url` is kept only when it is an https link, otherwise `null`.

### `remote.approval`

`ready` is the read-only approximation of the approval path: it compares the same claim fields the approval path uses (`stage` `awaiting-approval`, `reviewApproved` true, a recorded non-empty `awaitingDiffSha`, `awaitingHead` equal to the live head), the live change request state and the same required check set and per-name rule that `bin/merge.sh` applies (`checksRe`, `requiredCheckCount`, `checks_by_name` and `checks_ok`). The pure check functions live in `bin/checks.sh`, sourced by both `bin/ticket-detail.sh` and `bin/lib.sh`, so the two paths cannot drift apart.

The check rule covers only the checks whose name matches the repository `checksRe` pattern (the same pattern `bin/lib.sh` loads, with `FACTORY_CHECKS_RE` overriding it as in the merge gate) and that match at least `requiredCheckCount` distinct names. `requiredCheckCount` falls back to `merge.requiredCheckCount`, then to `2`, as in `bin/lib.sh`. Repeated runs of one check name count once, by the newest started run (an older failure followed by a newer pass is a pass, and an older pass cannot hide a newer failure, with the fail-closed rules of `checks_by_name`). A skipped, neutral or otherwise terminal non-passing run (`other`) is finished, not pending; it is never counted as pending and leaves the name not passing. `checksSummary` summarises only that required-check result: `passing` when every required name is a pass and at least `requiredCheckCount` names reported, `failing` when any required name is a fail or another finished non-passing state (`other`), `pending` when a required name is pending or queued or fewer required names reported than `requiredCheckCount`, and `none` when no required name reported. The displayed `checks` list still shows every reported check, including non-required checks such as a skipped report job, so a consumer can see them without them affecting `ready`. A repository with no `checksRe` or an invalid `requiredCheckCount` is not ready with the fixed reason `the repository check configuration is missing or invalid` and `checksSummary` is null, matching `bin/merge.sh` refusing to run without a valid repository CI configuration.

A failed evaluation of the required check set is never read as `none`. When `checksRe` is non-empty but is not a valid regular expression, matching it fails the same way a missing configuration does: `checksSummary` is `null` and `ready` is `false` with reason `the repository check configuration is missing or invalid`, even though `checks` still lists what `cr_checks` actually read. When `bin/checks.sh` itself, the file defining `checks_by_name` and `checks_ok`, could not be loaded, the required check set cannot be judged at all, so `checksSummary` is `null` and `ready` is `null` with reason `the forge read could not be completed`, and the `forge` source row is marked `failed`.

`ready` also checks the two read-only forge signals available through the forge layer. A standing merge conflict (`cr_view` `mergeable` `conflict`, from GitHub `mergeStateStatus` or GitLab `detailed_merge_status`) gives `ready` false with reason `the pull request has merge conflicts`, and a standing `CHANGES_REQUESTED` review by any reviewer other than the signed-in factory account gives `ready` false with reason `changes were requested on the pull request`; both follow `bin/merge.sh`. An unreadable merge state (`mergeable` `unknown`, for example while GitHub is still computing it) gives `ready` null with reason `the pull request merge state is unknown`, never ready, but only once the pull request state itself is confirmed `open`: GitHub reports `mergeable` `UNKNOWN` for a merged or closed pull request too, so this check runs after the claim stage, the recorded review, the approval baseline and the pull request state checks below, never before them. An unreadable review list, or an unreadable signed-in account when a `CHANGES_REQUESTED` review exists, gives `ready` null with reason `the forge read could not be completed` and marks the `forge` source failed, never ready.

`ready` does not check the ticket labels `needs-human` and `security`. This command makes no Linear call, so those labels cannot be read here; `bin/merge.sh` does check them and refuses to merge a ticket that carries either label.

`awaitingDiffSha` is checked only as a non-empty recorded string; this command never calls `git` and never recomputes a diff fingerprint. A moved base branch can change the pull request diff while its head commit stays the same, so `awaitingHead` can still match `headSha` and `ready` can stay true. That is deliberate: `bin/merge.sh` recomputes the diff fingerprint against the base branch when it runs and decides whether the recorded approval still holds or must be voided. `ready` is an approximation for the owner; `bin/merge.sh` is the authoritative gate.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `ready` | boolean or null | Whether the ticket is ready for the owner to approve | Any forge read failed or was unreadable, a needed `cr_whoami` read failed, `bin/checks.sh` could not be loaded, or (for an otherwise open pull request) the merge state is `unknown`; no pull request is `false` with reason `no pull request on the claim` |
| `reason` | string or null | First matching fixed reason when `ready` is false; `the forge read could not be completed` when `ready` is null because a read failed or the check helper could not be loaded, or `the pull request merge state is unknown` when `ready` is null because an open pull request's merge state could not be read; `null` when ready | `ready` is true |
| `stage` | string or null | Claim stage used by the readiness rule | Stage missing or invalid |
| `headMatches` | boolean or null | Whether claim `awaitingHead` equals the live head | Missing head or baseline, or no pull request |

`ready` is `true` only when all of these hold: claim `stage` is `awaiting-approval` and `reviewApproved` is `true`; `awaitingDiffSha` is a non-empty string and `awaitingHead` equals the change request `headSha`; the change request state is `open`; the change request has no merge conflict; no other reviewer has a standing `CHANGES_REQUESTED` review; the repository check configuration is valid; `checksSummary` is `passing`; `unresolvedThreads` is `0`; and the approval label is not already on the change request.

When any forge read failed or a needed value is unreadable, `ready` is `null` with reason `the forge read could not be completed`. A claim with no valid pull request number gives `ready` false with reason `no pull request on the claim`. Otherwise `ready` is `false` with the first matching reason in this order, checked before the merge state is read at all:

1. `no pull request on the claim`
2. `the claim is not waiting for approval`
3. `the code review is not recorded as approved`
4. `the approval baseline is missing`
5. `the pull request is merged`
6. `the pull request is closed`
7. `the pull request is a draft`

Only once the pull request state is confirmed `open` does an unreadable merge state (`mergeable` `unknown`, for example while GitHub is still computing it, or while GitHub still reports it on a pull request this command has by then already classified as merged or closed above) give `ready` `null` with reason `the pull request merge state is unknown`, never ready. Otherwise `ready` is `false` with the remaining reasons, still in order:

8. `the head moved after the approval baseline`
9. `the pull request has merge conflicts`
10. `changes were requested on the pull request`
11. `the repository check configuration is missing or invalid` (also given, with `ready` `false`, when `checksRe` is non-empty but not a valid regular expression; `ready` is `null` with reason `the forge read could not be completed` instead when `bin/checks.sh` itself could not be loaded)
12. `checks are failing`
13. `checks have not finished`
14. `no checks have reported`
15. `review threads are unresolved`
16. `already approved`

### `sources[]`

The array always has one row each for `factory-files`, `factory-log`, `orca` and `forge`, in that order.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `name` | string | `factory-files`, `factory-log`, `orca` or `forge` | Never null |
| `state` | string | `ok`, `failed` or `not-requested` | Never null |
| `readAt` | string time or null | When the source was read or attempted | State is `not-requested` |
| `message` | string or null | Short fixed phrase: `factory files read failed`, `session log could not be read`, `orca not reachable`, `forge read failed`, `no pull request`, or `not requested` | State is `ok` |

- `factory-files` is `failed` when the claim `reviewRounds` is malformed, with message `factory files read failed`.
- `factory-log` is `failed` when the log exists but cannot be read, with message `session log could not be read`. A missing or empty log is `ok`.
- `orca` is `not-requested` when there is no session to look up. It is `failed` with message `orca not reachable` when any worker lookup timed out, could not reach Orca, or returned an unreadable or malformed answer. The command still exits 0.
- `forge` is `not-requested` with message `not requested` when `--remote` is not given, and `not-requested` with message `no pull request` when the claim has no valid pull request number. It is `failed` with message `forge read failed` when the forge layer could not be loaded or any forge read failed, timed out or was malformed, or when a `CHANGES_REQUESTED` review exists and `cr_whoami` could not be read. Otherwise it is `ok`. The command still exits 0 on every forge failure.

## Running rule

For sessions in the output, the command looks up the newest 40 dispatch ids with `orca orchestration worker-show --dispatch ID --json` in parallel, with an 8 second timeout, matching the liveness rule in `bin/status.sh`.

- `no`: the answer has `ok` true and `state` is `succeeded`, `failed`, `stopped` or `abandoned`, or `stage` is `settled`, `process_stopped` or `released`. Also `no` when the answer has `ok` false and `error.code` is `dispatch_not_found`; that call exits 1, so the JSON is read before the exit code.
- `yes`: the answer has `ok` true and is not settled.
- `unknown`: timeout, Orca unreachable, an unreadable or malformed answer, an invalid dispatch id, or a dispatch id beyond the lookup limit.

Any failed lookup sets the `orca` source to `failed`; the command still exits 0. The timeout and lookup cap are overridable through `FACTORY_TICKET_DETAIL_ORCA_TIMEOUT` (default 8 seconds) and `FACTORY_TICKET_DETAIL_MAX_WORKER_LOOKUPS` (default 40), validated the same way as the status environment settings.

With `--remote`, the forge reads (`cr_view` for `number,url,state,isDraft,headSha,labels,files,mergeable`, `cr_checks`, `cr_list_review_threads`, `cr_latest_reviews` and `cr_whoami`) run in parallel with a 25 second timeout, overridable through `FACTORY_TICKET_DETAIL_REMOTE_TIMEOUT` (default 25 seconds), validated the same way as the other timeout settings. All are read-only. Each read is independent: a failed read nulls only the fields it owns, leaves the other parts populated, and marks the `forge` source `failed`; an unreadable review list or a needed unreadable account also makes `ready` null.

## Limits and truncation

- Sessions: at most the newest 100, remainder in `sessionsOmitted`.
- Review rounds: at most the newest 50, remainder in `roundsOmitted`.
- Findings: at most 100, with open findings kept first, remainder in `findingsOmitted`. Surviving findings remain in stored order.
- Finding `text`, `answer` and `note`: at most 2000 characters each.
- Remote checks: at most the newest 50 by `at`, remainder in `checksOmitted`.
- Remote threads: at most the oldest 50 unresolved threads, remainder in `threadsOmitted`, with the full count in `unresolvedThreads`.
- Remote thread `body`: at most 1000 characters, with `bodyShortened`; `author` at most 64 characters; `path` at most 300 characters; check `name` at most 200 characters.

## Exit codes and error codes

| Exit | `error.code` | Meaning |
| -- | -- | -- |
| `0` | `null` | Success; one JSON object on stdout, nothing on stderr |
| `1` | `factory-unreadable` | Policy, claims folder or claim file could not be read or parsed. Never reported as `not-found` |
| `1` | none | `jq` is not installed; message on stderr only, no JSON |
| `2` | none | Bad arguments or key, missing `--json` (including `--remote` without `--json`), or bad slug; usage on stderr only, no JSON |
| `3` | `not-found` | No claim for this key, or none in the given `--repo`; message `no factory claim for KEY` on stdout JSON and stderr |
| `4` | `ambiguous` | More than one repository holds this key and `--repo` was not given; `error.repositories` lists the slugs |

## Claim lookup and repository selection

The command looks for claims in both layouts:

- New layout `state/claims/<SLUG>/<KEY>/state.json`, where `SLUG` matches a configured repository slug.
- Old layout `state/claims/<KEY>/state.json`, mapped to a repository by the claim's `repo` field against the policy `github` or GitLab project, falling back to the first configured project when `repo` is empty.

When both layouts hold the same repository, the new layout wins, as in `claim_dir`. Claim folders that match no configured repository are ignored. Exactly one matching claim is reported. More than one and no `--repo` exits 4 with `ambiguous` and the slugs; the command never merges or picks one. `--repo SLUG` selects exactly one repository.

Known limit: `bin/status.sh` still dedupes claims by key alone, so two repositories holding the same key show one status row. That status contract is unchanged here on purpose. A consumer should always pass `--repo` when `claims[].repository` is not null.

## Example outputs

Both examples are invented. Ticket keys use `ENG-` and repository slugs use `storefront` and `billing`. No real ticket key, real repository, real path or secret appears.

Success example:

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-12-21T10:05:00Z",
  "error": null,
  "issue": "ENG-701",
  "repository": "storefront",
  "kind": "impl",
  "stage": "review",
  "sessions": [
    {
      "dispatchId": "disp-example-2",
      "role": "code-reviewer",
      "stage": "review",
      "model": "acme/model-b",
      "startedAt": "2026-12-21T09:40:00Z",
      "running": "no",
      "source": "log"
    },
    {
      "dispatchId": "disp-example-3",
      "role": "developer",
      "stage": "dev",
      "model": "acme/model-a",
      "startedAt": "2026-12-21T09:10:00Z",
      "running": "no",
      "source": "log"
    }
  ],
  "sessionsOmitted": 0,
  "sessionHistory": {
    "state": "complete",
    "message": null
  },
  "review": {
    "pr": 42,
    "stopped": false,
    "rounds": [
      {
        "round": 1,
        "verdict": "changes-requested",
        "head": "abc1234",
        "at": "2026-12-21T09:45:00Z",
        "count": 2,
        "blocking": 1,
        "new": 2,
        "repeated": 0
      }
    ],
    "roundsOmitted": 0,
    "findings": [
      {
        "id": "F1",
        "blocking": true,
        "status": "open",
        "text": "Add a test for an empty cart",
        "textShortened": false,
        "answer": null,
        "answerShortened": false,
        "note": null,
        "noteShortened": false,
        "firstRound": 1,
        "lastRound": 1
      }
    ],
    "findingsOmitted": 0
  },
  "sources": [
    {
      "name": "factory-files",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    },
    {
      "name": "factory-log",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    },
    {
      "name": "orca",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    }
  ]
}
```

Ambiguous error example:

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-12-21T10:05:00Z",
  "error": {
    "code": "ambiguous",
    "message": "multiple factory claims for ENG-701",
    "repositories": [
      "billing",
      "storefront"
    ]
  }
}
```

Remote mode example (`--remote` adds the `remote` object and the `forge` source row; the local fields are the same as without `--remote`):

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-12-21T10:05:00Z",
  "error": null,
  "issue": "ENG-702",
  "repository": "storefront",
  "kind": "impl",
  "stage": "awaiting-approval",
  "sessions": [
    {
      "dispatchId": "disp-example-4",
      "role": "developer",
      "stage": "dev",
      "model": "acme/model-a",
      "startedAt": "2026-12-21T09:10:00Z",
      "running": "no",
      "source": "log"
    }
  ],
  "sessionsOmitted": 0,
  "sessionHistory": {
    "state": "complete",
    "message": null
  },
  "review": null,
  "remote": {
    "pullRequest": {
      "number": 42,
      "url": "https://github.com/acme/storefront/pull/42",
      "state": "open",
      "headSha": "0123456789abcdef0123456789abcdef01234567",
      "headShaShort": "0123456789ab",
      "approvalLabel": false
    },
    "diff": {
      "files": 3,
      "additions": 42,
      "deletions": 7
    },
    "checks": [
      {
        "name": "build",
        "state": "pass",
        "at": "2026-12-21T09:30:00Z"
      }
    ],
    "checksOmitted": 0,
    "checksSummary": "passing",
    "threads": [
      {
        "id": "PRRT_example_1",
        "author": "reviewer",
        "authorIsBot": false,
        "path": "bin/example.sh",
        "line": 12,
        "body": "Please add a test for this branch",
        "bodyShortened": false,
        "replyCount": 1,
        "repliesOk": true,
        "url": "https://github.com/acme/storefront/pull/42#discussion_r1"
      }
    ],
    "threadsOmitted": 0,
    "unresolvedThreads": 1,
    "approval": {
      "ready": false,
      "reason": "review threads are unresolved",
      "stage": "awaiting-approval",
      "headMatches": true
    }
  },
  "sources": [
    {
      "name": "factory-files",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    },
    {
      "name": "factory-log",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    },
    {
      "name": "orca",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    },
    {
      "name": "forge",
      "state": "ok",
      "readAt": "2026-12-21T10:05:00Z",
      "message": null
    }
  ]
}
```
