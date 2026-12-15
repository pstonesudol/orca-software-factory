# Software Factory operating guide

> Paths in this guide are the installed layout under `~/.orca/software-factory/`. In this repository `policy/intake-policy.example.json` is installed as `intake-policy.json`, `docs/PLAYBOOK.md` as `PLAYBOOK.md`, `automations/` as `prompts/` and `prechecks/` at the top level; `setup/init.sh` does the copying and fills in your project values. Anything in this guide that names a bot id, ticket, repository or check is a placeholder.

A small, file-based control plane that turns Linear tickets into merged pull requests using Orca bots and OpenCode workers. A "Factory Lead" bot claims eligible tickets, runs one worker per stage (triage, architect, spec check, developer, QA, code review), opens the PR, drives CI, merges when every rule holds, and closes the ticket. Everything the factory knows lives in one policy file, one playbook, a few shell scripts and a state folder.

It ran end to end for the first time on 2026-12-01: one test ticket and then real tickets, all merged by the factory. `docs/role-usage-notes.md` covers the whole first day (six small tickets); the other figures in this guide come from different windows of the same early use.

## Layout

Install it at `~/.orca/software-factory/`:

| Path | What it is |
|---|---|
| `intake-policy.json` | Source of truth: scope, labels, limits, models, merge rules. Copy `policy/intake-policy.example.json` and fill it in. |
| `PLAYBOOK.md` | The procedure the Factory Lead follows. Every sweep and event chat reads it. |
| `bin/` | Scripts: claims, locks, worker launch, PR, merge queue, finish, watchdog, restart recovery. |
| `precheck-intake.sh`, `precheck-health.sh` | Cheap deterministic gates (from `prechecks/`) that decide whether an AI sweep needs to wake at all. |
| `state/claims/<slug>/<KEY>/state.json` | One directory per ticket. `mkdir` is the atomic claim. |
| `state/locks/` | Lock directories: `pr-<slug>-<N>` (pass `pr-<N>` to `lock.sh`), global `merge-queue` and `e2e`. |
| `logs/factory.jsonl` | One JSON line per action. |

## ofs/ folder

`ofs/` describes this factory in the Open Factory Spec v0.1 format. It is documentation and a portability layer only: Orca runs the factory from `intake-policy.json`, the `SOUL.md` files, `PLAYBOOK.md` and the Orca automations, and nothing in Orca reads `ofs/`. It does not load in Warp Factories (Warp requires `v1alpha1` and rejects `0.1`). See `ofs/README.md` for what was checked and what would have to change.

## Scoring (phase 1, manual)

`bin/score-pr.sh <PR>` scores one factory PR against the rubrics in `ofs/scorers/` (install them at `~/.orca/software-factory/scorers/`). Scores are advisory, judged by a different model family than the builder, and not yet benchmarked. The script only reads GitHub and Linear and writes `logs/scores.jsonl`. There is no scheduled scorer sweep yet.

## Prerequisites and first-run checklist

Start with the master switch off. Nothing below acts on real tickets until step 9.

1. Orca installed and signed in, with the OpenCode harness working (`opencode models` lists your ids) and `gh` signed in as the repository owner with push and PR rights.
2. Linear connected (`orca linear` works) and the Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`. GitHub labels `awaiting-merge-approval` and `merge-approved` are created on first use. See [Labels](../README.md#labels) in the README for what each label means and who adds it.
3. The repository checkout added to Orca, dependencies installed once, and its CI check names noted (set `checksRe` and `requiredCheckCount` in its repository block).
4. Copy `policy/intake-policy.example.json` to `~/.orca/software-factory/intake-policy.json`, fill the placeholders, keep `"enabled": false`, `merge.allowBotMerge` false and `merge.mode` onApproval for now. Copy `bin/`, `shim/`, `prechecks/` and `PLAYBOOK.md` into `~/.orca/software-factory/`, make the scripts executable.
5. Create the nine bots (see Bot setup below), copy each `bots/<name>/SOUL.md` into its bot folder and fill the placeholders.
6. Set each bot's model in the Orca UI to the exact id in the table below.
7. Create the automations from `prompts/` (see `prompts/create-automations.sh`).
8. Create a throwaway ticket whose title starts with `[FACTORY E2E TEST]`, unassigned, with `agent-ready`. List the prefix in `linear.excludedTitlePrefixes` so intake never claims it. Dry run every script with `--dry` (`watchdog.sh`, `recover.sh`, `approvals.sh`), run the prechecks and read their exit codes.
9. Put the ticket in `linear.onlyIssues`, set `enabled` to true, claim it by hand, and drive one full ticket with `merge.mode` onApproval while you watch. Fix the playbook, not the ticket, when something stops it. Then clear `onlyIssues`, and only after that consider `auto`.

## Bot setup (one time, manual)

Bots are created in Orca (one per role, harness `opencode`). A bot's model is a UI setting stored by Orca; there is no CLI to change it. Set these exact ids:

| Bot | Model setting (exact id) | Notes |
|---|---|---|
| Factory Lead | `<provider>/<model-id>` | orchestrator; its address is `bot:<id>`, use the id not the name |
| Architect | `<provider>/<model-id>` | the planning role; a stronger model is worth it here |
| Spec Validator | `<provider>/<model-id>` | independent check of the plan; a different model from the Architect is better |
| Developer | `<provider>/<model-id>` | a cheaper model is enough for small tickets |
| QA Validator | `<provider>/<model-id>` | |
| PR Maintenance | `<provider>/<model-id>` | |
| Code Reviewer | `<provider>/<model-id>` | independent from the Developer: use a different model family. It may report itself without the provider prefix; the script treats that as the same model |
| Lightweight Triage | `<provider>/<model-id>` | cheap and fast |
| Complex Escalation | `<provider>/<model-id>` | used sparingly; see the Escalation permission below |

Pitfalls found in practice:

- **Aliases drift.** Provider aliases such as `latest` or a bare family name point at the newest model of a family. A bot set to an alias can report a newer model id than the one on your approved list, and the review is then refused. Always pick the full id, never the alias.
- **The prefix is invisible to the bot.** A bot can only report `<model-name>`, not `<provider>/<model-name>`. Compare the part after the provider prefix, and read the real setting from Orca if you need proof.
- **Duplicate entries.** The model list often shows the same model twice (an alias and a full id for the same model). Only the ids in your policy are approved. Never use a metered or unapproved provider.
- **Two bots with one name.** An old setup can leave two folders named Factory Lead in `~/.orca/bots`. Address bots by id (`orca bot list`), and delete the stale one.
- **Read-only SOUL rule.** Template SOUL.md files say "change nothing until my owner says so". A bot with that rule asks you for approval even when Factory Lead says you approved, and then waits. Approve in the bot's chat, or write the permission into its SOUL.md.
- **Models used by stage workers** come from `models.<role>` in the policy, not from the bot settings. Keep the two lists the same.

Templates for every bot SOUL.md are in `bots/`. Fill `<Project Name>`, `<TEAM>` and `<github-owner>/<repo>`.

## Escalation bot permission

The Complex Escalation bot has one narrow permission, in its own `SOUL.md` (`~/.orca/bots/complex-escalation/SOUL.md`, template in `bots/complex-escalation/SOUL.md`, section "Factory handoffs"). When a handoff comes from Factory Lead for a factory PR (branch `factory/<TICKET>` in the repository, with an active claim) it may fix, commit and push to that branch without asking again. It never merges, never pushes to main, never touches a PR or branch outside an active claim, never changes policy or branch protection, and hands off with `RESULT: NEEDS HUMAN` when the fix is unclear or beyond the ticket. Every other rule in the file stays. Remove the section to take the permission away.

## Merge mode choices

| Choice | Policy | What the bots do |
|---|---|---|
| auto | `merge.mode` auto, `allowBotMerge` true | Squash merge once every `merge.requires` condition holds (CI green, review comment APPROVED for the latest head, no unresolved threads, no conflicts, no `needs-human` or `security` label). |
| onApproval | `merge.mode` onApproval, `allowBotMerge` true | Stop at a green, reviewed PR (claim stage `awaiting-approval`). Merge only after the owner adds the PR label `merge-approved` or comments exactly `/merge`. Approval survives base-only updates while the PR's own change keeps the same patch id, changed files, hunk count and order, and section context, and the base-window check confirms the base's own commits explain any hunk line shifts; with no base movement the exact hunk line numbers must also match, and a hunk moved in a file the base did not touch voids the approval. Per ticket, the Linear label `merge-approval-required` forces this and `auto-merge-ok` forces auto. |
| bots never merge | `allowBotMerge` false | The bots open and maintain the PR and report it ready. A human merges. This is the default and needs no carve-out. |

If your global agent instructions say agents must never merge, add a narrow carve-out for the first two choices. Wording used here:

> Exception (approved by the owner on <date>): Software Factory. Bots run from ~/.orca/bots may merge a pull request in <github-owner>/<repo> only when ~/.orca/software-factory/intake-policy.json has merge.allowBotMerge true, the policy's enabled flag is true, and every condition in merge.requires holds. Squash merges only. When the policy sets merge.mode to onApproval, or the ticket carries the Linear label merge-approval-required (and not auto-merge-ok), a bot may merge only after the owner approves by adding the PR label merge-approved or by commenting exactly /merge on the PR. Auto-merge and bypassing branch protections remain forbidden. This exception applies to nothing else.

## Git host adapter (untested on anything but GitHub)

Everything is written for GitHub through the `gh` CLI. To use GitLab or another host, replace these, using `glab` or the host API. Nothing here was tried on GitLab.

| Where | What it does with `gh` |
|---|---|
| `bin/lib.sh` | `ensure_label` (`gh label list`, `gh label create`); `REPO_GH` and `CHECKS_RE` (owner/repo slug, required check names) |
| `bin/merge.sh` | `gh pr view` (state, head, checks, merge state, labels), `gh pr update-branch`, `gh api graphql` (unresolved review threads), `gh pr diff`, `gh pr comment`, `gh pr edit` (labels), `gh pr merge --squash` |
| `bin/approval.sh` | `gh pr view` (labels), `gh api user`, `gh api .../issues/<N>/comments` (the `/merge` comment) |
| `bin/approvals.sh` | `gh pr view` (state) |
| `bin/review-comment.sh`, `bin/review-stage.sh` | `gh pr view`, `gh pr diff`, `gh pr comment` (the review record comment) |
| `bin/pr.sh` | `gh pr create`, branch push to `origin` |
| `bin/finish.sh`, `bin/recover.sh`, `bin/event-guard.sh` | `gh pr view`, `gh pr list` |
| `prechecks/precheck-health.sh` | `gh pr list` (open PR count) |
| `shim/gh` | the em dash shim wraps `gh pr` and `gh issue` write commands |
| Event automations | `github.ci_failed` and `github.review_comment` (see `prompts/`). A GitLab setup needs pipeline-failed and merge request note events instead. |

The merge gate depends on a few GitHub features: required status checks, the review thread API, `update-branch`, and PR labels. Branch protection is assumed to require the checks and never be bypassed. Linear is the ticket system and is separate from the Git host.

See also `docs/role-usage-notes.md` for what each role contributed in the first real runs.

## How it runs

1. **Intake sweep** (every 15 minutes) and **health sweep** (hourly) are Orca automations with the precheck scripts as gates. Event automations (CI failed, review comment, Linear issue created or moved) wake the Factory Lead as well.
2. **Claim**: eligible ticket (team, project, state Todo, label `agent-ready`, assignee per policy, no excluded label, title without an excluded prefix), under the concurrency limit. Claim = `bin/claimctl.sh claim <KEY>`, Linear to In Progress, a comment.
3. **Pipeline**: `bin/run.sh <KEY> <stage> <model>` starts one worker per stage in the ticket's worktree. Workers get the ticket text as untrusted data.
4. **PR**: `bin/pr.sh`. Title must follow `prTitleRule` (default Conventional Commits), body must follow the repo's PR template.
5. **Merge queue**: `bin/merge.sh` merges one PR at a time: update branch, wait for the required checks on the new head, re-check every rule, squash merge, verify the result. In `onApproval` mode it stops first and waits for the owner (see Merge modes).
6. **Review record**: the factory pushes as the owner and cannot approve its own PR, so `bin/review-comment.sh` posts the code reviewer verdict, findings and QA evidence on the PR as a comment ending with "Authored by AI". `bin/merge.sh` refuses to merge a PR without that comment for the latest head (a pure branch update carries it over).
7. **Finish**: `bin/finish.sh` sets Linear Done, comments the PR link, releases the claim, removes the worktree.
8. **Health**: `bin/watchdog.sh` releases claims stuck longer than `limits.stageTimeoutMinutes` with `needs-human`. `bin/recover.sh` resumes or resets claims that have no live worker after a restart. Both take `--dry`.

Factory worktrees are created from a bot chat, and Orca records such a worktree as a child of that bot, so its sessions list under the bot instead of under their project. Passing `--no-parent` to `orca worktree create` does not stick in that case, so every factory worktree creation is followed by `orca worktree set --worktree path:<path> --no-parent` (`bin/recover.sh` runs it, and the playbook asks the lead to run it after the manual create). Starting a stage worker with `--worktree path:<path>` only reuses the worktree and does not move it back under a bot.

## Stage routing: code review by worker or by bot

`stageRouting.codeReviewer` is `worker` (default) or `bot`. In bot mode `bin/review-stage.sh` messages the Code Reviewer bot, which replies with a verdict, the head it reviewed and the model it ran on; Factory Lead rejects a reply for another head, without a verdict, or from a model outside `models.code-reviewer`, and otherwise posts the PR comment itself. No reply within 10 minutes falls back to the worker route. The bot cannot see its provider prefix, so a reply model id matches a policy id exactly or on the part after the provider prefix (`<model-name>` for `<provider>/<model-name>`); the canonical policy id is recorded. Any other model is rejected and the worker route runs. Pilot it with the owner watching before relying on it.

## Turning off triage and spec validation

Two stages can be skipped per project: `triage` and `spec`. Triage judges whether a ticket is small, clear and in scope. The spec validator checks that the plan covers every acceptance criterion without exceeding scope. Every other stage is protected and can never be skipped.

Skipping is sensible for small tickets the owner wrote or checked. Do not skip when the scope is unknown, for medium or large work, or for data or migration work. A project with mixed ticket sizes should leave both stages on.

Set the effective list in `intake-policy.json`: `stages.skip` applies to every project, and `repositories.<project>.stages.skip` overrides it for one project. Only `triage` and `spec` are allowed; `setup/validate-policy.sh` refuses any other name and the factory drops it. Run `setup/doctor.sh` to confirm the effective on or off state for each project; it prints one `stages: triage ..., spec ...` line per project.

## Model roster

`models.<role>` in the policy is an ordered list per role: first choice, then the failover used on failure, rate limit or timeout. Only ids from providers you allow in the policy are used; check every id against `opencode models` after any change. `ideas.models.design` follows the Architect list and `ideas.models.criteria` the Spec Validator list. A trial model can be marked in `modelNotes` with how it will be judged. The bots' own model settings (Orca UI) are separate from this list and should match it.

## Event chats and text rules

Event automations (CI failed, review comment, Linear issue created or moved) start with `bin/event-guard.sh`. It reports BUSY and the chat exits silently when the PR has an active `pr-<N>` lock, the ticket has an active claim (implementation, idea lane or test), the ticket belongs to the idea lane or has an excluded title prefix, or the PR is not on a `factory/<KEY>` branch. Only a FREE result lets the chat act, and then it takes the PR lock first. `gh` and `orca` run through the shims in `shim/` (put first on PATH by `bin/lib.sh`), which rewrite em dashes and en dashes to plain hyphens in comments, PR and ticket text and bot messages; `review-comment.sh` also refuses to post a body that still contains one.

Bots that follow a "change nothing until my owner says so" rule will stop and ask the owner for approval even when Factory Lead says the owner approved. Approve inside the bot's own chat, or give the bot the permission in its SOUL.md, before relying on a bot handoff that writes to a repo.

## Releasing tickets, ops-only tickets and Linear access

- **Release rule.** A child ticket from the idea lane is built only after the owner makes TWO changes: remove `plan-approval-required` (the plan approval) AND add `agent-ready`. With `plan-approval-required` still on, intake never claims it, even with `agent-ready` present.
- **Ops-only tickets.** If a ticket in the split is not a code change (a console or infrastructure setting, a permission, an owner action), start its description with `[ops only]` in the split checklist. `bin/idea-split.sh` then also labels it `needs-human`, so no triage run is wasted on it. A ticket that triage finds is not a code change gets `needs-human`, a comment, and returns to the pickup state; remove `agent-ready` from it so it is not reclaimed.
- **Linear access.** Every bot may read Linear with `orca linear`. Only Factory Lead writes to Linear (status, labels, comments, assignee, issues). Other bots report to Factory Lead by reply or handoff. Each bot's `SOUL.md` template in `bots/` carries this rule.
- **Precheck exit codes.** 0 means work exists, 1 means nothing to do, 2 means the precheck itself is broken (message on stderr). Never read 2 as "no work".
- **Why sweeps once skipped a ready ticket.** The automation runner has a minimal PATH. The intake precheck could not find `orca`, the error was hidden, and the precheck exited 1 as if no work existed, so three sweeps in a row skipped an eligible ticket. The prechecks now set their own PATH and exit 2 with a message when `jq`, `orca` or Linear fail.

## Idea lane

Rough ideas get a spec and a proposed split before anyone builds them. An idea ticket has the Linear label `idea`, sits in the team and project, is assigned to the owner and has no `agent-ready`. It never enters implementation intake (`idea` and `spec-ready` are in `linear.excludedLabels`). The owner can also brainstorm with the Architect bot in chat and say "file this idea"; the bot asks Factory Lead by bot message to create the ticket (`bin/idea-create.sh`).

The idea sweep (every 30 minutes, gated by `precheck-ideas.sh`, enabled by `ideas.enabled`) claims an idea, runs read only design and criteria workers, posts a spec, a split checklist and a checked project plan, then swaps `idea` for `spec-ready`. It uses no implementation slot and writes no code. Create `approve-project` alongside the other team labels. Choose one:

- `approve-split`: create the checklist as sub-issues in the current project.
- `approve-project`: create a Linear project with 2 to 5 milestones and groomed tickets. Factory Lead verifies placement, labels and blockers and registers the project for the idea's repository. `bin/projects.sh` lists eligible names. Exclusions still win. Both approval labels together trigger `needs-human`.

For project mode, connect Linear MCP to Factory Lead and authorize it in the owner's workspace. It acts as the owner. The connector can set projects to Canceled but cannot archive or delete them. Keep `state/ideas/` and `state/projects.json` across upgrades so retries reuse ids. Without the connector the lead flags the idea for help and creates nothing.

To release either kind of ticket, remove `plan-approval-required` and add `agent-ready`. Manual tasks also carry `needs-human`. Intake logs and skips tickets until all incoming blockers are Done or Canceled.

## Merge modes and owner approval

`merge.mode` in the policy is `auto` (merge as soon as every `merge.requires` condition holds) or `onApproval`. A Linear label per ticket overrides it: `merge-approval-required` forces `onApproval`, `auto-merge-ok` forces `auto` (if both are present, `onApproval` wins; if the labels cannot be read, `onApproval`). Create both labels in the team, and the two PR labels below in the GitHub repo, before using the mode.

In `onApproval` mode the bot does everything up to a green, reviewed, conflict-free PR, then stops. It adds the PR label `awaiting-merge-approval`, comments on the PR and the Linear issue, and leaves the claim in stage `awaiting-approval` (no watchdog timeout; it holds a concurrency slot). Bots push as the owner, so a GitHub "Approve" cannot be used. The owner approves by adding the PR label `merge-approved` or by commenting exactly `/merge` on the PR. `bin/approvals.sh`, run at the start of every sweep, detects the signal, re-verifies every condition on the latest head, updates the branch, re-tests, squash merges, marks Linear Done and releases the claim. Approvals are carried over only when the diff changed because the base branch moved underneath the PR and the base branch's own history confirms it: the PR's own change (merge-base..head) must keep the same patch id (`git patch-id --verbatim`), the same changed files, hunk count and order, and section context, and the base-window check must pass. That check reads each head's merge-base against the current base branch; if both merge-bases are the same commit, the exact unnormalized hunk headers (line numbers included) must also match, and if they differ, every file whose raw hunk line ranges moved must appear in the base branch's own changed-file list between the two merge-bases, so a hunk moved in a file the base did not touch voids the approval. When all checks pass, the review approval is carried over, the owner's approval is kept, and the PR merges. If the PR's own change differs, or the patch id or structural shape is missing or cannot be computed, or the base-window check fails, the approval is void and the owner is asked again. If a merge-base or the base's changed-file list cannot be fetched after retries, `merge.sh` exits 6 and keeps the approval for the next sweep instead of voiding it or merging. The one exception: if the diff of the owner-approved head itself can never be read (force-push or rebase made it unreachable), that is not transient, so it voids the approval instead of retrying forever. Bots never add `merge-approved` and never post a comment that is only `/merge`.

## Claude pull request review

`.github/workflows/claude-review.yml` gives every pull request one automatic, read-only Claude review under the check name `Claude review`. It runs on `pull_request` only (never `pull_request_target`), skips drafts, forks and bot authors, and may only read code and post review comments: it cannot edit, commit, push, merge or close a pull request. It is off by default, and with the gate unset the job is skipped, so no check fails.

Set it up in the repository:

1. Give the Claude GitHub app access to the repository.
2. Run `claude setup-token` and save the result as the repository secret `CLAUDE_CODE_OAUTH_TOKEN`.
3. Set the repository variable `CLAUDE_REVIEW_ENABLED` to `true`. Any other value, or leaving it unset, keeps the job skipped.

Open review comments stop the factory from merging: `bin/merge.sh` requires no unresolved review threads on the latest head, so a Claude finding must be answered or fixed and the review run again before the pull request can merge.

To make the review a required check, first turn it on and prove it with a small test pull request. Then, in the running policy for this repository, set `checksRe` to `^(tests|Claude review)$` and `requiredCheckCount` to `2`. Never make it required before it has run successfully at least once, or every pull request blocks.

## Shared versus per project

| Shared by every project | Per project |
|---|---|
| `PLAYBOOK.md`, `bin/` scripts, the lock and claim mechanics, the log | the `linear` block (team, project, labels, assignee) and the `repositories` entry |
| Model roster and fallbacks, `forbiddenProviders` | repo checkout path, GitHub repo, base branch |
| Merge rule shape (`merge.requires`, squash only) | which local checks the architect puts in the plan, the repo's PR template and title rules |
| Limits (concurrency, remediation attempts, stage timeout) | optional lower limits, `excludedProjects`, the `onlyIssues` test allowlist |

## Adding another Linear project and GitHub repo

1. **Policy**: run `setup/init.sh add-repo --dry-run` with the new values, then repeat without `--dry-run` (see [INIT](INIT.md)). Keep `enabled` false while testing. Give each project a unique, stable `PROJECT_SLUG` for its claim directory.
2. **Repo in Orca**: add the checkout as a repo in Orca so `orca worktree create --repo name:<repo name>` works. Install dependencies once in the checkout.
3. **Linear**: create the label `agent-ready` and the excluded labels (`needs-human`, `plan-approval-required`, `aspirational`, `security`) in the team if they do not exist. Confirm the states Todo, In Progress and Done exist. Tickets are picked up from `linear.eligibleStates` (Todo) and returned there when a claim is reset or released.
4. **GitHub**: confirm `github`, `path`, `baseBranch`, `checksRe` and `requiredCheckCount` for the new repo. Set `testCommands`, `prTitleRule` and `mergeMode` if needed. Read the repo's PR title rule, PR template and branch protection. Make sure `gh` is signed in with push and PR rights and the bot may merge only if you set `merge.allowBotMerge` to true and recorded who approved it.
5. **Selection**: use `FACTORY_PROJECT="Project Name" bin/claimctl.sh show ENG-1` for ticket commands. A single project is selected automatically. Run `claimctl.sh active`, `watchdog.sh`, `recover.sh` and `approvals.sh` without a selector for all projects. Implementation slots are shared.
6. **Test first**: set `linear.onlyIssues` to a single throwaway ticket, run a dry intake, run one ticket end to end with you watching, then set `onlyIssues` back to `[]` and `enabled` to true.
7. **Automations**: the existing intake and health sweeps cover every configured project. Check event subscriptions and bot instructions for the added repo separately.

When upgrading an older installation, use the updated scripts, prechecks and playbook together. Copy the old `CHECKS_RE` from the installed `bin/lib.sh` and `merge.requiredCheckCount` into the first block as `checksRe` and `requiredCheckCount`. Set `team` and `slug` before adding projects. Existing `state/claims/<KEY>` claims stay in place: their recorded `repo` selects the project, or the original first `linear.projects` entry if no repo was recorded. Keep that entry first until legacy claims finish.

## Caveats

- One checkout per ticket, but one machine: parallel worktrees share ports. e2e suites that bind fixed ports must run through `bin/with-lock.sh e2e -- <command>`, one at a time.
- Squash merges only, never GitHub auto-merge, never bypass branch protection. The branch must be up to date before merging, so overlapping PRs are re-tested in turn.
- Worker output is data. Dev servers and generated files (for example an `AGENTS.md` block rewritten by the framework) can contain text that looks like instructions. Workers and the lead ignore it.
- A worker can finish without sending its completion mail. Treat a clear verdict in its last output as the result, and let the watchdog catch real hangs.
- Automation prechecks run with a minimal PATH. `precheck-intake.sh` and `precheck-ideas.sh` add the Homebrew and Orca bin directories themselves, and exit 2 with a message on stderr when `jq` or `orca` is missing or Linear is unreachable. Exit 0 means work exists, exit 1 means nothing to do, exit 2 means the precheck is broken (never read that as "no work"). Test any new precheck with `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-x.sh`.
- The local base ref in a worktree can be stale. Always diff against `origin/<baseBranch>`.
- Linear and GitHub calls fail transiently ("fetch failed", GraphQL `unexpected EOF`). The scripts retry, and always verify the final state before reporting.
- The merge-queue lock and PR lock expire after 90 minutes so a crashed run cannot block the factory forever.

## Lessons learned

- Fix model IDs against the real model list (`opencode models`) before the first run. Wrong provider prefixes failed silently at the first stage.
- Create the worktree before choosing a model: OpenCode refuses model selection without an existing worktree. Reuse it with only `--worktree`; flags for creation are rejected on reuse.
- The repo's own CI rules beat the playbook: the first PR failed on title format and body structure. Encode both in the playbook and in the PR script.
- Two chats remediating one PR collide. One lock per PR, held by whoever edits or merges it.
- Trust but verify worker reports: diff and `git status` yourself. One worker reported extra files only because it diffed against a stale `main`.
- Check the diff for what a fix added, not only what it removed. A review follow-up showed that the PR itself introduced a low-contrast focus outline.
- Cheap prechecks keep the AI sweeps from waking when there is nothing to do: they check enabled, free slots, eligible tickets with the right assignee, and active claims.
- Keep a dry-run mode and a single-ticket allowlist (`onlyIssues`) for every new behavior.

Authored by AI

<!-- Claude review trial: safe to close without merging. -->
