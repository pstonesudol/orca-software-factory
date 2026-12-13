# Setting up the factory for your own repo

This takes you from nothing to one reviewed pull request, with the factory switched off until you decide otherwise. It works for any one GitHub repo and one Linear team. Nothing here asks you to put a token in a file.

Placeholders used below: `<your-repo>` (owner/name on GitHub), `<your-team>` (Linear team key such as ENG), `<your-project>` (Linear project), `<your-checkout>` (absolute path of your local clone).

## 1. Prerequisites

- macOS. Nothing else was tested.
- [Orca](https://github.com/stablyai/orca) installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open PRs on `<your-repo>`: run `gh auth login` yourself, then `gh auth status`.
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for. Check with `opencode models`: you will paste exact ids from that list into the policy. Provider keys belong in OpenCode's own configuration, never in this repo.
- A Linear API key: create a personal key in Linear, put it in a temporary file, run `orca linear connect < keyfile`, then delete the file. Orca stores it; this repo never sees it. Check with `orca linear list-issues --team <your-team> --limit 1`.
- A local clone of `<your-repo>` at `<your-checkout>`, added to Orca as a repo, dependencies installed once.
- CI on `<your-repo>` with named checks, and ideally branch protection requiring them.

## 2. Install

Run a dry run first. It prints the plan and writes nothing.

```bash
PROJECT_NAME="<your-project>" GITHUB_REPO=<your-repo> TEAM=<your-team> \
CHECKOUT_PATH=<your-checkout> LINEAR_WORKSPACE=<workspace-slug> \
CHECKS_RE='^(build|test)' setup/init.sh --dry-run
```

`CHECKS_RE` is required: a regex of the CI check names the merge queue waits for (list them with `gh pr checks <a recent PR number>`). Every matching check must pass, so do not match optional checks. Then run the same command without `--dry-run`. It installs into `~/.orca/software-factory/`, leaves the master switch off, refuses anything that looks like a token, and never touches your Orca bots.

## 3. Fill in the policy

Edit `~/.orca/software-factory/intake-policy.json`, using `policy/intake-policy.example.json` as the guide:

- `linear.teams`, `linear.projects`, `linear.workspace`: your team key, project name and workspace slug.
- `linear.requiredLabels` and `excludedLabels`: the label names below. Create them in your Linear team first: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `merge-approval-required`, `auto-merge-ok`.
- `repositories`: your project name maps to `path` (`<your-checkout>`), `github` (`<your-repo>`) and `baseBranch`.
- `merge.mode`: keep `onApproval` and `merge.allowBotMerge` false. Bots then open and review the PR and you merge it. Set `merge.requiredCheckCount` to how many matching checks exist.
- `limits.maxConcurrentImplementations`: start at 1.
- `models.<role>`: exact ids from `opencode models`, first choice then failover. `scoring` is only for `bin/score-pr.sh`.
- Leave `"enabled": false`.

## 4. Create the bots and automations

1. In the Orca app, create nine bots with the OpenCode agent: Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation. Keep the Factory Lead name exactly, the scripts address it.
2. Set each bot's model in the Orca app to the id in your policy.
3. Copy each `~/.orca/software-factory/bots-rendered/<name>/SOUL.md` into that bot's folder under `~/.orca/bots/` (the bot's own `SOUL.md`). Put the Factory Lead's bot id where the Architect template says `<factory-lead-bot-id>`.
4. Read `~/.orca/software-factory/prompts/create-automations.sh`, then run its commands from `~/.orca/software-factory/`. The three sweeps (intake, health, idea) can be created from the CLI. Create the four event automations (CI failed, review comment, issue created, issue moved) in the Orca app.

## 5. Dry run and checks

From `~/.orca/software-factory/`:

```bash
bin/watchdog.sh --dry; bin/recover.sh --dry; bin/approvals.sh --dry
./precheck-intake.sh; echo "exit $?"   # 0 = work exists, 1 = nothing to do, 2 = broken
```

Exit 2 or any error text means fix that first. Test with a minimal PATH too: `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin ./precheck-intake.sh`.

## 6. Release the first ticket

1. Pick one small, self-contained ticket (copy or docs is ideal), assigned to you, in a state listed in `linear.eligibleStates`.
2. Set `linear.onlyIssues` to that one ticket key, set `"enabled": true`, and add the Linear label `agent-ready`.
3. Watch: `bin/claimctl.sh active`, and `tail -f logs/factory.jsonl`. The factory plans, builds, checks and opens a PR.
4. The PR waits for you. Read it, then add the PR label `merge-approved` (or comment exactly `/merge`) to let the factory merge it.
5. Clear `onlyIssues` only after that works.

## 7. Turn it off or undo it

- Pause: set `"enabled": false`. Every sweep then only reports.
- Stop automations: `orca automations list`, then `orca automations remove <id>` for each.
- Free a stuck ticket: `bin/claimctl.sh release <your-team>-<n> released`.
- Remove everything: delete the nine bots in the Orca app, remove leftover worktrees with `orca worktree rm`, and delete `~/.orca/software-factory/`.

Authored by AI
