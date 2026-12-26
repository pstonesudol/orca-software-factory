# Software Factory operating guide

> Paths in this guide are the installed layout under `~/.orca/software-factory/`.
In this repository `policy/intake-policy.example.json` is installed as [`intake-policy.json`](POLICY.md), `docs/PLAYBOOK.md` as `PLAYBOOK.md`, `docs/playbook/` as `playbook/`, `automations/` as `prompts/` and `prechecks/` at the top level; `setup/init.sh` does the copying and fills in your project values.
Anything in this guide that names a bot id, ticket, repository or check is a placeholder.

A small, file-based control plane that turns Linear tickets into merged pull requests using Orca bots and OpenCode workers.
A "Factory Lead" bot claims eligible tickets, runs one worker per stage (triage, architect, spec check, developer, QA, code review), opens the PR, drives CI, merges when every rule holds, and closes the ticket.
Everything the factory knows lives in one policy file, one playbook, a few shell scripts and a state folder.

It ran end to end for the first time on 2026-12-01: one test ticket and then real tickets, all merged by the factory.
`docs/role-usage-notes.md` covers the whole first day (six small tickets); the other figures in this guide come from different windows of the same early use.

See [Meet the bots](../README.md#meet-the-bots) in the README for what each bot does, how work moves between them and a diagram of who does what; this guide keeps the model settings and the detailed rules.

## Worker runs and cost

See [guide/cost.md](guide/cost.md#worker-runs-and-cost).

## Layout

See [guide/layout.md](guide/layout.md#layout).

## ofs/ folder

See [guide/layout.md](guide/layout.md#ofs-folder).

## Scoring (phase 1, advisory)

See [guide/scoring.md](guide/scoring.md#scoring-phase-1-advisory).

## Merge speed report

See [guide/scoring.md](guide/scoring.md#merge-speed-report).

## Watched pull requests

See [guide/watched-pull-requests.md](guide/watched-pull-requests.md#watched-pull-requests).

## Prerequisites and first-run checklist

See [guide/prerequisites.md](guide/prerequisites.md#prerequisites-and-first-run-checklist).

## Bot setup (one time, manual)

See [guide/bot-setup.md](guide/bot-setup.md#bot-setup-one-time-manual).

## Escalation bot permission

See [guide/bot-setup.md](guide/bot-setup.md#escalation-bot-permission).

## Installer role

See [guide/installer.md](guide/installer.md#installer-role).

## Merge mode choices

See [guide/merge.md](guide/merge.md#merge-mode-choices).

## Forge layer

See [guide/forge.md](guide/forge.md#forge-layer).

## How it runs

See [guide/how-it-runs.md](guide/how-it-runs.md#how-it-runs).

## Stage routing: code review by worker or by bot

See [guide/stage-routing.md](guide/stage-routing.md#stage-routing-code-review-by-worker-or-by-bot).

## Turning off triage and spec validation

See [guide/stage-routing.md](guide/stage-routing.md#turning-off-triage-and-spec-validation).

## Model roster

See [guide/models.md](guide/models.md#model-roster).

## Event chats and text rules

See [guide/events.md](guide/events.md#event-chats-and-text-rules).

## Releasing tickets, ops-only tickets and Linear access

See [guide/releasing-tickets.md](guide/releasing-tickets.md#releasing-tickets-ops-only-tickets-and-linear-access).

## Idea lane

See [guide/idea-lane.md](guide/idea-lane.md#idea-lane).

## Merge modes and owner approval

See [guide/merge.md](guide/merge.md#merge-modes-and-owner-approval).

## Claude pull request review

See [guide/claude-review.md](guide/claude-review.md#claude-pull-request-review).

## Shared versus per project

See [guide/multi-project.md](guide/multi-project.md#shared-versus-per-project).

## Adding another Linear project and GitHub repo

See [guide/multi-project.md](guide/multi-project.md#adding-another-linear-project-and-github-repo).

## Intake pause and one-command update

See [guide/installer.md](guide/installer.md#intake-pause-and-one-command-update).

## Changing an allowed setting

See [guide/installer.md](guide/installer.md#changing-an-allowed-setting).

## Troubleshooting

See [guide/troubleshooting.md](guide/troubleshooting.md#troubleshooting).

## Caveats

See [guide/caveats.md](guide/caveats.md#caveats).

## Lessons learned

See [guide/caveats.md](guide/caveats.md#lessons-learned).
