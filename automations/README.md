# Automation prompts

The exact prompt text of every Orca automation the factory uses, one file each (`*.txt`), plus `create-automations.sh` with the `orca automations create` commands.
All of them run as the Factory Lead bot, in a new chat per run. No secrets are stored here: ids of repos, teams and workspaces were left out, and paths use `~` or `$HOME`.

| File | Automation | Trigger | Precheck gate | Runs in | Results to |
|---|---|---|---|---|---|
| `event-ci-failed` | Factory event: github.ci_failed | `github.ci_failed` | `none` | new | thread |
| `event-review-comment` | Factory event: github.review_comment | `github.review_comment` | `none` | new | thread |
| `event-issue-created` | Factory event: linear.issue_created | `linear.issue_created` | `none` | new | thread |
| `event-issue-moved` | Factory event: linear.issue_moved | `linear.issue_moved` | `none` | new | thread |
| `event-pr-merged` | Factory event: github.pr_merged | `github.pr_merged in=<owner/repo>` | `none` | new | chat |
| `approval-sweep` | Factory approval sweep | `* * * * *` | `bin/sweep.sh approvals` | new | chat |
| `health-sweep` | Factory health sweep | `*/30 * * * *` | `bin/sweep.sh health` | new | chat |
| `idea-sweep` | Factory idea sweep | `*/30 * * * *` | `bin/sweep.sh ideas` | new | chat |
| `intake-sweep` | Factory intake sweep | `*/10 * * * *` | `bin/sweep.sh intake` | new | chat |
| `score-summary-sweep` | Factory score summary | `0 9 * * 1` | `bin/sweep.sh score-summary` | new | chat |

The five scheduled sweeps run their routine scripts directly through `bin/sweep.sh <kind>` as the automation `--precheck` with `--precheck-timeout 600`.
The script exits 0 only when a decision or a failure report is waiting, and exits 1 when the scripts needed no decision; an AI session starts only for the report, acknowledges it with `bin/sweep.sh ack <kind> <id>`, and never reruns the sweep.
A prompt file naming the playbook topic for each kind stays in step with `automations/create-automations.sh` and `setup/setup.sh`.

Edit a prompt in place with `orca automations edit <id> --prompt "$(cat prompts/<file>.txt)"`.

`orca-factory setup` creates the missing general scheduled sweeps by exact automation name after a yes, except the Factory approval sweep, which has its own question at a terminal because it runs every minute and carries out merges the owner has approved and which `--yes` never creates; it never creates the event automations, so create those in the Orca UI.

`precheck-approvals.sh` is a read only gate: it looks only at claims in stage `awaiting-approval` for covered projects, checks that `allowBotMerge` is true for the repository, and runs `bin/approval.sh` for the label or owner `/merge` comment signal that `bin/approvals.sh` accepts; when no claim is in `awaiting-approval` it makes no forge call and exits 1. When the gate exits 1, `bin/sweep.sh approvals` also runs `bin/early-batch.sh` once per covered project when a batch object sets `testWhileWaiting` true or `state/early-batch` exists, and that tick's output never becomes a decision. Projects listed in `linear.excludedProjects` are skipped by policy project key and by GitHub `owner/repo` (or GitLab project path), so OpenChamber is never woken, and a repository with `allowBotMerge` false never wakes the sweep because `bin/approvals.sh` could only report waiting for manual merge there. Risk: if `bin/merge.sh` hits a forge or network error before it changes the claim stage (exit 6), the claim stays in `awaiting-approval` with the approval still present, so the precheck can wake the sweep once a minute until the forge is readable again; that is bounded by the outage, each wake does the same read only retry, and no cooldown file is kept because a precheck that writes state would break the changes nothing rule.

The four scheduled sweeps (health, idea, intake and score summary) were created from the CLI; the approval sweep command is in `create-automations.sh` and its live automation is created by Factory Lead after merge with the owner's agreement. The four event automations were scoped to the GitHub repo or the Linear team in Orca, and that scope syntax was not verified here. The `event-pr-merged` automation is created by hand after an install, once the owner agrees, and its `<owner/repo>` repository scope is filled in then; export `OWNER_REPO=<owner/repo>` first and run only that `github.pr_merged` create command, because running the whole script on an existing install would recreate the sweeps. Its results go to chat, not to thread, because threading would post on every merged pull request. The intake and health sweeps remain the fallback for a lost event. The score summary's weekly trigger is a placeholder cadence to be confirmed by the owner.

## Changing the cadence of a live automation

`create-automations.sh` only creates automations, so editing it does not change an automation that is already running. To move a live automation to the new schedule, find its id with `orca automations list`, then edit its trigger:

- Intake sweep: `orca automations edit <id> --trigger "*/10 * * * *"`
- Health sweep: `orca automations edit <id> --trigger "*/30 * * * *"`

The health, idea and intake sweep prompts were unchanged by the cadence change. The GitLab webhook prompt changed to say the health sweep runs every 30 minutes and that a merge request action `merge` follows the post-merge steps, so an existing GitLab webhook automation needs its prompt updated too:

`orca automations edit <id> --prompt "$(cat prompts/event-gitlab-webhook.txt)"`

## Updating prompts on a live automation

An install or upgrade updates the prompt files under `prompts/` but not the automations that are already running.
Find each automation id with `orca automations list`, then run this from `~/.orca/software-factory/` for every live sweep and event automation, using the matching file name under `prompts/` for each one:

`orca automations edit <id> --prompt "$(cat prompts/<file>.txt)"`

That covers the approval, health, idea, intake and score summary sweeps and the CI failed, GitLab webhook, issue created, issue moved, pr merged and review comment event automations.

Authored by AI

## Moving the live scheduled sweeps to scripts (DEV-816)

Live automations are edited after this change merges, one at a time, with one `orca automations edit` that changes the precheck, timeout and prompt together.
Find each id first with `orca automations list --json | jq -r '.result.automations[] | select(.name=="<automation name>") | .id'`.
The approval sweep needs the owner's own yes before it is edited; the intake sweep is the recommended first one to move, with a live check before the others.
The rollback commands run from the install folder, which is not a git checkout, so each fetches the old prompt from the template repository at `<last-release-tag>` with curl.

| Automation | Edit command | Rollback command |
|---|---|---|
| Factory intake sweep | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/bin/sweep.sh intake" --precheck-timeout 600 --prompt "$(cat ~/.orca/software-factory/prompts/intake-sweep.txt)"` | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/precheck-intake.sh" --precheck-timeout 60 --prompt "$(curl -fsSL https://raw.githubusercontent.com/pstonesudol/orca-software-factory/<last-release-tag>/automations/intake-sweep.txt)"` |
| Factory health sweep | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/bin/sweep.sh health" --precheck-timeout 600 --prompt "$(cat ~/.orca/software-factory/prompts/health-sweep.txt)"` | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/precheck-health.sh" --precheck-timeout 600 --prompt "$(curl -fsSL https://raw.githubusercontent.com/pstonesudol/orca-software-factory/<last-release-tag>/automations/health-sweep.txt)"` |
| Factory idea sweep | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/bin/sweep.sh ideas" --precheck-timeout 600 --prompt "$(cat ~/.orca/software-factory/prompts/idea-sweep.txt)"` | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/precheck-ideas.sh" --precheck-timeout 60 --prompt "$(curl -fsSL https://raw.githubusercontent.com/pstonesudol/orca-software-factory/<last-release-tag>/automations/idea-sweep.txt)"` |
| Factory approval sweep | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/bin/sweep.sh approvals" --precheck-timeout 600 --prompt "$(cat ~/.orca/software-factory/prompts/approval-sweep.txt)"` | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/precheck-approvals.sh" --precheck-timeout 60 --prompt "$(curl -fsSL https://raw.githubusercontent.com/pstonesudol/orca-software-factory/<last-release-tag>/automations/approval-sweep.txt)"` |
| Factory score summary | `orca automations edit <id> --precheck "$HOME/.orca/software-factory/bin/sweep.sh score-summary" --precheck-timeout 600 --prompt "$(cat ~/.orca/software-factory/prompts/score-summary-sweep.txt)"` | `orca automations edit <id> --precheck "" --precheck-timeout 60 --prompt "$(curl -fsSL https://raw.githubusercontent.com/pstonesudol/orca-software-factory/<last-release-tag>/automations/score-summary-sweep.txt)"` |

The event automations keep their AI session and prompts unchanged, as decided for DEV-816.
The live-only `precheck-conflicts.sh` automation is not in this repository and is not moved by this change.
The health and intake sweeps remain the fallback for a lost event.
