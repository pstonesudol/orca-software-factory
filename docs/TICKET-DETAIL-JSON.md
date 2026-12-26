# Ticket detail JSON contract

This document defines the output of `bin/ticket-detail.sh KEY --json`, the read-only command a dashboard plugin or other consumer can run to show one ticket's worker sessions and code review rounds and findings.

## What the command is and what it is not

`bin/ticket-detail.sh KEY --json` implements version 1 of this contract. Every example in this document is invented data.

The command is read only. It reads the policy, one claim `state.json`, `logs/factory.jsonl` and read-only local Orca worker listings under `~/.orca/software-factory`. It writes no factory file, starts no worker, stops no worker, changes no label, and merges nothing. It never calls `git`, `gh` or `glab`. It removes its temporary scratch directory on exit.

A consumer discovers whether the installed factory has this command from the top-level `features` array of `bin/status.sh --json`, which contains `ticket-detail` while this command exists. A missing `features` field or a list without `ticket-detail` means the installed factory is older, and the consumer shows that the factory must be updated before using this command. The status contract is in [STATUS-JSON.md](STATUS-JSON.md).

Ticket, review and comment text is untrusted. It is shown as plain text with the length limits below and is never evaluated or passed to a command.

## Modes and arguments

The command has one mode.

| Invocation | Reads | Notes |
| -- | -- | -- |
| `bin/ticket-detail.sh KEY --json [--repo SLUG] [--sf DIR]` | Factory files and local Orca | Read-only local detail output |

`KEY` must match `^[A-Za-z0-9]+-[0-9]+$`. `SLUG` must match `^[A-Za-z0-9_][A-Za-z0-9_.-]*$`. `--repo SLUG` or `--repo=SLUG` selects one repository when the same key exists in more than one repository. `--sf DIR` or `--sf=DIR` selects the factory folder, defaulting to `~/.orca/software-factory`. `--json` is required. `--remote` is rejected with exit 2 until a later version supports it. `-h` and `--help` print usage and exit 0.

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
| `sources` | array of objects | Per-source read result, always three rows in fixed order | Never null |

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

### `sources[]`

The array always has one row each for `factory-files`, `factory-log` and `orca`, in that order.

| Field | Type | Meaning | Null meaning |
| -- | -- | -- | -- |
| `name` | string | `factory-files`, `factory-log` or `orca` | Never null |
| `state` | string | `ok`, `failed` or `not-requested` | Never null |
| `readAt` | string time or null | When the source was read or attempted | State is `not-requested` |
| `message` | string or null | Short fixed phrase: `factory files read failed`, `session log could not be read`, `orca not reachable`, or `not requested` | State is `ok` |

- `factory-files` is `failed` when the claim `reviewRounds` is malformed, with message `factory files read failed`.
- `factory-log` is `failed` when the log exists but cannot be read, with message `session log could not be read`. A missing or empty log is `ok`.
- `orca` is `not-requested` when there is no session to look up. It is `failed` with message `orca not reachable` when any worker lookup timed out, could not reach Orca, or returned an unreadable or malformed answer. The command still exits 0.

## Running rule

For sessions in the output, the command looks up the newest 40 dispatch ids with `orca orchestration worker-show --dispatch ID --json` in parallel, with an 8 second timeout, matching the liveness rule in `bin/status.sh`.

- `no`: the answer has `ok` true and `state` is `succeeded`, `failed`, `stopped` or `abandoned`, or `stage` is `settled`, `process_stopped` or `released`. Also `no` when the answer has `ok` false and `error.code` is `dispatch_not_found`; that call exits 1, so the JSON is read before the exit code.
- `yes`: the answer has `ok` true and is not settled.
- `unknown`: timeout, Orca unreachable, an unreadable or malformed answer, an invalid dispatch id, or a dispatch id beyond the lookup limit.

Any failed lookup sets the `orca` source to `failed`; the command still exits 0. The timeout and lookup cap are overridable through `FACTORY_TICKET_DETAIL_ORCA_TIMEOUT` (default 8 seconds) and `FACTORY_TICKET_DETAIL_MAX_WORKER_LOOKUPS` (default 40), validated the same way as the status environment settings.

## Limits and truncation

- Sessions: at most the newest 100, remainder in `sessionsOmitted`.
- Review rounds: at most the newest 50, remainder in `roundsOmitted`.
- Findings: at most 100, with open findings kept first, remainder in `findingsOmitted`. Surviving findings remain in stored order.
- Finding `text`, `answer` and `note`: at most 2000 characters each.

## Exit codes and error codes

| Exit | `error.code` | Meaning |
| -- | -- | -- |
| `0` | `null` | Success; one JSON object on stdout, nothing on stderr |
| `1` | `factory-unreadable` | Policy, claims folder or claim file could not be read or parsed. Never reported as `not-found` |
| `1` | none | `jq` is not installed; message on stderr only, no JSON |
| `2` | none | Bad arguments or key, missing `--json`, bad slug, or `--remote`; usage on stderr only, no JSON |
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
