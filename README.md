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

See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/GUIDE.md](docs/GUIDE.md) for the labels, bots and automations.

- macOS, the only platform tested.
- Orca installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open pull requests on your repo (`gh auth login`, then `gh auth status`).
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for (`opencode models`).
- A Linear API key connected to Orca: save the key to a temporary file, run `orca linear connect < keyfile`, then delete the file. Orca stores the key; the factory scripts never read it.
- Linear connected to Orca, with a team and project, and workflow states named Todo, In Progress and Done in your team.
- A local clone of your repo, added to Orca as a repo, with dependencies installed once.
- CI on your repo with named checks, and ideally branch protection requiring them.
- The Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`. The GitHub pull request labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use.
- Ten Orca bots created with the OpenCode harness (Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation, Installer), each with a model set in the Orca UI to the exact id from the table in [docs/GUIDE.md](docs/GUIDE.md).
- The Orca automations created (four scheduled sweeps and four event automations), as described in [docs/GUIDE.md](docs/GUIDE.md).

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

**New here? Start with [setup/INSTALL.md](setup/INSTALL.md). [docs/INIT.md](docs/INIT.md) is a secondary walkthrough for your own repo and Linear team that points back to it.**

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/connections.dark.svg">
  <img alt="A Linear ticket reaches the Orca bots, which start a worker in a separate worktree per ticket. The work becomes a GitHub pull request that the owner approves." src="docs/assets/connections.light.svg" width="420">
</picture>

[Static view: how the parts connect](docs/assets/connections.still.svg)

Rebuild it with `bash docs/assets/build-connections.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0). It regenerates the three SVGs from docs/assets/src/connections.ofk.

Rebuild the hero banner with `bash docs/assets/build-hero.sh` (Node). It copies and checks the light and dark SVGs from docs/assets/src/hero.light.svg and hero.dark.svg.

The template targets **macOS**, with a forge layer for **GitHub and GitLab** (`bin/forge.sh`; set `"forge": "gitlab"` per repository, GitHub stays the default). The GitLab side is unit-tested on stubs and was also driven end to end against a real, disposable GitLab project, through a real pipeline and a real squash merge; see Status below. Keep Orca desktop open and the Mac awake. The factory and bot merges are both off by default. The preview shows an enabled factory with bot merges explicitly allowed in `onApproval` mode.

- **Before work starts:** `plan-approval-required` blocks intake. In the optional idea lane, choose `approve-split` for child tickets or `approve-project` for a new project with milestones and tickets. Neither starts implementation. `needs-human` blocks intake and merge.
- **Before merge:** The factory checks for an approved review comment on the latest PR head. A branch update can carry the review forward if the diff is unchanged.
- **At the owner gate:** Add `merge-approved` or comment exactly `/merge` on the waiting PR. If the diff differs from the one recorded when the PR entered the queue, the final check voids approval and asks again.

## Labels

These are the default label names. Most can be changed in `intake-policy.json` under `linear.requiredLabels`, `linear.excludedLabels`, `ideas.labels.*`, `merge.approval.ticketLabels`, `merge.approval.awaitingLabel`, `merge.approval.approvedLabel` and `watch.label`. `linear.requiredLabels` is informational only: no runtime script reads it. These names are hardcoded in scripts and must stay as they are unless those scripts are edited too:

- `agent-ready`: `prechecks/precheck-intake.sh`, `bin/idea-list.sh`, `bin/idea-split.sh`, `bin/idea-project-prepare.sh`
- `needs-human`: `bin/merge.sh`, `bin/idea-list.sh`, `bin/idea-split.sh`, `bin/idea-project-prepare.sh`, `bin/idea-project-verify.sh`, `bin/recover.sh`, `bin/watchdog.sh`, `bin/approvals.sh`
- `security`: `bin/merge.sh`
- `idea`, `spec-ready`, `approve-split`: `bin/event-guard.sh`
- `install-approved`, `install-approval-required`: `bin/install-fix.sh`

### Linear labels, on tickets

| Label | What it means | Who adds it |
| -- | -- | -- |
| `idea` | A rough idea that needs a spec | Owner, or Factory Lead when asked |
| `spec-ready` | The spec is written and waits for approval | Factory |
| `approve-split` | Create the proposed tickets | Owner |
| `approve-project` | Create a Linear project with milestones and tickets instead | Owner |
| `plan-approval-required` | New ticket, not approved yet. The factory skips it | Factory. The owner removes it |
| `docs-only` | A documentation-only ticket. The factory skips `triage` and `spec` | Owner |
| `agent-ready` | The factory may build this | Owner |
| `needs-human` | The factory stopped, or the work is for a person. Blocks start and merge | Factory or owner |
| `merge-approval-required` | Always ask the owner before merging | Owner |
| `auto-merge-ok` | May merge without asking, once every merge rule holds | Owner |
| `security` | Sensitive. Blocks start and merge | Owner |
| `aspirational` | For someday. The factory skips it | Owner |
| `install-approved` | The owner approves installing a merged fix into the live factory | Owner only, never a bot |
| `install-approval-required` | Blocks the install until the owner removes it | Owner |

`docs-only` is optional and is not part of the thirteen labels `setup/doctor.sh` requires; a ticket without it runs every stage.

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
- **Safe defaults.** The policy ships with `enabled: false`, `merge.allowBotMerge: false` and `merge.mode: onApproval`. With those, the factory can open and review a PR but never merges it. A human merges. Turning on bot merges is an explicit choice (see `docs/GUIDE.md`, "Merge mode choices").
- **No secrets, no tokens.** Nothing in this repo asks for a token. `gh` and `orca` keep their own sign-ins on your machine. `setup/init.sh` refuses any value that looks like a secret.

## What is unproven

- Any repository, language or CI setup other than the one it was built on. GitLab support (`bin/forge-gitlab.sh`) is built from the real GitLab API and `glab` 1.134.0 output and was driven end to end against a real, disposable GitLab project (comments, labels, a rebase, a real pipeline, review, approval and a squash merge), but not yet through a real Linear ticket run; see `docs/GUIDE.md`, "Forge layer". Any forge other than GitHub and GitLab is untested.
- Any operating system other than macOS. The scripts use BSD `date` and macOS paths in places.
- Multiple projects in live use (two projects are covered by stub tests), or more than a couple of tickets in parallel. The concurrency limit is configurable, but only low numbers were exercised.
- Long unattended runs. It has been supervised throughout. Machine sleep, Orca restarts and API outages were handled ad hoc (see the recovery and watchdog scripts), not tested systematically.
- The Orca event automations. The event rules (CI failed, review comment, issue created or moved) were scoped in the Orca UI, and the exact scope syntax was never verified from the CLI.
- Repos that do not use Conventional Commits or a pull request template. The stage prompts assume both and say so; edit `bin/stage.sh`, `docs/PLAYBOOK.md` and `ofs/stages/` if yours differ.
- Model quality and routing. The model list in the policy is an example. Failover paths were barely exercised, and one model was a trial.
- The scorers (`ofs/scorers/`, `bin/score-pr.sh`). They ran once on one PR, all three said "excellent", and the author thought two scores were too generous. Scores are advisory, judged by a different model family than the builder, and not benchmarked. When `scoring.enabled` is true and the repository is in `scoring.repositories`, `bin/finish.sh` starts the scorer in the background after a merge; a failing or stopped scorer is logged and changes nothing else. There is no scheduled scorer sweep yet.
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
| `docs/GUIDE.md` | The full operating guide: layout, first-run checklist, bot setup, merge modes, idea lane, adding projects, caveats, lessons |
| `docs/PLAYBOOK.md` | The procedure the Factory Lead follows. Installed as `PLAYBOOK.md` |
| `docs/STATUS-JSON.md` | The read-only JSON contract for the future `bin/status.sh --json` command and its eight invented example outputs |
| `policy/intake-policy.example.json` | The policy: scope, labels, limits, models, merge rules. Installed as `intake-policy.json` |
| `bots/<name>/SOUL.md` | Ten bot templates (Factory Lead plus eight pipeline roles and the Installer maintenance role). Copy each into its Orca bot folder |
| `bin/` | Claims, locks, worker launch, PR, merge queue, finish, watchdog, recovery, idea lane, scoring, live-fix installer |
| `prechecks/` | Cheap gates that decide whether an AI sweep wakes at all (exit 0 work, 1 nothing, 2 broken) |
| `shim/` | `gh`, `glab` and `orca` wrappers that rewrite em and en dashes in posted text |
| `automations/` | The Orca automation prompts as plain text, plus a script with the create commands |
| `ofs/` | Open Factory Spec v0.1 description (see above), including three scorer rubrics |
| `setup/` | `INSTALL.md` and `init.sh` |

## Quick start

1. Read `setup/INSTALL.md`.
2. Run `setup/init.sh` from the root of this clone (use `--dry-run` first). It needs six required values (`PROJECT_NAME`, `GITHUB_REPO`, `TEAM`, `CHECKOUT_PATH`, `LINEAR_WORKSPACE`, `CHECKS_RE`), as environment variables or answers in a terminal, and takes two optional values: `PROJECT_SLUG` (lowercase name used in file names, defaults to the repo name) and `FACTORY_LEAD_BOT_ID` (the Orca bot id of the Factory Lead, filled into the Architect template). See `setup/INSTALL.md` section 2. For another project in the same workspace, use `setup/init.sh add-repo --dry-run` with its six values, then repeat without `--dry-run`. See [per-repo settings and claims](docs/GUIDE.md#adding-another-linear-project-and-github-repo). The initial install fills in your project values and installs into `~/.orca/software-factory/` without touching your Orca bots or tokens. To refresh an existing install from this template, use `setup/init.sh upgrade --dry-run` then `setup/init.sh upgrade`; see `setup/INSTALL.md`.
3. Create the labels, bots and automations as described in the install guide, with the master switch off.
4. Dry run every script, then drive one low-risk ticket by hand with `merge.mode` set to `onApproval`.

## License

MIT, see `LICENSE`.
