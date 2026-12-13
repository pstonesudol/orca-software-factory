# Setting up the factory for your own repo

This takes you from nothing to one reviewed pull request, with the factory switched off until you decide otherwise. It works for one GitHub repo and one Linear team. This repo never holds a token or asks you to paste one into a policy or script.

Placeholders used below, replace each with your own value: `<your-repo>` (owner/name on GitHub), `<your-team>` (Linear team key such as ENG), `<your-project>` (the Linear project name, spelled exactly as in Linear), `<your-checkout>` (absolute path of your local clone), `<workspace-slug>` (the slug in your Linear URL).

## 1. Prerequisites

- macOS. Nothing else was tested.
- [Orca](https://github.com/stablyai/orca) installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open PRs on `<your-repo>`: run `gh auth login` yourself, then `gh auth status`.
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for. Check with `opencode models`: you will paste exact ids from that list into the policy. Provider keys belong in OpenCode's own configuration, never in this repo.
- A Linear API key: create a personal key in Linear, save it to a temporary file, run `orca linear connect < keyfile`, then delete the file. Orca stores the key; the factory scripts never read it. Check with `orca linear list-issues --team <your-team> --limit 1`.
- Linear workflow states named Todo, In Progress and Done in your team (the policy's `eligibleStates` and `claimState` use them).
- A local clone of `<your-repo>` at `<your-checkout>`, added to Orca as a repo, dependencies installed once.
- CI on `<your-repo>` with named checks, and ideally branch protection requiring them.

## 2. Install

Run a dry run first. It prints the plan and writes nothing. It must be run from the root of this clone.

```bash
PROJECT_NAME="<your-project>" GITHUB_REPO=<your-repo> TEAM=<your-team> \
CHECKOUT_PATH=<your-checkout> LINEAR_WORKSPACE=<workspace-slug> \
CHECKS_RE='^(build|test)' setup/init.sh --dry-run
```

`PROJECT_NAME` must equal your Linear project name exactly: it is used to filter tickets, and a different spelling makes every sweep find nothing. `CHECKS_RE` is required: a regex of the CI check names the merge queue waits for (list them with `gh pr checks <a recent PR number>`). Every matching check must pass, so do not match optional checks. Then run the same command without `--dry-run`. It installs into `~/.orca/software-factory/`, leaves the master switch off, refuses values that look like tokens, and never touches your Orca bots. It will not overwrite an existing install (use `--force`, old files go to `backups/`).

## 3. Fill in the policy

Edit `~/.orca/software-factory/intake-policy.json`, using `policy/intake-policy.example.json` as the guide:

- `linear.teams`, `linear.projects`: your team key and project name. `linear.workspace` is informational only; no script reads it.
- Labels: create these in your Linear team first: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `merge-approval-required`, `auto-merge-ok`. They are spread over `linear.requiredLabels`, `linear.excludedLabels`, `ideas.labels` and `merge.approval.ticketLabels`; keep the example names unless you rename them everywhere. The GitHub PR labels `awaiting-merge-approval` and `merge-approved` are created on first use.
- `repositories`: the project maps to `path` (`<your-checkout>`), `github` (`<your-repo>`) and `baseBranch`.
- `merge.mode`: keep `onApproval` and `merge.allowBotMerge` false. Bots then open and review the PR and you merge it. Set `merge.requiredCheckCount` to how many matching checks exist.
- `limits.maxConcurrentImplementations`: start at 1.
- `models.<role>` and `ideas.models`: exact ids from `opencode models`, first choice then failover. `scoring` is only for `bin/score-pr.sh`.
- Replace or delete every remaining `<...>` placeholder: `approvedByUser` (it appears twice: at the top and under `merge`), `linear.excludedProjects`, `linear.excludedTitlePrefixes` (a prefix such as `[TEST]` that marks throwaway tickets) and `forbiddenProviders`. The `scoring` block is optional and only needed for `bin/score-pr.sh`.
- Leave `"enabled": false` for now.

## 4. Create the bots and automations

1. In the Orca app, create nine bots with the OpenCode agent: Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation. Keep the name Factory Lead exactly, the scripts address it.
2. Set each bot's model in the Orca app to the id in your policy.
3. Copy each `~/.orca/software-factory/bots-rendered/<name>/SOUL.md` into that bot's folder under `~/.orca/bots/` as its `SOUL.md`. Find the Factory Lead's id with `orca bot list`; set `FACTORY_LEAD_BOT_ID` when you run the installer, or replace `<factory-lead-bot-id>` in the Architect template by hand.
4. Read `~/.orca/software-factory/prompts/create-automations.sh`, then run its commands from `~/.orca/software-factory/`. The three sweeps (intake, health, idea) can be created from the CLI. Create the four event automations (CI failed, review comment, issue created, issue moved) in the Orca app.

## 5. Dry run and checks

From `~/.orca/software-factory/`:

```bash
bin/watchdog.sh --dry; bin/recover.sh --dry; bin/approvals.sh --dry
orca linear list-issues --team <your-team> --project "<your-project>" --limit 1
./precheck-intake.sh; echo "exit $?"   # 0 = work exists, 1 = nothing to do, 2 = broken
grep -rnE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' prompts bots-rendered
```

- The precheck exits 1 while `"enabled": false` or when no ticket is eligible. That is expected until section 6. Exit 2 or any error text means fix that first. Also test with a minimal PATH: `env -i HOME=$HOME PATH=/usr/bin:/bin ./precheck-intake.sh`. If it says `orca` or `jq` was not found, add the output of `dirname "$(command -v orca)"` to the PATH line near the top of `precheck-*.sh`.
- The Linear command must print a ticket or nothing, not an error. The last command should print nothing; any hit is an installer placeholder that was not filled in.
- Orca creates worktrees under `~/orca/workspaces/<repo>/`, and `bin/lib.sh` (`worktree_of`) assumes that folder. After your first ticket, check `ls ~/orca/workspaces/` shows it; if yours differs, edit that function.

## 6. Release the first ticket

1. Pick one small, self-contained ticket (copy or docs is ideal), assigned to you, in a state listed in `linear.eligibleStates`.
2. In the policy set `"onlyIssues": ["<your-team>-123"]` (a JSON list of that one ticket key) and `"enabled": true`, then add the Linear label `agent-ready` to the ticket.
3. Watch with `bin/claimctl.sh active` and `tail -F logs/factory.jsonl`. The factory plans, builds, checks and opens a PR.
4. The PR waits for you. Read it, then add the GitHub PR label `merge-approved` (or comment exactly `/merge`) to let the factory merge it.
5. Clear `onlyIssues` (`[]`) only after that works.

## 7. Turn it off or undo it

- Pause: set `"enabled": false`. The prechecks then exit 1, so every sweep is skipped: nothing runs and nothing is reported.
- Stop automations: `orca automations list`, then `orca automations remove <id>` for each.
- Free a stuck ticket: `bin/claimctl.sh release <your-team>-<n> released`.
- Remove everything: delete the nine bots in the Orca app, list leftover worktrees with `orca worktree list` and remove each with `orca worktree rm --worktree name:<name>`, then delete `~/.orca/software-factory/`.

Authored by AI
