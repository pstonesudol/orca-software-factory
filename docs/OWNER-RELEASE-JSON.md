# Owner release JSON contract

This document defines the output of `bin/owner-release.sh`, the owner command that lists unreleased tickets and releases one ticket to the factory.

## What the command is and what it is not

`bin/owner-release.sh` implements version 1 of this contract.

`list` is read only. It reads Linear through `orca linear` and claim files under `~/.orca/software-factory/state/claims` without writing a factory file or changing Linear.
`release` changes one ticket in Linear only: it removes the plan approval label, moves the ticket to the first eligible state when it is not already there, and adds `agent-ready` last.
`release` never removes `needs-human`, never edits any other label, field or ticket, and never creates or changes a claim, a lock or a pull request.
`release` is refused unless the policy sets the JSON boolean `dashboard.actions.release` to `true`.
The flag is `false` by default.
`list` still works while the switch is off and reports the switch in `releaseEnabled`.

A consumer discovers whether the installed factory has this command from the top-level `features` array of `bin/status.sh --json`, which contains `owner-release`; a missing `owner-release` means the installed factory is older and the consumer shows "Update the factory to use this".
The status contract is in [STATUS-JSON.md](STATUS-JSON.md).

Ticket titles, questions and URLs are untrusted and are never part of a command.
The command runs only fixed `orca linear` calls with validated keys, project names and policy label names passed as separate quoted arguments.
It never runs ticket text.

## Arguments

```text
bin/owner-release.sh list --json [--sf DIR]
bin/owner-release.sh release KEY --json [--sf DIR]
```

- `KEY` must match `^[A-Z][A-Z0-9]*-[0-9]+$`.
- `--json` is required and must appear once.
- `--sf DIR` selects the factory folder, defaulting to `~/.orca/software-factory`.
- An unknown, repeated or missing argument, a lowercase or malformed key, or shell characters in the key exits 2 with `bad-arguments`, usage on stderr and no `orca` call.
- Arguments are parsed and checked before any helper script is sourced.

Every answer prints exactly one JSON object on stdout.
Free text goes to stderr.

## `list` output

Every `list` answer carries all of these fields:

| Field | Type | Meaning |
| -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` |
| `ok` | boolean | `true` only for `ok` |
| `code` | string | Answer code from the table below |
| `message` | string | Short plain message for the owner |
| `generatedAt` | string time | When the command generated the output, in `YYYY-MM-DDTHH:MM:SSZ` UTC format |
| `releaseEnabled` | boolean | True only when `dashboard.actions.release` is the JSON boolean `true` |
| `blockersComplete` | boolean | `false` when any ticket's blockers could not be read or the overall deadline passed; `true` otherwise |
| `failedProjects` | array of strings | Project names whose Linear list could not be read, otherwise `[]` |
| `tickets` | array of objects or null | One row per unreleased owner ticket, or `null` when the list could not be read |

Each ticket row carries:

| Field | Type | Meaning |
| -- | -- | -- |
| `key` | string | Ticket key, for example `ENG-101` |
| `title` | string or null | Ticket title with control characters replaced by a space and capped at 200 characters |
| `url` | string or null | Linear URL when it starts with `https://linear.app/`, otherwise `null` |
| `project` | string | Configured project name |
| `state` | string | Linear state name |
| `blockers` | array of objects or null | Blockers not in state `Done` or `Canceled` as `{key, state}`, `[]` when there are none, or `null` when the blockers could not be read |
| `needsHuman` | boolean | True when the ticket has the `needs-human` label |
| `questions` | array of strings | Recorded open `heldQuestions` for a `needs-human` ticket, otherwise `[]` |
| `questionsNote` | string or null | `Read the ticket in Linear.` when questions are not available, otherwise `null` |
| `releasable` | boolean | False only for a `needs-human` ticket, true otherwise |

`blockers: null` means unknown, never none.
A blocker whose state is `Done` or `Canceled` is left out, matching `check_blockers` in `bin/blockers.sh`.
Every other blocker state, including `Cancelled`, `Duplicate` and a custom completed-type state, is kept so `list` never hides a blocker that intake still enforces.
`list` drops tickets that have `agent-ready`, the idea label, the spec-ready label, or a finished state (type `completed`, `canceled` or `duplicate`, or name `Done`, `Canceled`, `Cancelled` or `Duplicate`).
An unknown project name in Linear is confirmed against one shared `orca linear project list --json` read and fails the list when absent.
A failed or incomplete read for any project answers `linear-unreadable` with `tickets: null` and names every failed project in `failedProjects`; it never prints a partial ticket list.
All pages are read; a missing or repeated cursor, `partial: true`, non-empty `workspaceErrors`, `truncated: true` without a next page, or more than 100 pages fails the read.
A failed local assembly step answers `local-error` with `tickets: null`, exit 6, and never a short or empty ticket list.
The ticket array is passed to `jq` on standard input, so its size is not limited by the maximum command-line argument length.

## `release` output

Every `release` answer carries all of these fields:

| Field | Type | Meaning |
| -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` |
| `ok` | boolean | `true` only for `released` and `already-released` |
| `changed` | boolean or null | `true` when the ticket changed, `false` when it did not, `null` for `unconfirmed` |
| `code` | string | Answer code from the table below |
| `message` | string | Short plain message for the owner |
| `ticket` | string or null | The validated `KEY`, or `null` when the argument is invalid |
| `project` | string or null | The ticket's project name once read, otherwise `null` |
| `steps` | object | Per-step result with fields `state`, `planApproval` and `agentReady` |
| `remainingExcludedLabels` | array of strings | Labels still on the ticket that are listed in `linear.excludedLabels`, for example `security` |

Each value of `steps.state`, `steps.planApproval` and `steps.agentReady` is one of `done`, `already`, `failed`, `not-tried` or `unknown`.
`done` means this run made that step hold, `already` means it held before the run, `failed` means a write was tried and the condition does not hold, `not-tried` means no write was tried, and `unknown` means the second read failed.

Example success answer:

```json
{
  "schemaVersion": 1,
  "ok": true,
  "changed": true,
  "code": "released",
  "message": "The ticket DEV-712 was released. The factory waits for any blockers before it takes the ticket.",
  "ticket": "DEV-712",
  "project": "Acme Storefront",
  "steps": {"state": "done", "planApproval": "done", "agentReady": "done"},
  "remainingExcludedLabels": []
}
```

## Order of checks

1. Validate the arguments.
2. On `release`, refuse with `agent-session` when any agent session signal is set and non-empty, before any Linear call and before the policy switch is read.
3. Record this run in `state/running/` and check the replacement marker `state/replacing.json` once. If it is live, remove the record, change nothing and answer `update-running`.
4. Read the policy (`policy-unreadable`). The policy must be a JSON object and `linear.eligibleStates` must be a non-empty list of strings.
5. Check the configured project registry (`projects-unreadable`): `state/projects.json` when present and each receipt that exists for its rows must be valid JSON. Configured projects come from `bin/projects.sh`, the same set intake uses.
6. On `release`, check `dashboard.actions.release` is the JSON boolean `true` (`switch-off`).
7. On `release`, read the ticket (`ticket-unreadable`). A failed or timed out read, a not-found answer, malformed fields, or a returned identifier other than `KEY` gives `ticket-unreadable`.
8. Refuse `unknown-project` when the project is not configured, `finished` when the ticket is finished, `idea` when it has the idea or spec-ready label, and `needs-human` when it has `needs-human`.
9. Confirm the key is in the owner list read for that project the same way `list` reads it, otherwise `not-owner-ticket`. A failed list read gives `linear-unreadable`.
10. When the ticket has `agent-ready`, no plan label and a state that is eligible or of type `started`, answer `already-released` with exit 0 and no writes.
11. If work remains and an active claim exists (stage not `released` or `done`), or the ticket has `agent-ready` and is of type `started`, refuse with `already-started`. An unreadable claim gives `claim-unreadable`. The claim is checked again right before the first write, and a claim that appeared meanwhile refuses with `already-started` before anything is written.
12. Write only what is needed, stopping at the first failure: move the state to `linear.eligibleStates[0]` when the state is not eligible, remove the plan approval label (`ideas.labels.childPlanLabel`, default `plan-approval-required`), then add `agent-ready` last.
13. Read the ticket again and report from what Linear shows, not from the write exit codes, because a failed or timed out write may still have applied. A state of type `started` counts as released there, matching step 10, so intake claiming the ticket right after `agent-ready` is added is not reported as a failure.

A blocked ticket is not refused by `release`; the answer does not check blockers and the released and partly-released messages say the factory waits for any blockers before it takes the ticket.

Final codes:

- `released`: all three conditions hold after the fresh read, or the ticket is of type `started` with `agent-ready` and no plan label because intake claimed it before the read.
- `partly-released`: some work remains and the ticket changed. The message names what is done, what is left and that running the command again is safe, and says the factory waits for any blockers.
- `release-failed`: some work remains and nothing changed.
- `unconfirmed`: the second read failed; `changed` is `null` and all steps are `unknown`.
- `already-released`: the ticket already had `agent-ready`, no plan label and an eligible or started state; nothing was written.

## Switch, session refusal and signals

`release` is refused with `switch-off` unless `dashboard.actions.release` is the JSON boolean `true`.
A missing key, `false`, the string `"true"`, the number `1`, `null` or a malformed `dashboard` or `actions` object all keep the command off.
`list` still works while the switch is off and reports `releaseEnabled: false`.

The agent session refusal on `release` uses the same environment variable list as `bin/owner-approve.sh`:
`CLAUDECODE`, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE`, `CLAUDE_CODE_IS_COWORK`, `OPENCODE_SESSION_ID`, `OPENCODE_BIN_PATH`, `OPENCODE`, `AGENT`, `AI_AGENT`, `CODEX_SANDBOX`, `CODEX_CI`, `CODEX_THREAD_ID`, `ORCA_SESSION_ID`, `ORCA_AGENT_SESSION_ID`, `ORCA_TASK_ID`, `ORCA_DISPATCH_ID`, `ORCA_WORKER`, `FACTORY_WORKER`, `CI` and `GITHUB_ACTIONS`.
Any one set and non-empty refuses with `agent-session`, exit 4, before any Linear call.
Bots may run `list`; bots must never run `release`.

Before the first write, `HUP`, `INT` and `TERM` answer `interrupted` with exit 129, 130 or 143 and change nothing.
From the first write those signals are ignored until the answer is printed, which the call time limits keep short.
Signals are also ignored while an answer is written and during exit cleanup.

## Exit codes and codes

| Exit | Codes |
| -- | -- |
| 0 | `ok` (list), `released`, `already-released` |
| 2 | `bad-arguments` |
| 3 | `policy-unreadable`, `projects-unreadable`, `claim-unreadable` |
| 4 | `update-running`, `agent-session`, `switch-off`, `unknown-project`, `finished`, `idea`, `needs-human`, `not-owner-ticket`, `already-started` |
| 6 | `linear-unreadable`, `local-error`, `ticket-unreadable`, `release-failed` |
| 7 | `partly-released`, `unconfirmed` |
| 129 | `interrupted` |
| 130 | `interrupted` |
| 143 | `interrupted` |

- `ok`: the list was read completely.
- `bad-arguments`: missing or repeated `--json`, an unknown flag, a missing or repeated key, or a malformed key.
- `policy-unreadable`: the policy file is missing, unreadable or not valid JSON, or `linear.eligibleStates` is missing or not a list.
- `projects-unreadable`: `state/projects.json` or a receipt for one of its rows is not valid JSON, or the configured projects cannot be listed.
- `update-running`: a factory update is replacing files (`state/replacing.json` is live); nothing changed.
- `agent-session`: an agent session signal is set and non-empty.
- `switch-off`: `dashboard.actions.release` is not the JSON boolean `true`.
- `ticket-unreadable`: the ticket read failed, returned not found, returned malformed fields or returned another identifier.
- `unknown-project`: the ticket's project is not configured for the factory.
- `finished`: the ticket is finished.
- `idea`: the ticket has the idea or spec-ready label.
- `needs-human`: the ticket has the `needs-human` label. The command never removes it.
- `not-owner-ticket`: the key is not in the owner's open ticket list for that project.
- `already-started`: the ticket has an active claim, or has `agent-ready` and is of type `started`.
- `claim-unreadable`: the claim file exists but cannot be read or is not valid JSON.
- `linear-unreadable`: a Linear list, project list or owner list read failed or was incomplete.
- `local-error`: a local step while assembling the list failed, so no ticket list is returned.
- `already-released`: the ticket already satisfies the release conditions; nothing was written.
- `released`: the ticket is released.
- `partly-released`: some release steps hold and the ticket changed; running the command again is safe.
- `release-failed`: some release steps remain and nothing changed.
- `unconfirmed`: the ticket could not be read after the writes, so the result is unknown.
- `interrupted`: the command was stopped by `HUP` (129), `INT` (130) or `TERM` (143) before the first write.

## Log line

When something changed, or the result is `unconfirmed`, `release` writes one line to `logs/factory.jsonl` with stage `owner-release` and extra fields `ticket`, `project`, `code`, `message`, `changed`, `steps` and `remainingExcludedLabels`.
`list` writes no log line and no factory file.
