# Guide: multi project

## Shared versus per project

| Shared by every project | Per project |
|---|---|
| `PLAYBOOK.md` and `playbook/`, `bin/` scripts, the lock and claim mechanics, the log | the `linear` block (team, project, labels, assignee) and the `repositories` entry |
| Model roster and fallbacks, `forbiddenProviders` | repo checkout path, GitHub repo, base branch |
| Merge rule shape (`merge.requires`, squash only) | which local checks the architect puts in the plan, the repo's PR template and title rules |
| Limits (`maxConcurrentImplementations` active slots, `maxHeldClaims` held cap, remediation attempts, stage timeout, CI wait cap) | optional lower limits, `excludedProjects`, the `onlyIssues` test allowlist |

## Adding another Linear project and GitHub repo

1. **Policy**: run `setup/init.sh add-repo --dry-run` with the new values, then repeat without `--dry-run` (see [INIT](../INIT.md)).
   The optional extra-test question is asked again for the new project and never changes another project's setting.
   Keep `enabled` false while testing.
   Give each project a unique, stable `PROJECT_SLUG` for its claim directory.
2. **Repo in Orca**: add the checkout as a repo in Orca so `orca worktree create --repo name:<repo name>` works.
   Install dependencies once in the checkout.
3. **Linear**: create the label `agent-ready` and the excluded labels (`needs-human`, `plan-approval-required`, `aspirational`, `security`) in the team if they do not exist.
   Confirm the states Todo, In Progress and Done exist.
   Tickets are picked up from `linear.eligibleStates` (Todo) and returned there when a claim is reset or released.
4. **GitHub**: confirm `github`, `path`, `baseBranch`, `checksRe` and `requiredCheckCount` for the new repo.
   Set `testCommands`, `prTitleRule`, `mergeMode` and `allowBotMerge` if needed; a missing repository `allowBotMerge` follows the global `merge.allowBotMerge`, both must allow a merge, and an invalid value means no merge.
   Read the repo's PR title rule, PR template and branch protection.
   Make sure `gh` is signed in with push and PR rights and the bot may merge only if you set `merge.allowBotMerge` to true, the repository's `allowBotMerge` is not false, and recorded who approved it.
5. **Selection**: use `FACTORY_PROJECT="Project Name" bin/claimctl.sh show <your-team>-123` for ticket commands; `ENG-1` in older examples is only an example ticket key.
   A single project is selected automatically.
   Run `claimctl.sh active`, `watchdog.sh`, `recover.sh`, `approvals.sh` and `remediate.sh` without a selector for all projects.
   Implementation slots are shared.
   Held claims (`onHold` true) use no slot and count against the shared `limits.maxHeldClaims` cap; `claimctl.sh active --summary` and `claimctl.sh held` show the split.
6. **Test first**: set `linear.onlyIssues` to a single throwaway ticket, run a dry intake, run one ticket end to end with you watching, then set `onlyIssues` back to `[]` and `enabled` to true.
7. **Automations**: the existing intake and health sweeps cover every configured project.
   Check event subscriptions and bot instructions for the added repo separately.

When upgrading an older installation, use the updated scripts, prechecks and playbook together.
Copy the old `CHECKS_RE` from the installed `bin/lib.sh` and `merge.requiredCheckCount` into the first block as `checksRe` and `requiredCheckCount`.
Set `team` and `slug` before adding projects.
Existing `state/claims/<KEY>` claims stay in place: their recorded `repo` selects the project, or the original first `linear.projects` entry if no repo was recorded.
Keep that entry first until legacy claims finish.
