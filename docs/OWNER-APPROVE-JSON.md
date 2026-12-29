# Owner approve JSON contract

This document defines the output of `bin/owner-approve.sh`, the dashboard command that records the owner's approval of one pull request by adding the configured approval label (`merge.approval.approvedLabel`, default `merge-approved`).

## What the command is and what it is not

`bin/owner-approve.sh` implements version 1 of this contract.

The command only records the approval label on the pull request the dashboard showed.
It never merges, never runs `bin/merge.sh` or `bin/approvals.sh`, and never enables forge auto-merge.
The existing approval sweep picks the label up as it does a label the owner adds by hand, and the merge rule still checks every `merge.requires` condition and voids the approval when the pull request's own diff changes.
It writes no claim field, so the approval, sweep and merge scripts keep working unchanged.

The command is off unless the policy sets the JSON boolean `dashboard.actions.approve` to `true`.
The flag is false by default.
A consumer discovers whether the installed factory has this command from the top-level `features` array of `bin/status.sh --json`, which contains `owner-approve`; a missing `owner-approve` means the installed factory is older and the consumer shows "Update the factory to use this".
The status contract is in [STATUS-JSON.md](STATUS-JSON.md).

Ticket, review and comment text is untrusted and is never part of a command.
The command runs only fixed forge calls through the forge layer, with the validated ticket key, pull request number, head and the policy label name.

## Arguments

```text
bin/owner-approve.sh KEY --pr N --head SHA --json [--repo SLUG] [--sf DIR]
```

- `KEY` must match `^[A-Za-z0-9]+-[0-9]+$`.
- `N` must be a positive whole number.
- `SHA` must be a full lowercase commit, 40 or 64 hexadecimal characters. A short or uppercase commit is refused with `bad-arguments`, because the check compares it against the live head.
- `--json` is required and must appear once.
- `--repo SLUG` selects the repository by its slug, resolved the same way as `resolve_repo` in `bin/settings.sh`; with one repository in the policy it may be omitted.
- `--sf DIR` selects the factory folder, defaulting to `~/.orca/software-factory`.
- An unknown flag, a repeated flag, a missing value or a malformed value exits 2 with `bad-arguments` and usage on stderr.
- Without `--json` the command prints only usage on stderr and exits 2.

Every answer prints exactly one JSON object on stdout.
Free text goes to stderr.

## Output fields

Every answer carries all of these fields:

| Field | Type | Meaning |
| -- | -- | -- |
| `schemaVersion` | integer | Contract version, currently `1` |
| `ok` | boolean | `true` only for `approved` and `already-approved` |
| `approved` | boolean | `true` for `approved` and `already-approved`, otherwise `false` |
| `changed` | boolean | `true` only for `changed` |
| `code` | string | Answer code from the table below |
| `message` | string | Short plain message for the owner |
| `ticket` | string or null | The validated `KEY` |
| `repository` | string or null | The resolved repository identifier (`owner/repo` on GitHub), or `null` before it is known |
| `pullRequest` | integer or null | The pull request number, or `null` when the argument is not valid |
| `head` | string or null | The live head commit when read, otherwise the requested `--head` |
| `diffSha` | string or null | The 16-character diff hash once read, otherwise `null` |
| `labelLeftBehind` | boolean | `true` only for `label-left-behind` |

Example success answer:

```json
{
  "schemaVersion": 1,
  "ok": true,
  "approved": true,
  "changed": false,
  "code": "approved",
  "message": "The approval label was added to the pull request.",
  "ticket": "ENG-101",
  "repository": "acme/widgets",
  "pullRequest": 42,
  "head": "0123456789abcdef0123456789abcdef01234567",
  "diffSha": "0123456789abcdef",
  "labelLeftBehind": false
}
```

Example refusal answer:

```json
{
  "schemaVersion": 1,
  "ok": false,
  "approved": false,
  "changed": true,
  "code": "changed",
  "message": "The pull request changed since the dashboard showed it.",
  "ticket": "ENG-101",
  "repository": "acme/widgets",
  "pullRequest": 42,
  "head": "fedcba9876543210fedcba9876543210fedcba98",
  "diffSha": "fedcba9876543210",
  "labelLeftBehind": false
}
```

## Order of checks

1. Validate the arguments.
2. Refuse with `agent-session` when any agent session signal is set and non-empty, before any forge call and before the policy switch is read.
3. Record this run in `state/running/` and check the replacement marker `state/replacing.json` once. If it is live, remove the record, change nothing and answer `update-running`; children run normally and never inherit the record-only mode.
4. Read the policy (`policy-unreadable`), then check `dashboard.actions.approve` is the JSON boolean `true` (`switch-off`).
5. Resolve the repository (`wrong-repository`), find the claim for `KEY` in that repository (`wrong-repository`), read it (`claim-unreadable`), and check the claim stage is `awaiting-approval` (`wrong-stage`), the claim repository matches (`wrong-repository`), the claim pull request number matches (`wrong-pull-request`) and bot merging is allowed (`bot-merge-off`).
6. Take the per-ticket claim lock (`claim-busy`), then re-read the claim and re-check stage, repository and pull request number.
7. Read the live pull request state and head. A merged or closed pull request refuses with `pull-request-merged` or `pull-request-closed`.
8. Read the live diff hash the same way `bin/merge.sh` and `bin/clear-approval.sh` compute it. If the live head differs from `--head` or the claim's `awaitingHead`, or the diff hash differs from the claim's `awaitingDiffSha`, answer `changed` and add no label.
9. Read the labels. If the approval label is already present, answer `already-approved` and add and remove nothing.
10. Add the approval label with one forge call (`approve` adds the label; the awaiting label is left in place).
   If the add fails, read the labels again. If they read back without the label, nothing is left behind; if the label is present or the labels cannot be read, remove the label before answering `forge-unreadable`, and answer `label-left-behind` if removal fails.
11. Read the head again. If it moved, remove the label and answer `changed`.
12. If the second head read fails or cannot be parsed, remove the label and answer `forge-unreadable`. An unreadable forge answer never approves.
13. If removing the label fails, answer `label-left-behind` and name the label, repository and pull request in the message, which says the label must be removed by hand.
14. On a new approval, write one line to `logs/factory.jsonl` with stage `owner-approve` and extra fields `ticket`, `repository`, `pullRequest`, `head` and `diffSha`.

The command never removes a label that was already present when it read the labels; `already-approved` adds and removes nothing.
The claim lock is released on exit by a trap.
The `TERM`, `INT` and `HUP` traps are installed after argument validation and the `jq` check, before the policy is read and before `bin/lib.sh` and `bin/approval-diff.sh` are sourced.
From that point a stop signal stops the command with an `interrupted` answer on stdout like any other answer: it removes the label if this run may have added it, and still releases the claim lock even when the signal arrives while the lock is being taken.
If removal fails, the command answers `label-left-behind` with exit 7.
A stop signal before that point, while the arguments are being validated, can exit without a JSON answer.
Once the approval is final (the label was added and the head was read back unchanged), `TERM`, `INT` and `HUP` are ignored: the command answers `approved` with exit 0 and leaves the label on the pull request, so the answer, the exit code and the label always agree.
`TERM`, `INT` and `HUP` are also ignored at the start of writing an answer and of the exit cleanup, so stdout always holds exactly one JSON object and the claim lock is still released.

## Exit codes and codes

| Exit | Codes |
| -- | -- |
| 0 | `approved`, `already-approved` |
| 2 | `bad-arguments` |
| 3 | `policy-unreadable`, `claim-unreadable` |
| 4 | `switch-off`, `agent-session`, `update-running`, `wrong-stage`, `wrong-pull-request`, `wrong-repository`, `bot-merge-off`, `pull-request-merged`, `pull-request-closed`, `claim-busy` |
| 5 | `changed` (head moved, diff changed, or head moved just after the label) |
| 6 | `forge-unreadable` |
| 7 | `label-left-behind` |
| 129 | `interrupted` |
| 130 | `interrupted` |
| 143 | `interrupted` |

- `approved`: the label was added and the head did not move. The approval sweep will pick it up.
- `already-approved`: the label was already on the pull request; nothing was added or removed.
- `bad-arguments`: missing `--json`, a bad key, a non-numeric `--pr`, a malformed, short or uppercase `--head`, an unknown flag or a repeated argument.
- `policy-unreadable`: the policy file is missing, unreadable or not valid JSON.
- `claim-unreadable`: the claim file cannot be read or is not valid JSON.
- `switch-off`: `dashboard.actions.approve` is not the JSON boolean `true`.
- `agent-session`: an agent session signal is set and non-empty.
- `update-running`: a factory update is replacing files (`state/replacing.json` is live). The command changed nothing, removed its running record and asks to try again in a minute.
- `wrong-stage`: the claim is not in `awaiting-approval`.
- `wrong-pull-request`: the claim names another pull request number.
- `wrong-repository`: there is no claim for this ticket in this repository, the claim names another repository, or `--repo` names no configured repository.
- `bot-merge-off`: bot merging is off for this repository (`merge.allowBotMerge` false or the repository `allowBotMerge` false), so the owner merges by hand.
- `pull-request-merged`: the pull request is already merged.
- `pull-request-closed`: the pull request is closed.
- `claim-busy`: the per-ticket claim lock is held by another owner.
- `changed`: the live head or diff no longer matches the claim baseline, or the head moved just after the label was added. Any label added by this command has been removed unless the answer is `label-left-behind`.
- `forge-unreadable`: a forge read failed or returned an answer that could not be parsed, or the label could not be added. Any label added before the failure has been removed unless the answer is `label-left-behind`.
- `label-left-behind`: the label could not be removed after a failure or a moved head. The message names the label, repository and pull request and says the label must be removed by hand.
- `interrupted`: the command was stopped by `HUP` (129), `INT` (130) or `TERM` (143) before the approval was final. It records no approval. Any label this run added was removed first unless the answer is `label-left-behind`, and the claim lock is released.

No refused or changed answer leaves the approval label behind, except `label-left-behind`, which reports that removal failed.

## The agent session refusal and what it cannot stop

The agent session signals are environment variables that an agent harness sets and a person's own shell or the Orca plugin host does not:

- `CLAUDECODE`
- `CLAUDE_CODE_ENTRYPOINT`
- `CLAUDE_CODE`
- `CLAUDE_CODE_IS_COWORK`
- `OPENCODE_SESSION_ID`
- `OPENCODE_BIN_PATH`
- `OPENCODE`
- `AGENT`
- `AI_AGENT`
- `CODEX_SANDBOX`
- `CODEX_CI`
- `CODEX_THREAD_ID`
- `ORCA_SESSION_ID`
- `ORCA_AGENT_SESSION_ID`
- `ORCA_TASK_ID`
- `ORCA_DISPATCH_ID`
- `ORCA_WORKER`
- `FACTORY_WORKER`
- `CI`
- `GITHUB_ACTIONS`

Any one of them set and non-empty refuses with `agent-session`, exit 4, before any forge call and before the switch is read.
There is no opt-out variable and no backdoor.
The test suite runs the command with those variables cleared through `env -u`, which is also what a person's own terminal looks like.
A TTY check is deliberately not used, because the dashboard plugin runs the command with no terminal attached.

Plainly, these signals cannot stop a bot that unsets the variables before running the command, a bot that adds the `merge-approved` label through `gh` or the API directly, a bot that edits `dashboard.actions.approve` or the policy by hand, or a program that presses the dashboard's second "Are you sure?" button.
The owner's decision of 25 December 2026 is a second "Are you sure?" press and not a Mac password check, so the second press is not proof that a person pressed it.
What does hold is downstream: `bin/merge.sh` still enforces every `merge.requires` condition on the live head and voids the approval when the pull request's own diff changes, so a forged approval cannot merge unreviewed or failing code.
The playbook rule that bots must never run this command is a rule, not an enforcement.

## Log line

A newly approved run appends one line to `logs/factory.jsonl`:

```json
{"time":"2026-12-25T12:00:00Z","project":"Widgets","issue":"ENG-101","stage":"owner-approve","result":"approved pull request 42 at 0123456789abcdef0123456789abcdef01234567 diff 0123456789abcdef","ticket":"ENG-101","repository":"acme/widgets","pullRequest":42,"head":"0123456789abcdef0123456789abcdef01234567","diffSha":"0123456789abcdef"}
```

The `ticket`, `repository`, `pullRequest`, `head` and `diffSha` fields carry the ticket, repository, pull request, commit and diff hash.
