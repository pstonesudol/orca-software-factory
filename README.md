<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hero.dark.svg">
  <img alt="Orca Software Factory: a Linear ticket moves through build, QA and code review to a pull request waiting for the owner." src="docs/assets/hero.light.svg">
</picture>

# Orca Software Factory

[![CI](https://github.com/pstonesudol/orca-software-factory/actions/workflows/ci.yml/badge.svg)](https://github.com/pstonesudol/orca-software-factory/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Turn a Linear ticket into a reviewed GitHub pull request on your Mac. [Orca](https://github.com/stablyai/orca) bots coordinate OpenCode workers in a separate git worktree for each ticket. You decide when to release the work and when to merge it.

## Who this is for

This is for a solo developer or small team on macOS that runs Linear for tickets and GitHub or GitLab for code, uses Orca with OpenCode, and wants each released Linear ticket to become a reviewed pull request without hand-running the steps. It is tested only on macOS and only against GitHub and GitLab. It needs Orca and OpenCode, so it does nothing without them.

## What you need

See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/GUIDE.md](docs/GUIDE.md), an index of the topic files under `docs/guide/`, for the labels, bots and automations.

- macOS, the only platform tested.
- Orca installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open pull requests on your repo (`gh auth login`, then `gh auth status`).
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for (`opencode models`).
- A Linear API key connected to Orca: save the key to a temporary file, run `orca linear connect < keyfile`, then delete the file. Orca stores the key; the factory scripts never read it.
- Linear connected to Orca, with a team and project, and workflow states named Todo, In Progress and Done in your team.
- A local clone of your repo, added to Orca as a repo, with dependencies installed once.
- CI on your repo with named checks, and ideally branch protection requiring them.
- The Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `needs-revision`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`. The GitHub pull request labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use.
- Ten Orca bots created with the OpenCode harness (Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation, Installer), each with a model set in the Orca UI to the exact id from the table in [Bot setup](docs/guide/bot-setup.md#bot-setup-one-time-manual).
- The Orca automations created (four scheduled sweeps and four event automations, which are automatic wake-ups triggered by an event such as a failed check or a review comment), as described in [How it runs](docs/guide/how-it-runs.md#how-it-runs) and [Event chats and text rules](docs/guide/events.md#event-chats-and-text-rules).
- Scheduled sweeps run their routine scripts first through `bin/sweep.sh <kind>` and start a Factory Lead session only for a decision or failure report; event automations keep their AI session.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/ticket-journey.dark.svg">
  <img alt="An example ticket, ENG-1 in acme/storefront, moving through release, plan, build, QA, code review, pull request, owner approval by merge-approved label and squash merge." src="docs/assets/ticket-journey.light.svg" width="420">
</picture>

[Static view: a ticket's journey](docs/assets/ticket-journey.still.svg)

<details>
<summary>Read the run step by step</summary>

This run is a worked example from the author's own setup: `ENG-1` and `acme/storefront` are example values, so substitute your own ticket key and repository.

1. **Todo:** ENG-1: Add a kind column to media records.
2. The owner removes `plan-approval-required` and adds `agent-ready` in Linear.
3. The Factory Lead claims the ticket. The Architect plans the change and the Developer builds it.
4. QA checks the implementation. Code Review examines the diff.
5. The Factory Lead opens a PR in `acme/storefront`. Once checks pass, the run waits for approval.
6. The owner adds `merge-approved`. With bot merges enabled, the factory rechecks the PR and squash merges it.

</details>

**New here? Start with [setup/INSTALL.md](setup/INSTALL.md). [docs/INIT.md](docs/INIT.md) is a secondary walkthrough for your own repo and Linear team that points back to it. When a ticket or pull request is not moving, read [Troubleshooting](docs/guide/troubleshooting.md#troubleshooting).**

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/connections.dark.svg">
  <img alt="A Linear ticket reaches the Orca bots, which start a worker in a separate worktree per ticket. The work becomes a GitHub pull request that the owner approves." src="docs/assets/connections.light.svg" width="420">
</picture>

[Static view: how the parts connect](docs/assets/connections.still.svg)

Rebuild it with `bash docs/assets/build-connections.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0). It regenerates the three SVGs from docs/assets/src/connections.ofk.

Rebuild the hero banner with `bash docs/assets/build-hero.sh` (Node). It copies and checks the light and dark SVGs from docs/assets/src/hero.light.svg and hero.dark.svg.

Rebuild the roles diagram with `bash docs/assets/build-roles.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0), which regenerates the three SVGs from docs/assets/src/roles.ofk.

The template targets **macOS**, with a forge layer for **GitHub and GitLab** (`bin/forge.sh`; set `"forge": "gitlab"` per repository, GitHub stays the default). The GitLab side is unit-tested on stubs and was also driven end to end against a real, disposable GitLab project, through a real pipeline and a real squash merge; see Status below. Keep Orca desktop open and the Mac awake. The factory and bot merges are both off by default. The preview shows an enabled factory with bot merges explicitly allowed in `onApproval` mode.

- **Before work starts:** `plan-approval-required` blocks intake. In the optional idea lane (the path that turns a rough idea into a spec and proposed tickets), choose `approve-split` for child tickets or `approve-project` for a new project with milestones and tickets. Neither starts implementation. `needs-human` blocks intake and merge.
- **Before merge:** The factory checks for an approved review comment on the latest PR head. A branch update can carry the review forward if the diff is unchanged.
- **At the owner gate:** Add `merge-approved` or comment exactly `/merge` on the waiting PR. If the diff differs from the one recorded when the PR entered the queue, the final check voids approval and asks again.

## Meet the bots

A **bot** is a standing role in Orca, with its own chat and its own model setting. A **worker** is a short-lived OpenCode session started for one **stage** (one step of a ticket's pipeline) of one ticket, in that ticket's own **worktree** (a separate checkout of the repository). A **sweep** is a scheduled check the factory runs, and the **policy** is the factory's `intake-policy.json` settings file. A **claim** is the factory's record that it has taken a ticket and which stage that ticket is in. Most stages run as workers. Code review can run as either a worker or the Code Reviewer bot, chosen by `stageRouting.codeReviewer` in the policy (default `worker`; see [stage routing](docs/guide/stage-routing.md#stage-routing-code-review-by-worker-or-by-bot) and the [playbook](docs/playbook/stage-routing.md#stage-routing-code-review-by-worker-or-by-bot)).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/roles.dark.svg">
  <img alt="A single column shows who does what in the factory. The main path starts with Linear tickets and labels, the intake sweep script and the claim script. The Factory Lead bot starts each stage with the run script and gets every result. In order, the run script starts the triage worker, the architect worker and the spec validator worker. The overlap gate script checks that no other work touches the same files, then the run script starts the developer worker and the QA validator worker. Code review runs in one of two ways. When bot review is off (default), the code reviewer worker reviews first, and the pull request opens after it approves. When bot review is on, the pull request opens first, the review-stage script asks the Code Reviewer bot, and if it has not answered within 10 minutes (default), the code reviewer worker reviews. The PR maintenance worker runs only when a fix is needed, and its arrow back to the Factory Lead bot stands for the next round after a fix. GitHub holds pull requests, checks and the app reviewers, the owner adds merge-approved, and the approvals script, merge script and finish script close the ticket. Every stage worker reports its result back to the Factory Lead bot. A second group holds the other bots and workers, the idea sweep script, the health sweep script, the watchdog script and the recover script: the Architect bot, which answers design questions for the Factory Lead bot, the Lightweight Triage bot, Spec Validator bot, Developer bot, QA Validator bot, PR Maintenance bot, Complex Escalation bot in its own box (one extra try after a stage fails twice), Installer bot, Idea design worker and Idea criteria worker." src="docs/assets/roles.light.svg" width="420">
</picture>

[Static view: who does what](docs/assets/roles.still.svg)

The scheduled checks start the sweeps, the review-stage script asks the Code Reviewer bot only when bot review is on, and every stage worker reports its result to the Factory Lead bot.

<details>
<summary>Text description of the diagram</summary>

- The diagram has two groups: the main path and the other bots and workers.
- On the main path, Linear holds the tickets and labels. A ticket reaches the intake sweep script and the claim script.
- The Factory Lead bot is the standing bot that starts each stage with the run script and gets every result. The run script starts one short-lived worker for the stage.
- In order, the run script starts the triage worker, the architect worker and the spec validator worker.
- The overlap gate script checks that no other work touches the same files. It runs after the spec validator worker and before the developer worker.
- The run script starts the developer worker and the QA validator worker.
- Code review runs in one of two ways.
- Bot review off (default): the code reviewer worker reviews first, and the pull request opens after it approves.
- Bot review on: the pull request opens first, then the review-stage script asks the Code Reviewer bot. If it has not answered within 10 minutes (default), the code reviewer worker reviews.
- The setting `stageRouting.botReplyTimeoutMinutes` sets the waiting time; its default is 10.
- A bot chat that is still working past that time keeps waiting up to the worker hard limit, while a stopped or silent chat still falls back to the worker reviewer; working means the chat's last turn state is `open` (`running` is also accepted), stopped means the chat is closed or missing, and silent means the chat is not closed and has no active turn.
- The PR maintenance worker runs only when a fix is needed.
- Every stage worker reports its result back to the Factory Lead bot. The arrow from the PR maintenance worker back to the Factory Lead bot stands for the next round after a fix. The other bots never pass work directly to each other.
- GitHub holds pull requests, checks and the app reviewers. The owner adds the `merge-approved` label.
- Then the approvals script, the merge script and the finish script close the ticket.
- The other group holds the bots and workers that are not on the main path: the Architect bot (answers design questions for the Factory Lead bot), the Lightweight Triage bot, Spec Validator bot, Developer bot, QA Validator bot, PR Maintenance bot, Installer bot, Idea design worker and Idea criteria worker. It also holds the idea sweep script, the health sweep script, the watchdog script and the recover script.
- Complex Escalation bot has its own box: one extra try after a stage fails twice. It is not a stage worker.
- The scheduled checks start the idea and health sweeps. The watchdog script and the recover script clean up stuck work.

</details>

Every project term and every setting a user can change is defined in the [glossary](docs/GLOSSARY.md).

| Bot | What it does | When it works | Who it hands its result to | What it must never do |
| --- | --- | --- | --- | --- |
| **Factory Lead** | Takes eligible tickets, starts one worker per stage, opens the pull request, posts the review record, runs the merge queue (merges overlapping pull requests one at a time) and closes the ticket. | On every sweep (intake every 10 minutes, health every 30 minutes, ideas every 30 minutes, approval every minute) and on every event automation (a wake-up triggered by an event such as a failed check or a review comment). | The owner, Linear and the code host (GitHub or GitLab). | Merge unless both the policy and the repository allow bot merging and every merge rule in the policy's `merge.requires` list holds; enable auto-merge; bypass branch protection. |
| **Architect** | Writes the plan and acceptance criteria to `FACTORY_PLAN.md` (never committed), and answers a held ticket's design questions in one round when Factory Lead asks. | At stage `architect`, in the idea lane design pass (the path that turns a rough idea into a spec and tickets), and when answering a held ticket's questions. | Factory Lead. | Write code, write to Linear, or commit `FACTORY_PLAN.md`. |
| **Lightweight Triage** | Screens the ticket before any build: small, clear, in scope, and every acceptance criterion verifiable with the factory's tools. When it is not, holds the ticket with all open questions at once. | At stage `triage`, the first stage unless skipped. | Factory Lead. | Change anything, write to Linear, or raise questions one at a time. |
| **Spec Validator** | Checks the plan against the ticket and can reject it back to the Architect once. In the idea lane it writes the acceptance criteria and flags criteria the factory cannot verify. | At stage `spec` and in the idea lane criteria pass. | Factory Lead. | Change code, reject more than once, or write to Linear. |
| **Developer** | Implements the plan on `factory/<TICKET>` branches with Conventional Commit messages (commit messages with a type prefix, such as `fix: ...` or `docs: ...`), adds tests and the `changelog.d/<TICKET>.md` entry, runs the pre-handoff checks (the repository's local checks, such as lint and tests) and reports one line per check. | At stage `dev`, after the overlap gate (the check that no other open pull request or active ticket touches the same files) passes. | Factory Lead. | Merge, enable auto-merge, bypass branch protection, touch `main`, edit `CHANGELOG.md` directly, or be its own only validator. |
| **QA Validator** | Verifies each acceptance criterion independently. It reports the exact command, its result and PASS or FAIL per criterion, with a verdict line `QA: PASS` or `QA: FAIL`. | At stage `qa`. | Factory Lead, whose `bin/review-comment.sh` puts the evidence on the pull request. | Fix code, or pass a criterion without saying how it was checked. |
| **Code Reviewer** | Reviews `git diff origin/<base>...HEAD`, reads the Linear ticket first and the plan second, and lists blocking findings with a verdict. | At stage `review`, as a worker or as a bot depending on `stageRouting.codeReviewer`. | Factory Lead, which posts the verdict as the review comment. | Comment, push, merge, or reject on the plan alone when the plan and the ticket disagree. |
| **PR Maintenance** | Fixes failing CI (automated checks), review comments and conflicts on a factory pull request. It always pushes (never force pushes), confirms the push and reports the new head sha (the latest commit id) with the local checks it ran; `bin/merge.sh` waits for the remote checks. | At stage `fix`, up to `limits.maxRemediationAttempts` real-problem rounds and up to `limits.maxClashRounds` base branch clash repair rounds (default 10, which do not count against `limits.maxRemediationAttempts`), one fixer per pull request under the `pr-<N>` lock (a marker that lets only one worker touch that pull request at a time). | Factory Lead, which voids the old review with `bin/clear-approval.sh` and requests a fresh review. | Merge, force push, or request a review from an app. |
| **Complex Escalation** | Takes one hard problem a normal stage could not finish, and may fix, commit and push on a factory branch that has an active claim. | Once, after a stage has failed twice. It is not part of a normal ticket. | Factory Lead, with `RESULT: NEEDS HUMAN` when the fix is unclear or out of scope. | Merge, push to `main`, touch a branch outside an active claim, or change the policy or branch protection. |
| **Installer** | Carries one owner-approved merged fix from this template into the live factory at `~/.orca/software-factory` with `bin/install-fix.sh`, after the safety and approval gates. It reports the backup path and the one-line rollback command. | Only when the owner asks and the factory is idle. It is not part of a normal ticket. | The owner, in its own bot channel, and through Factory Lead for anything written to Linear. | Add `install-approved` itself, run while a claim, a merge or a PR Maintenance fix is active, touch `intake-policy.json`, `logs/` or the owner's bot folders, or push or merge. |

Model settings and setup are in [Bot setup](docs/guide/bot-setup.md#bot-setup-one-time-manual), [Model roster](docs/guide/models.md#model-roster) and [Stage routing](docs/guide/stage-routing.md#stage-routing-code-review-by-worker-or-by-bot) under `docs/guide/`. The detailed procedure is in [docs/PLAYBOOK.md](docs/PLAYBOOK.md) and the topic files under `docs/playbook/`.

### How they work together

This walkthrough follows one example ticket from release to merge. `ENG-1` and `acme/storefront` are example values, so substitute your own ticket key and repository.

1. The owner releases the ticket: remove `plan-approval-required` and add `agent-ready`. Both changes are made by the owner.
2. The intake sweep claims it. Factory Lead sets the Linear ticket to In Progress, adds a comment, and creates the ticket's worktree and branch `factory/ENG-1`.
3. Lightweight Triage screens the ticket and hands the screening result to Factory Lead: either pass, or a hold that lists all open questions at once.
4. The Architect writes `FACTORY_PLAN.md` with the plan and acceptance criteria, then hands the plan to Factory Lead.
5. The Spec Validator checks the plan against the ticket and hands its plan verdict to Factory Lead: approve, or reject back to the Architect once.
6. Factory Lead runs the overlap gate (`bin/overlap.sh`), which checks whether another open pull request or active ticket touches the same files. An overlap parks the ticket instead of building.
7. The Developer implements the plan on branch `factory/ENG-1`, adds tests and `changelog.d/ENG-1.md`, runs the pre-handoff checks (the repository's local lint, typecheck and test commands) and reports one line per check.
8. The QA Validator re-runs the checks and reports the exact command, result and PASS or FAIL for every acceptance criterion.
9. In the worker route, the Code Reviewer reviews the diff and reports a verdict. On APPROVED, Factory Lead opens the pull request and posts the verdict, findings and QA evidence as one review comment. On CHANGES REQUESTED, Factory Lead does not open or merge the pull request: the findings are fixed, the diff is reviewed again, and the pull request is opened only after a review approves it. In the bot route, Factory Lead opens the pull request first, then asks the Code Reviewer bot to review, and posts its verdict, findings and QA evidence as one review comment. If the bot returns CHANGES REQUESTED, the pull request exists but is not merged, and the findings go to PR Maintenance (stage `fix`) to fix, push and be reviewed again.
10. The merge. By default bot merging is off, so a person merges the pull request. If both the policy and the repository allow bot merging, the merge mode decides. In `onApproval` mode the owner adds `merge-approved` or comments `/merge`, then Factory Lead merges. In `auto` mode there is no further owner decision: Factory Lead merges once every merge rule holds, with green checks, an approved review and no conflicts. Afterwards Factory Lead sets the ticket to Done and removes the worktree and branch. See [merge mode and owner approval](docs/playbook/merge.md#merge-mode-and-owner-approval).

**Every result goes back to Factory Lead.** Each stage reports its result to Factory Lead, which starts the next stage. The other bots never pass work directly to each other.

**Only Factory Lead writes to Linear.** The other bots may read Linear with `orca linear`, and they report back to Factory Lead instead of changing a ticket.

**When something goes wrong.** A failed check or a review comment goes to PR Maintenance under the pull request lock. If the Code Reviewer returns CHANGES REQUESTED, the work is not merged: on the worker route the pull request is not opened until the findings are fixed and the diff is reviewed again, and on the bot route the existing pull request is fixed by PR Maintenance and reviewed again. A stage that fails twice gets one try from the escalation model (the stronger, spare model the policy sets under `models.escalation`); if it fails again, the ticket gets the `needs-human` label, a comment explains why and the claim is released. A held triage question gets one Architect round; after that the owner is asked. Questions only the owner can answer (money, limits, models, merge approval, security, production, priorities and choices) go straight to the owner. A stuck claim is released by the watchdog (the health sweep check) with `needs-human`.

**What can be skipped.** Only `triage` and `spec` can be skipped, through `stages.skip` in the policy or the `docs-only` label on the ticket. `architect`, `dev`, `qa`, `review` and `fix` cannot be skipped; `fix` runs only when something needs fixing. Complex Escalation and the Installer are not part of a normal ticket.

## Labels

These are the default label names. Most can be changed in `intake-policy.json` under `linear.requiredLabels`, `linear.excludedLabels`, `ideas.labels.*`, `merge.approval.ticketLabels`, `merge.approval.awaitingLabel`, `merge.approval.approvedLabel` and `watch.label`. `linear.requiredLabels` is informational only: no runtime script reads it. These names are hardcoded in scripts and must stay as they are unless those scripts are edited too:

- `agent-ready`: `prechecks/precheck-intake.sh`, `bin/idea-list.sh`, `bin/idea-split.sh`, `bin/idea-project-prepare.sh`
- `needs-human`: `bin/merge.sh`, `bin/idea-list.sh`, `bin/idea-split.sh`, `bin/idea-project-prepare.sh`, `bin/idea-project-verify.sh`, `bin/recover.sh`, `bin/watchdog.sh`, `bin/approvals.sh`, `bin/remediate.sh`
- `security`: `bin/merge.sh`
- `idea`, `spec-ready`, `approve-split`: `bin/event-guard.sh`
- `install-approved`, `install-approval-required`: `bin/install-fix.sh`

### Linear labels, on tickets

| Label | What it means | Who adds it |
| -- | -- | -- |
| `idea` | A rough idea that needs a spec | Owner, or Factory Lead when asked |
| `spec-ready` | The spec is written and waits for approval | Factory |
| `needs-revision` | The owner asks for changes to the posted spec; the factory posts a revised spec and keeps the old one | Owner |
| `approve-split` | Create the proposed tickets | Owner |
| `approve-project` | Create a Linear project with milestones and tickets instead | Owner |
| `plan-approval-required` | New ticket, not approved yet. The factory skips it | Factory. The owner removes it |
| `docs-only` | A documentation-only ticket. The factory skips `triage` and `spec` | Owner |
| `short-plan` | Opts a qualifying ticket into shorter planning. The factory uses the short Architect plan only when triage marked the ticket as a clear code change touching at most 5 code files with no data, security or workflow change | Owner |
| `normal-plan` | Always forces normal planning, even when `short-plan` is present | Owner |
| `agent-ready` | The factory may build this | Owner |
| `needs-human` | The factory stopped, or the work is for a person. Blocks start and merge | Factory or owner |
| `merge-approval-required` | Always ask the owner before merging | Owner |
| `auto-merge-ok` | May merge without asking, once every merge rule holds | Owner |
| `security` | Sensitive. Blocks start and merge | Owner |
| `aspirational` | For someday. The factory skips it | Owner |
| `install-approved` | The owner approves installing a merged fix into the live factory | Owner only, never a bot |
| `install-approval-required` | Blocks the install until the owner removes it | Owner |

`docs-only`, `short-plan` and `normal-plan` are optional and are not part of the fourteen labels `setup/doctor.sh` requires; a ticket without `docs-only` runs every stage, and a ticket without `short-plan`, or with `normal-plan`, gets normal planning.

### GitHub labels, on pull requests

| Label | What it means | Who adds it |
| -- | -- | -- |
| `awaiting-merge-approval` | Green, reviewed and waiting for the owner | Factory |
| `merge-approved` | The owner approves the merge | Owner only, never a bot |
| `factory-watch` | The factory keeps this pull request up to date with the base branch. Never allows a merge | Owner |

### Common steps

- Approve an idea: keep `spec-ready` and add `approve-split` or `approve-project`, not both.
- Release a ticket: remove `plan-approval-required` and add `agent-ready`.
- Approve a merge: add `merge-approved` to the pull request, or comment exactly `/merge`.
- Approve an install into the live factory: add `install-approved` to the install ticket and remove `install-approval-required` if it is there.

### When labels conflict

- `merge-approval-required` wins over `auto-merge-ok`.
- With both `approve-split` and `approve-project`, the factory creates nothing, adds `needs-human` and asks for one choice.
- With `needs-revision` and either `approve-split` or `approve-project`, the factory creates nothing, adds `needs-human` and asks the owner to choose one.
- A ticket with `agent-ready` and a blocking label such as `plan-approval-required` is not started.
- With `allowBotMerge` off, which is the default, the factory never merges, whatever the labels say.

## Status

| Scope | Evidence |
|---|---|
| Verified | One Linear ticket went through build, QA, code review, PR creation, owner approval by label and squash merge. GitLab's forge layer separately drove a merge request on a real, disposable GitLab project end to end: comments, labels, a real rebase from its base branch (including a conflict and its resolution), a real pipeline, a posted review and approval, and a squash merge through `cr_squash_merge`, with `main` and an unrelated merge request on that project never touched. On 14 December two projects were created through the idea lane's approve-project path, and the first ticket of one was built and merged. |
| Not yet proven | PR Maintenance on real review comments, five concurrent tickets, model failover and events from non-owners. Scorers are advisory, have no benchmarks, and run in the background after a merge only when scoring is enabled for the repository. GitLab support has not yet carried a real Linear ticket through the factory end to end (only the forge layer's own write operations were driven live, outside a ticket run). |
| Planned | Multi-repo routing. The OFS v0.1 design is documentation only: Orca does not run it and Warp Factories cannot load it. |

This is a template extracted from one working setup. Every project value is a placeholder. Nothing here is a product.

## Read this first

- **It runs on Orca with OpenCode.** The scripts call the `orca` CLI (worktrees, workers, bots, automations, Linear) and, through the forge layer, `gh` for GitHub repositories or `glab` for GitLab ones. Without Orca and OpenCode, it does nothing.
- **Unaffiliated.** This project is not affiliated with, endorsed by or supported by Orca, OpenCode, Linear, GitHub, Anthropic, Warp or any model provider. Product names are used only to say what this works with.
- **Tested on one project.** One repository, one Linear team, one macOS machine, about ten days of use, a handful of tickets. Treat it as a worked example, not a proven system.
- **Safe defaults.** The policy ships with `enabled: false`, `merge.allowBotMerge: false` and `merge.mode: onApproval`. With those, the factory can open and review a PR but never merges it. A human merges. Turning on bot merges is an explicit choice (see [Merge mode choices](docs/guide/merge.md#merge-mode-choices)).
- **No secrets, no tokens.** Nothing in this repo asks for a token. `gh` and `orca` keep their own sign-ins on your machine. `setup/init.sh` refuses any value that looks like a secret.

## What is unproven

- Any repository, language or CI setup other than the one it was built on. GitLab support (`bin/forge-gitlab.sh`) is built from the real GitLab API and `glab` 1.134.0 output and was driven end to end against a real, disposable GitLab project (comments, labels, a rebase, a real pipeline, review, approval and a squash merge), but not yet through a real Linear ticket run; see [Forge layer](docs/guide/forge.md#forge-layer). Any forge other than GitHub and GitLab is untested.
- Any operating system other than macOS. The scripts use BSD `date` and macOS paths in places.
- Multiple projects in live use (two projects are covered by stub tests), or more than a couple of tickets in parallel. The concurrency limit is configurable, but only low numbers were exercised.
- Long unattended runs. It has been supervised throughout. Machine sleep, Orca restarts and API outages were handled ad hoc (see the recovery and watchdog scripts), not tested systematically.
- The Orca event automations. The event rules (CI failed, review comment, issue created or moved) were scoped in the Orca UI, and the exact scope syntax was never verified from the CLI.
- Repos that do not use Conventional Commits or a pull request template. The stage prompts assume both and say so; edit `bin/stage.sh`, `docs/playbook/pipeline.md` and `ofs/stages/` if yours differ.
- Model quality and routing. The model list in the policy is an example. Failover paths were barely exercised, and one model was a trial.
- The scorers (`ofs/scorers/`, `bin/score-pr.sh`). They ran once on one PR, all three said "excellent", and the author thought two scores were too generous. Scores are advisory, judged by a different model family than the builder, and not benchmarked. When `scoring.enabled` is true and the repository is in `scoring.repositories`, `bin/finish.sh` starts the scorer in the background after a merge; a failing or stopped scorer is logged, reported in the next health sweep, and changes nothing else. There is no scheduled scorer sweep yet.
- Read-only rules for the judge and idea-lane workers are instructions in a prompt, not permissions anyone enforces.
- The `ofs/` folder as a portable description (see below).

## Further improvements

- [Security policy](SECURITY.md)
- [Issue templates](.github/ISSUE_TEMPLATE/)
- [Changelog](CHANGELOG.md)

## `ofs/` does not load in Warp

`ofs/` describes the factory in the [Open Factory Spec](https://github.com/warpdotdev/open-factory-spec) v0.1 format and was validated against that repo's JSON schemas. It is documentation and a portability layer. Orca runs the factory from `intake-policy.json`, the `SOUL.md` files, the playbook and the Orca automations, and nothing in Orca reads `ofs/`.

It does **not** load in Warp Factories. Warp's validator rejects `schemaVersion: "0.1"` (`FF_UNSUPPORTED_VERSION`) because its product uses `v1alpha1`, and a patched copy passed only after several changes (alias, uppercase roles, removing all `x-` extension keys, inlining stage prompts, renaming three triggers, and a supported runner shape). See `ofs/README.md`. The open spec has no implementer guide or conformance suite, so this template does not claim to be an OFS-compatible runtime.

## Layout

| Path | What it is |
|---|---|
| `docs/GUIDE.md` | Index of the operating guide topics under `docs/guide/` |
| `docs/guide/` | The operating guide topic files: layout, first-run checklist, bot setup, merge modes, idea lane, adding projects, troubleshooting, caveats, lessons |
| `docs/PLAYBOOK.md` | Index of the Factory Lead procedure topics under `docs/playbook/`. Installed as `PLAYBOOK.md` with `playbook/` |
| `docs/playbook/` | The playbook topic files: repositories and claims, pipeline, overlap gate, events, idea lane, release and holds, stage routing, merge, locks and ports, installer, health sweep, conventions, models. Installed as `playbook/` with `PLAYBOOK.md` |
| `docs/STATUS-JSON.md` | The read-only JSON contract for `bin/status.sh --json` and its eight invented example outputs |
| `docs/REPORTS-JSON.md` | The read-only JSON contract for `bin/reports.sh show --json --days 7` and `--days 30`, with five invented example outputs under `docs/reports-examples/` |
| `docs/TICKET-DETAIL-JSON.md` | The read-only JSON contract for `bin/ticket-detail.sh`, one ticket's sessions and review |
| `docs/OWNER-APPROVE-JSON.md` | The JSON contract for `bin/owner-approve.sh`, the dashboard command that records the owner's approval |
| `docs/OWNER-RELEASE-JSON.md` | The JSON contract for `bin/owner-release.sh`, the owner command that lists unreleased tickets and releases one |
| `docs/GLOSSARY.md` | The single glossary: every project term and every setting a user can change, with where to change it |
| `docs/POLICY.md` | The key-by-key reference for `intake-policy.json`: every key with its type, default, readers and validator coverage |
| `policy/intake-policy.example.json` | The policy: scope, labels, limits, models, merge rules. Installed as `intake-policy.json`. Every key is explained in [docs/POLICY.md](docs/POLICY.md) |
| `bots/<name>/SOUL.md` | Ten bot templates (Factory Lead plus eight pipeline roles and the Installer maintenance role). Copy each into its Orca bot folder |
| `bin/` | Claims, locks, worker launch, PR, merge queue, finish, watchdog, recovery, idea lane, scoring, live-fix installer |
| `prechecks/` | Cheap gates that decide whether an AI sweep wakes at all (exit 0 work, 1 nothing, 2 broken) |
| `bin/sweep.sh` and `bin/handoffs.sh` | Run scheduled sweeps by script first, write `state/sweeps/<kind>/report.md`, acknowledge reports once, and hand finished script-started workers to one session |
| `shim/` | `gh`, `glab` and `orca` wrappers that rewrite em and en dashes in posted text |
| `automations/` | The Orca automation prompts as plain text, plus a script with the create commands |
| `ofs/` | Open Factory Spec v0.1 description (see above), including three scorer rubrics |
| `setup/` | `INSTALL.md`, `init.sh`, `setup.sh`, `doctor.sh`, `report.sh` and `orca-factory.sh` |

## Quick start

1. Read `setup/INSTALL.md`.
2. Run `setup/init.sh` from the root of this clone (use `--dry-run` first). It needs six required values (`PROJECT_NAME`, `GITHUB_REPO`, `TEAM`, `CHECKOUT_PATH`, `LINEAR_WORKSPACE`, `CHECKS_RE`), as environment variables or answers in a terminal, and takes two optional values: `PROJECT_SLUG` (lowercase name used in file names, defaults to the repo name) and `FACTORY_LEAD_BOT_ID` (the Orca bot id of the Factory Lead, filled into the Architect template). See `setup/INSTALL.md` section 2. For another project in the same workspace, use `setup/init.sh add-repo --dry-run` with its six values, then repeat without `--dry-run`. See [per-repo settings and claims](docs/guide/multi-project.md#adding-another-linear-project-and-github-repo). The initial install fills in your project values and installs into `~/.orca/software-factory/` without touching your Orca bots or tokens. To refresh an existing install from this template, use `setup/init.sh upgrade --dry-run` then `setup/init.sh upgrade`; see `setup/INSTALL.md`. To pause intake, wait for running work, upgrade, run doctor and turn intake back on in one command, use `orca-factory update --dry-run` then `orca-factory update`. After the install, run `orca-factory setup --dry-run` then `orca-factory setup` for a guided checklist of the labels, bots and bot instructions (see `setup/INSTALL.md` section 2c). `orca-factory` is the single entry point for these setup commands. To file a bug report, run `orca-factory report` and read the file it writes before sharing it.
3. Create the labels, bots and automations as described in the install guide, with the master switch off.
4. Dry run every script, then drive one low-risk ticket by hand with `merge.mode` set to `onApproval`.
5. Optional: install the dashboard plugin to see factory status in Orca. `orca-factory setup` offers to install it from [pstonesudol/orca-software-factory-plugin](https://github.com/pstonesudol/orca-software-factory-plugin) and leaves approval to you in Orca.

## License

MIT, see `LICENSE`.
