# Setting up the factory for your own repo

This takes you from nothing to one reviewed pull request, with the factory switched off until you decide otherwise. Start with one Linear project and GitHub repo, then add more in the same Linear workspace. This repo never holds a token or asks you to paste one into a policy or script.

`setup/INSTALL.md` is the starting guide. Where this walkthrough overlaps with it, it links there instead of repeating it.

This walkthrough installs a GitHub repository, since the installer's wizard only takes GitHub values. For a GitLab repository, follow it the same way, then edit that repository's policy block by hand as `setup/INSTALL.md`, "GitLab repositories", describes; everything from section 3 onward applies to either forge, with `gh` read as `glab` and "pull request" as "merge request".

Placeholders used below, replace each with your own value: `<your-repo>` (owner/name on GitHub), `<your-team>` (Linear team key such as ENG), `<your-project>` (the Linear project name, spelled exactly as in Linear), `<your-checkout>` (absolute path of your local clone), `<workspace-slug>` (the slug in your Linear URL).

## 1. Prerequisites

- macOS. Nothing else was tested.
- [Orca](https://github.com/stablyai/orca) installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open PRs on `<your-repo>`: run `gh auth login` yourself, then `gh auth status`.
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for. Check with `opencode models`: you will paste exact OpenCode ids from that list into the policy. A `claude/<model>` entry runs its stage worker in Claude Code instead, so check that model id in Claude Code. Provider keys belong in OpenCode's own configuration, never in this repo.
- A Linear API key: create a personal key in Linear, save it to a temporary file, run `orca linear connect < keyfile`, then delete the file. Orca stores the key; the factory scripts never read it. Check with `orca linear list-issues --team <your-team> --limit 1`.
- Linear workflow states named Todo, In Progress and Done in your team (the policy's `eligibleStates` and `claimState` use them).
- A local clone of `<your-repo>` at `<your-checkout>`, added to Orca as a repo, dependencies installed once.
- CI on `<your-repo>` with named checks, and ideally branch protection requiring them.

## 2. Install

Run a dry run first. It prints the plan and writes nothing. It must be run from the root of this clone.

The installer takes six required values (`PROJECT_NAME`, `GITHUB_REPO`, `TEAM`, `CHECKOUT_PATH`, `LINEAR_WORKSPACE`, `CHECKS_RE`) and four optional values: `PROJECT_SLUG` (lowercase name used in file names, defaults to the repo name), `FACTORY_LEAD_BOT_ID` (the Orca bot id of the Factory Lead, filled into the Architect template), `PRE_MERGE_STATUS` (commit status of an optional extra test on a Mac or Windows before merging) and `PRE_MERGE_STATUS_LABEL` (the pull request label that starts that test, default `ci: macos`). See `setup/INSTALL.md` section 2 for the shared install details.

```bash
PROJECT_NAME="<your-project>" GITHUB_REPO=<your-repo> TEAM=<your-team> \
CHECKOUT_PATH=<your-checkout> LINEAR_WORKSPACE=<workspace-slug> \
CHECKS_RE='^(build|test)' setup/init.sh --dry-run
```

`PROJECT_NAME` must equal your Linear project name exactly: it is used to filter tickets, and a different spelling makes every sweep find nothing. `CHECKS_RE` is required: a regex of the CI check names the merge queue waits for (list them with `gh pr checks <a recent PR number>`). Every matching check must pass, so do not match optional checks. Then run the same command without `--dry-run`. It installs into `~/.orca/software-factory/`, leaves the master switch off, refuses values that look like tokens, and never touches your Orca bots. It will not overwrite an existing install (use `--force`, old files go to `backups/`).

### Add another project to an existing install

Use the same six values for the next project, or answer the prompts. `add-repo` asks the optional extra-test question for the new project only and never changes another project's setting. `Web App`, `acme/web`, `WEB`, `acme` and `$HOME/Code/web` are example values; replace them with your own:

```sh
PROJECT_NAME="Web App" GITHUB_REPO=acme/web TEAM=WEB \
CHECKOUT_PATH="$HOME/Code/web" LINEAR_WORKSPACE=acme \
CHECKS_RE='^(lint|unit)$' setup/init.sh add-repo --dry-run
```

Review the plan and repeat without `--dry-run`. This appends the project, its team if new, and its repository block to the policy. It preserves the master switch, existing blocks and bots. Pause intake before editing an enabled policy. Register the checkout in Orca and check the team's states and labels. Run `setup/doctor.sh` for all projects before resuming.

## 3. Fill in the policy

Edit `~/.orca/software-factory/intake-policy.json`, using `policy/intake-policy.example.json` as the guide and [POLICY.md](POLICY.md) for the full key-by-key reference:

- `linear.teams`, `linear.projects`: your team key and project name. `add-repo` checks that `linear.workspace` matches.
- Labels: create these in your Linear team first: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`. They are spread over `linear.excludedLabels`, `ideas.labels` and `merge.approval.ticketLabels`. `linear.requiredLabels` is informational: `precheck-intake.sh` hardcodes `--label agent-ready`, so renaming that label also means editing that script, the prompts and the docs. Keep the example names. The GitHub PR labels `awaiting-merge-approval` and `merge-approved` are created on first use. See [Labels](../README.md#labels) in the README for what each label means and who adds it.
- For project mode create `approve-project` (`ideas.labels.approveProject`) and authorize the Linear MCP connector for Factory Lead in the same workspace. It acts as the owner and can only cancel projects, not archive or delete them. With `ideas.enabled`, review the spec and choose `approve-split` for sub-issues or `approve-project` for milestones and groomed tickets. Verification registers the new project automatically. Remove `plan-approval-required` and add `agent-ready` per ticket. Open blockers delay intake.
- `repositories`: each project maps to `team`, `slug` (defaults to the lowercase repo name), `path`, `github`, `baseBranch` (default `main`), `checksRe` and `requiredCheckCount` (default 2). A GitLab repository replaces `github` with `forge: "gitlab"`, `host` (default `gitlab.com`) and `project` (nested groups allowed); see `setup/INSTALL.md`, "GitLab repositories". Optional `testCommands` is a list of strings and `prTitleRule` is text for the worker and lead. Optional `mergeMode` overrides `merge.mode` for that repo, subject to the same ticket labels and global merge gates. Optional `allowBotMerge` (true or false) overrides the global `merge.allowBotMerge` for that repo: a missing value follows the global switch, both must allow a merge (a repository can be stricter, never looser), and an invalid value means no merge. Optional per-repository `overlap.enabled` overrides the global `overlap.enabled` for that repo when it is a real boolean. Optional `preMergeStatus` names a commit status context that must pass on the exact commit being merged before `bin/merge.sh` merges; absent or empty means no gate, and the example policy ships with it empty. Optional `preMergeStatusLabel` names the pull request label that starts the workflow posting that status (default `ci: macos`); `bin/merge.sh` removes it when already present and adds it again so the run starts on the current head. Optional `preMergeStatusWaitMinutes` is the total wait in minutes for that status to pass (default 180, covering a one-hour macOS queue plus the run); a status stuck pending for half the wait is restarted once by relabeling, and the wait is bounded. Requiring the full macOS run before a bot merge is an owner action: set `preMergeStatus` to `tests macOS` in the running policy and add `tests macOS` to the required checks for `main` in branch protection (the template does neither). With bot merging off, `bin/merge.sh` never adds that label, so once `tests macOS` is required the owner must add the `ci: macos` label to the pull request by hand before merging.
- `merge.mode` and `merge.allowBotMerge`: the policy ships with `onApproval` and `allowBotMerge` false, so the factory never merges. It builds, checks and reviews the PR, then `bin/merge.sh` stops with "policy forbids merge" and leaves the PR open for you to merge on GitHub. If you wait longer than `limits.stageTimeoutMinutes`, the watchdog may release the claim and label the ticket `needs-human`; merge the PR anyway. To let the factory merge after your approval, set `allowBotMerge` to true (keep `onApproval`), and allow it in your global agent rules if they forbid agents to merge (see `docs/guide/merge.md`, "Merge mode choices"). A repository can also set its own `allowBotMerge`; both it and the global switch must allow a merge, a missing repository value follows the global switch, and an invalid value means no merge. Set each repository’s `requiredCheckCount` to how many matching checks exist.
- `stages.skip`: an optional list naming which validator stages to turn off, only `triage` and `spec`. Absent or `[]` keeps both stages on. `repositories.<project>.stages.skip` overrides the global list for that project, and an empty project list switches both stages back on. `validate-policy.sh` refuses any other name (including the protected stages `architect`, `dev`, `qa` and `review`) and any value that is not a list.
- `stages.docsOnlyLabel`: the Linear label that makes a ticket skip `triage` and `spec` as a union with the policy list. Default `docs-only`; an empty string turns the rule off and matches no label. Only `triage` and `spec` can be skipped this way, and a ticket without the label or with an unreadable issue runs every stage.
- `stages.shortPlanLabel`: the Linear label that opts a qualifying ticket into shorter planning. Default `short-plan`; an empty string turns the opt-in off and matches no label. The short plan is used only when the ticket carries this label and the claim records `shortPlan` true, and a non-empty value must be a label name with no comma or control character.
- `stages.normalPlanLabel`: the Linear label that always forces normal planning, even when the ticket opts into the short plan. Default `normal-plan`; an empty string turns the force off and matches no label, and a non-empty value must be a label name with no comma or control character.
- `overlap.enabled` (a real JSON boolean, default `true`) and `overlap.ignore` (a list of path globs, default `[]`): `overlap.enabled` false turns the overlap gate off completely, holding nothing new and lifting existing overlap holds on the next gate run; any non-boolean value is a validation error and leaves the gate on. `overlap.ignore` names plan paths that never cause a hold. The suggested value for this factory is `["docs/PLAYBOOK.md", "docs/GUIDE.md", "docs/playbook/*", "docs/guide/*", "CHANGELOG.md", "changelog.d/*"]`.
- `limits.maxConcurrentImplementations`: start at 1. Optional `limits.maxHeldClaims` (default 10) caps claims parked with `onHold` true, which do not use an implementation slot. Optional `limits.ciWaitMaxMinutes` (default 60) bounds how long pending CI checks keep a claim from timing out. Optional `limits.workerSilenceMinutes` (default 30) is how long a live worker may go without observed activity before the watchdog stops it and releases its claim, and optional `limits.workerHardCapMinutes` (default 180) is the hard cap after which any claim is released however live its worker.
- `models.<role>` and `ideas.models`: exact ids, first choice then failover. Check OpenCode ids with `opencode models`; a `claude/<model>` entry runs in Claude Code with the prefix stripped, so check its model id there. The `scoring` block is optional and only for `bin/score-pr.sh`: `scoring.enabled` (off by default) and `scoring.repositories` (each matching a key under `repositories`) are validated now but not yet enforced by any scorer; enforcement is a separate, later change.
- Replace or delete every remaining `<...>` placeholder: `approvedByUser` (it appears twice: at the top and under `merge`), `linear.excludedProjects`, `linear.excludedTitlePrefixes` (a prefix such as `[TEST]` that marks throwaway tickets) and `forbiddenProviders`. The `scoring` block is optional and only needed for `bin/score-pr.sh`.
- Leave `"enabled": false` for now.

## 4. Create the bots and automations

1. In the Orca app, create ten bots with the OpenCode agent: Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation, Installer. Keep the name Factory Lead exactly, the scripts address it.
2. Set each bot's model in the Orca app to the id in your policy. The policy keys are `factory-lead`, `architect`, `spec-validator`, `developer`, `qa-validator`, `code-reviewer`, `pr-maintenance`, `triage` (the Lightweight Triage bot) and `escalation` (the Complex Escalation bot). The Installer is a maintenance bot with no policy model key; pick any approved model in the UI.
3. Copy each `~/.orca/software-factory/bots-rendered/<name>/SOUL.md` into that bot's folder under `~/.orca/bots/` as its `SOUL.md`. `FACTORY_LEAD_BOT_ID` is optional and is substituted into the Architect `SOUL.md` template, but at first install time the bot id is usually unknown, so after creating the bots find the Factory Lead's id with `orca bot list` and replace `<factory-lead-bot-id>` by hand in the copy of the Architect's `SOUL.md` that lives under `~/.orca/bots/` (the one the bot reads, not the one in `bots-rendered/`).
4. Read `~/.orca/software-factory/prompts/create-automations.sh`, then run its commands from `~/.orca/software-factory/`.
   The scheduled sweeps (intake, health, idea, approval and score summary) can be created from the CLI with `bin/sweep.sh <kind>` as their precheck and a 600 second timeout.
   An existing live automation moves to the script-first precheck with the edit and rollback commands in `automations/README.md`; the approval sweep still needs the owner's own yes.
   Create the four event automations (CI failed, review comment, issue created, issue moved) in the Orca app; they keep their AI sessions.

## 5. Dry run and checks

First let the doctor look at everything, from the root of this clone. `setup/doctor.sh --offline` checks the installed files and the policy on this machine. `setup/doctor.sh` also reads your checkout, GitHub (check names, permission), Linear (team, project, labels, states) and Orca (repo, bots, automations). It changes nothing and never asks for a token. Fix every FAIL line; each WARN says what to look at. `setup/validate-policy.sh` checks the policy alone.

Then, from `~/.orca/software-factory/`:

```bash
bin/watchdog.sh --dry; bin/recover.sh --dry; bin/approvals.sh --dry; bin/release-holds.sh --dry; bin/remediate.sh --dry
orca linear list-issues --team <your-team> --project "<your-project>" --limit 1
./precheck-intake.sh; echo "exit $?"   # 0 = work exists, 1 = nothing to do, 2 = broken
grep -rnE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' prompts bots-rendered
grep -rn '<factory-lead-bot-id>' ~/.orca/bots/*/SOUL.md
```

- The precheck exits 1 while `"enabled": false` or when no ticket is eligible. That is expected until section 6. Exit 2 or any error text means fix that first.
- The Linear command must print a ticket or nothing, not an error. The last two commands should print nothing: the first finds installer placeholders that were not filled in, the second finds the Factory Lead id you still have to put into the Architect's `SOUL.md` by hand.
- Orca creates worktrees under `~/orca/workspaces/<repo>/`, and `bin/lib.sh` (`worktree_of`) assumes that folder. After your first ticket, check `ls ~/orca/workspaces/` shows it; if yours differs, edit that function.

## 6. Release the first ticket

1. Pick one small, self-contained ticket (copy or docs is ideal), assigned to you, in a state listed in `linear.eligibleStates`.
2. In the policy set `"onlyIssues": ["<your-team>-123"]` (a JSON list of that one ticket key) and `"enabled": true`, then add the Linear label `agent-ready` to the ticket.
3. Test the PATH the automation runner has (it can only fire now that `enabled` is true): `env -i HOME=$HOME PATH=/usr/bin:/bin ./precheck-intake.sh; echo "exit $?"`. 0 or 1 is fine. Exit 2 with a message means a tool is missing: add the folder printed by `dirname "$(command -v orca)"` to the `export PATH=` line near the top of `precheck-*.sh`. (The precheck already adds the usual Homebrew and Orca folders, which normally covers it.)
4. Watch with `bin/claimctl.sh active` and `tail -F logs/factory.jsonl`. The factory plans, builds, checks and opens a PR.
5. The PR waits for you. With the default policy (`allowBotMerge` false), or with the repository's own `allowBotMerge` false, read it and merge it yourself on GitHub; the next sweep closes the claim and marks the ticket Done. With the global `allowBotMerge` true, the repository's `allowBotMerge` missing or true, and `onApproval`, the PR gets the label `awaiting-merge-approval`; add the GitHub label `merge-approved` (create it if GitHub says it does not exist) or comment exactly `/merge` to let the factory merge it. In a repository set to false, `merge-approved`, `/merge` and the ticket label `auto-merge-ok` do not override it.
6. Clear `onlyIssues` (`[]`) only after that works.

## 7. Turn it off or undo it

- Pause: set `"enabled": false`. The four scheduled sweeps have prechecks that then exit 1, so they are skipped. The four event automations have no precheck, so they still start and report "report only and stop"; remove them (below) if you want silence.
- Stop automations: `orca automations list`, then `orca automations remove <id>` for each.
- Free a stuck claim: `FACTORY_PROJECT="<your-project>" bin/claimctl.sh release <your-team>-<n> released`. It needs an existing `state/claims/<slug>/<your-team>-<n>/` folder and only sets the claim's stage; it does not change Linear. Put the ticket's state back by hand in Linear, and remove `agent-ready` if you do not want it claimed again. Intake re-claims a released claim in place, keeping its history, so there is no stale claim directory to remove. Use `bin/claimctl.sh set-field <KEY> <name> <value>` for repairs; integers are stored as numbers.
- Remove everything: delete the ten bots in the Orca app, list leftover worktrees with `orca worktree list` and remove each with `orca worktree rm --worktree name:<name>`, then delete `~/.orca/software-factory/`.

Authored by AI
