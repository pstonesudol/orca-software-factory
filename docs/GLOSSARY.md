# Glossary

This is the single glossary for the Software Factory. It defines every project term a new user meets in [README.md](../README.md), [setup/INSTALL.md](../setup/INSTALL.md) and [docs/INIT.md](INIT.md), and lists every setting a user is expected to change and where to change it. Label names live in [the README Labels tables](../README.md#labels).

## Terms

| Term | Meaning | More |
| --- | --- | --- |
| architect | The stage where the Architect writes the plan and acceptance criteria to FACTORY_PLAN.md for the Developer to follow. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| batch merge | An opt-in GitHub-only path that tests two or more approved pull requests of one repository once on a temporary batch branch and then squash merges each separately, keeping one commit per ticket and falling back to single merges on any failure or change. | [Batch merges](guide/merge.md#batch-merges-mergebatch) |
| bot | A standing role in Orca, with its own chat and its own model setting. | [Meet the bots](../README.md#meet-the-bots) |
| checkout | The local clone of the repository at the path in the repository's path setting. | [Run the installer](../setup/INSTALL.md#2-run-the-installer) |
| claim | The factory's record that it has taken a ticket and which stage that ticket is in. | [Claim](PLAYBOOK.md#claim-atomic-dedup) |
| dev | The stage where the Developer implements the plan on a factory branch, adds tests and the changelog entry, and runs the pre-handoff checks. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| draft during QA | The GitHub-only policy setting that opens a draft pull request after the developer finishes so the Linux checks start while QA runs; after QA passes the pull request is marked ready with the final body, and on QA failure it stays a draft while the developer reworks. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| escalation | The one-time hand-off to the stronger spare model set under models.escalation after a stage fails twice, and the read-only root-cause step after two non-conflict fix rounds on a pull request. | [Meet the bots](../README.md#meet-the-bots) |
| event automation | An automatic wake-up triggered by an event such as a failed check or a review comment. | [Event chats and text rules](GUIDE.md#event-chats-and-text-rules) |
| Factory Lead | The bot that takes eligible tickets, starts one worker per stage, opens the pull request, posts the review record, runs the merge queue and closes the ticket. | [Meet the bots](../README.md#meet-the-bots) |
| FACTORY_PLAN.md | The plan and acceptance criteria the Architect writes in the worktree root, which is never committed. | [How they work together](../README.md#how-they-work-together) |
| fix | The stage where PR Maintenance fixes failing CI, review comments and conflicts on a factory pull request. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| forge | The code host the repository lives on, GitHub by default or GitLab when the repository sets forge to gitlab. | [Forge layer](GUIDE.md#forge-layer) |
| guided setup | The `orca-factory setup` command that walks through the seven steps left after install (labels, bots, bot instructions, models, automations, the first dry run and the optional dashboard), with `--dry-run` to preview and `--yes` to accept prompts. | [Guided setup](../setup/INSTALL.md#2c-guided-setup) |
| held claim | A parked claim held by an overlap, an owner decision, a blockerIssue blocker ticket or a recorded waitingForPr or waitingForIssue wait, which frees its implementation slot and counts against the held claim limit. | [Overlap gate](PLAYBOOK.md#overlap-gate-before-developer), [Health sweep](PLAYBOOK.md#health-sweep-watchdog-and-restart-recovery) |
| idea lane | The optional path that turns a rough idea into a spec and proposed tickets or a project, released with approve-split or approve-project. | [Idea lane](GUIDE.md#idea-lane) |
| intake pause | A temporary flag at state/intake-pause.json with an owner, reason and expiry that stops new intake while running work drains for an upgrade, without turning off the policy master switch. | [Intake pause and one-command update](GUIDE.md#intake-pause-and-one-command-update) |
| label | A marker on a Linear ticket or pull request that controls intake, conflicts, approval or installs. | [the README Labels tables](../README.md#labels) |
| live factory | The installed copy of the factory at ~/.orca/software-factory that the Installer updates. | [Installer role](GUIDE.md#installer-role) |
| lock | A marker under state/locks that lets only one worker or sweep touch a claim, pull request or shared resource at a time. | [Locks](PLAYBOOK.md#locks-statelocks) |
| merge mode | Whether Factory Lead merges by itself once every rule holds (auto) or waits for the owner's approval (onApproval). | [Merge mode and owner approval](PLAYBOOK.md#merge-mode-and-owner-approval) |
| merge queue | The step where Factory Lead merges overlapping pull requests one at a time within a repository under that repository's merge-queue-<slug> lock, choosing the readiest pull request first, updating each branch from base and re-testing before the merge, while different repositories merge independently. | [Merge queue and rule](PLAYBOOK.md#merge-queue-and-rule) |
| OFS | The Open Factory Spec v0.1, a documentation-only description of the factory in ofs/ that Orca does not run. | [ofs/ does not load in Warp](../README.md#ofs-does-not-load-in-warp) |
| overlap gate | The check before dev that parks a ticket when another open pull request or active ticket touches the same files. | [Overlap gate](PLAYBOOK.md#overlap-gate-before-developer) |
| owner | The person who runs the factory and makes the decisions reserved for a person, such as approving a merge or installing a fix. | [Merge mode and owner approval](PLAYBOOK.md#merge-mode-and-owner-approval) |
| owner approval | The owner's signal in onApproval mode, adding the merge-approved label or commenting exactly the approval command on the pull request. | [Merge mode and owner approval](PLAYBOOK.md#merge-mode-and-owner-approval) |
| playbook | The procedure the Factory Lead follows, installed as PLAYBOOK.md and playbook/ from docs/PLAYBOOK.md and docs/playbook/. | [the playbook](PLAYBOOK.md) |
| policy | The factory's intake-policy.json settings file, installed from policy/intake-policy.example.json. | [Edit the policy](../setup/INSTALL.md#3-edit-the-policy) |
| precheck | A cheap gate script that decides whether an AI sweep needs to wake at all; a scheduled sweep now runs its routine scripts through bin/sweep.sh and exits 0 only for a decision or failure report. | [Precheck exit codes](PLAYBOOK.md#release-rule-ops-only-tickets-linear-access-precheck-codes) |
| project mode | The idea lane path chosen with approve-project that creates a Linear project with milestones and groomed tickets instead of child tickets. | [Idea lane](GUIDE.md#idea-lane) |
| qa | The stage where the QA Validator re-runs the checks and reports the command, result and PASS or FAIL for every acceptance criterion. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| review | The stage where the Code Reviewer reviews the diff against the base branch and reports a verdict. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| review comment | The one comment Factory Lead posts on the pull request with the review verdict, findings, QA evidence and both models, ending with Authored by AI. | [How they work together](../README.md#how-they-work-together) |
| scorer | The advisory scorer that rates a merged factory pull request against the rubrics in ofs/scorers/ when scoring is enabled. | [Scoring (phase 1, advisory)](GUIDE.md#scoring-phase-1-advisory) |
| shim | A wrapper for gh, glab or orca that rewrites em and en dashes in posted text to plain hyphens. | [Event chats and text rules](GUIDE.md#event-chats-and-text-rules) |
| snapshot | The copy of the installed files under ~/.orca/software-factory/snapshot that upgrades merge against as a three-way base. | [Upgrade an existing install](../setup/INSTALL.md#2b-upgrade-an-existing-install) |
| SOUL.md | The instructions file for each Orca bot, copied from the template in bots/ into ~/.orca/bots/<bot folder>/SOUL.md. | [Bot setup](GUIDE.md#bot-setup-one-time-manual) |
| spec | The stage where the Spec Validator checks the plan against the ticket and can reject it back to the Architect once. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| stage | One step of a ticket's pipeline, run as a worker in the ticket's worktree. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| sweep | A scheduled check the factory runs; scheduled sweeps run their routine scripts first and start a session only for a decision or failure report. | [How it runs](GUIDE.md#how-it-runs) |
| template | This repository, a template extracted from one working setup that you install into ~/.orca/software-factory. | [Read this first](../README.md#read-this-first) |
| triage | The first stage, where Lightweight Triage screens the ticket before any build. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |
| watched pull request | A pull request the factory did not open that the watch block names to keep up to date with the base branch, which no sweep acts on yet. | [Watched pull requests](GUIDE.md#watched-pull-requests) |
| worker | A short-lived OpenCode session started for one stage of one ticket in that ticket's own worktree. | [Meet the bots](../README.md#meet-the-bots) |
| worktree | A separate checkout of the repository, one per ticket, under ~/orca/workspaces/<repo>/. | [Pipeline per issue](PLAYBOOK.md#pipeline-per-issue-one-worker-per-stage-same-worktree) |

## Settings

A setting is anything a user is expected to change without changing how the factory works.

### Policy

`policy/intake-policy.example.json` is the template the installer renders from, and each row's `Setting` is the key path inside the installed file, `~/.orca/software-factory/intake-policy.json`.

| Setting | What it does | Default | Where to change it |
| --- | --- | --- | --- |
| `approvedByUser` | The date the owner approved the policy; setup/validate-policy.sh warns while it is still a placeholder. Validated by setup/validate-policy.sh only and not enforced by any factory script. | `<yyyy-mm-dd the owner approved this policy>` | `~/.orca/software-factory/intake-policy.json` |
| `dashboard.actions.settings` | Lets the dashboard change settings through bin/settings.sh; any value other than the JSON boolean true keeps changes off. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `dashboard.actions.approve` | Lets the dashboard record the owner's approval through bin/owner-approve.sh; any value other than the JSON boolean true keeps the command off. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `dashboard.actions.release` | Lets the owner release one ticket through bin/owner-release.sh release; any value other than the JSON boolean true keeps the release command off while list still works. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `enabled` | The factory master switch; the factory is off by default, so sweeps only report and prechecks exit 1 until it is true. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `forbiddenProviders` | Providers or harnesses the factory must never use; setup/validate-policy.sh warns while it is a placeholder and the playbook tells the lead not to use them. Validated by setup/validate-policy.sh only and not enforced by any factory script. | `["<providers or harnesses the factory must never use>"]` | `~/.orca/software-factory/intake-policy.json` |
| `heldAnswers.ownerOnlyTopics` | Words that mark a held triage question as owner-only so it goes straight to the owner instead of the Architect. | `merge, approval, secret, security, delete, cost, money, model, limit, production, priority, priorities, choice, choices, alternative, alternatives` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.childState` | The Linear state new tickets created by the idea lane start in. | `Todo` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.enabled` | Turns on the idea lane sweep; off by default. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.approveProject` | The Linear label the owner adds to approve creating a Linear project from an idea. | `approve-project` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.approveSplit` | The Linear label the owner adds to approve creating child tickets from an idea. | `approve-split` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.childPlanLabel` | The label put on idea-lane child tickets that blocks intake until the owner removes it. | `plan-approval-required` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.idea` | The Linear label that marks a ticket as an idea for the idea lane. | `idea` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.needsRevision` | The Linear label the owner adds to ask for a revised idea spec. | `needs-revision` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.labels.specReady` | The Linear label set on an idea after the spec and split are posted. | `spec-ready` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.maxPerSweep` | The most ideas the idea sweep handles in one run. | `2` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.maxRevisions` | The most revision rounds one idea may take before the owner takes over with needs-human. | `3` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.models.criteria` | Ordered model ids for the idea lane criteria pass, normally the Spec Validator model first. | `<provider>/<spec-validator-model-id>`, `<provider>/<spec-validator-fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.models.design` | Ordered model ids for the idea lane design pass, normally the Architect model first. | `<provider>/<architect-model-id>`, `<provider>/<architect-fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `ideas.output` | A note in the example describing what the idea lane posts to Linear. No script reads this. | Example description | `~/.orca/software-factory/intake-policy.json` |
| `limits.ciWaitMaxMinutes` | How many minutes pending CI checks keep a claim alive before the watchdog can time it out. | `60` | `~/.orca/software-factory/intake-policy.json` |
| `limits.hours` | The working hours during which sweeps would run in the original design. No script reads this. | `24/7` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxClashRounds` | How many base branch clash repair rounds a pull request gets before the owner is asked; clash-only rounds do not count against limits.maxRemediationAttempts, and scripts fall back to 10. | `10` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxConcurrentChecks` | The maximum number of local checks the factory runs at once across all workspaces and stages; each check takes one place in the shared queue, e2e is exclusive, and scripts fall back to 4 when the key is missing, invalid or unreadable. | `4` | `~/.orca/software-factory/intake-policy.json` |
| `limits.planSplitLines` | Estimated changed lines in a plan above which the plan needs a recorded reason to keep one change or a valid proposed split; scripts fall back to 800 when the key is missing, invalid or unreadable. | `800` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxContextTokens` | The size limit in tokens for the latest step context of each worker run and each Factory Lead chat; bin/context-size.sh only measures against it today and nothing acts on it yet. | `200000` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxConcurrentImplementations` | The maximum number of active implementation claims that can progress at once; scripts fall back to 5 when the key is missing. | `3` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxHeldClaims` | The maximum number of held claims parked with onHold true across all projects. | `10` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxRemediationAttempts` | How many PR Maintenance fix rounds for real problems a pull request gets before the claim is released with needs-human; clash-only base branch repair rounds and the root-cause step after two non-conflict fix rounds do not count against it, and two root-cause tries without a written note ask the owner with this limit. | `3` | `~/.orca/software-factory/intake-policy.json` |
| `limits.maxReviewRounds` | How many CHANGES_REQUESTED verdicts on one pull request start a review round before the loop stops and raises one owner question unless limits.autoExtraReviewRounds allows extra rounds; scripts fall back to 3 and clamp values below 1 to 1. | `3` | `~/.orca/software-factory/intake-policy.json` |
| `limits.autoExtraReviewRounds` | How many more fix rounds may start without an owner question after limits.maxReviewRounds changes-requested rounds; scripts fall back to 0 and read any invalid value as 0, above 0 an owner choice stops and asks at any round (with a neutral question below the round limit), a finding blocking in three changes-requested reviews stops even before the round limit, a person's change request or unresolved review thread next to the findings stays a real-problem round, and a finished extra round always goes on to its review while below or missing the behaviour and question text stay as before; extraReviewRounds counts only fix rounds really started, continuation retries are counted in extraReviewRetries and reach the owner at limits.maxRemediationAttempts naming retries, and 6 is suggested for this factory while the shipped value stays 0. | `0` | `~/.orca/software-factory/intake-policy.json` |
| `limits.stageTimeoutMinutes` | How long a claim can sit in one stage without progress before the watchdog treats it as stuck; a live worker with recent activity is kept past it until the hard cap; scripts fall back to 45. | `45` | `~/.orca/software-factory/intake-policy.json` |
| `limits.workerHardCapMinutes` | The hard cap in minutes on a claim without progress in one stage; the watchdog releases the claim past it however live its worker and overrides the fresh-push and pending-CI exemptions, and it is also the hard limit for a bot review that is still working (last turn state `open`, with `running` also accepted) past stageRouting.botReplyTimeoutMinutes; scripts fall back to 180. | `180` | `~/.orca/software-factory/intake-policy.json` |
| `limits.workerSilenceMinutes` | How long a live worker may go without observed activity before the watchdog stops it and releases its claim; scripts fall back to 30. | `30` | `~/.orca/software-factory/intake-policy.json` |
| `linear.assignee` | Which Linear assignee intake accepts, where me means only issues assigned to the owner. | `me` | `~/.orca/software-factory/intake-policy.json` |
| `linear.assigneeNote` | A note in the example explaining the linear.assignee values. No script reads this. | Example note | `~/.orca/software-factory/intake-policy.json` |
| `linear.claimState` | The Linear workflow state Factory Lead moves a claimed ticket to; setup/doctor.sh checks the state exists, setup/validate-policy.sh checks it is set, and bin/remediate.sh sets it when the remediation sweep restarts a released claim. | `In Progress` | `~/.orca/software-factory/intake-policy.json` |
| `linear.eligibleStates` | The Linear states intake picks tickets from. | `["Todo"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.excludedLabels` | The Linear labels that block intake, such as needs-human and plan-approval-required. | `["needs-human", "plan-approval-required", "aspirational", "security", "idea", "spec-ready"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.excludedProjects` | Linear projects the factory must never touch. | `["<Project the factory must never touch>"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.excludedTitlePrefixes` | Title prefixes that mark throwaway tickets intake never claims. | `["[TEST] or any prefix that marks throwaway tickets"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.minPriority` | The lowest priority intake would consider in the original design. No script reads this. | `0` | `~/.orca/software-factory/intake-policy.json` |
| `linear.onlyIssues` | A test allowlist of ticket keys; when non-empty, intake only considers these tickets. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.order` | The ticket order intended by the original design; the playbook orders by priority, then createdAt and dependencies. No script reads this. | `["priority", "dependencies", "createdAt"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.projects` | The Linear project names the factory serves; setup/validate-policy.sh requires them to match the repositories keys. | `["<Project Name>"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.requiredLabels` | Labels the example says intake should require, while precheck-intake.sh hardcodes agent-ready instead. No script reads this. | `["agent-ready"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.teams` | The Linear team keys the projects belong to. | `["<TEAM>"]` | `~/.orca/software-factory/intake-policy.json` |
| `linear.workspace` | The Linear workspace slug; setup/init.sh add-repo checks it matches and upgrade reads it back. Read by setup/init.sh only; no sweep or stage script reads it. | `<linear-workspace-slug>` | `~/.orca/software-factory/intake-policy.json` |
| `merge.allowBotMerge` | The global switch that lets bots merge; bot merges are off by default, and a repository allowBotMerge must also allow them. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.approvedLabel` | The pull request label that signals owner approval. | `merge-approved` | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.awaitingLabel` | The pull request label Factory Lead adds while a pull request waits for owner approval. | `awaiting-merge-approval` | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.command` | The exact comment the owner can post instead of the approved label to approve a merge; GitLab falls back to factory-approve. | `/merge` on GitHub, `factory-approve` on GitLab | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.commandByForge` | Optional per-forge approval comment commands keyed by github or gitlab, checked before merge.approval.command. | none | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.ticketLabels.forceApproval` | The ticket label that forces onApproval mode and wins when both ticket labels are present. | `merge-approval-required` | `~/.orca/software-factory/intake-policy.json` |
| `merge.approval.ticketLabels.forceAuto` | The ticket label that forces auto mode when forceApproval is absent. | `auto-merge-ok` | `~/.orca/software-factory/intake-policy.json` |
| `merge.approvedByUser` | The date the owner approved bot merging; setup/validate-policy.sh warns while it is a placeholder when bots may merge. Validated by setup/validate-policy.sh only and not enforced by any factory script. | `<yyyy-mm-dd, only when allowBotMerge is true>` | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch` | Optional object that turns on batch merging of approved pull requests for repositories without their own batch object; off when absent. | unset (off) | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch.enabled` | Turns batch merging on for the effective global batch object; ineffective while the base branch requires up to date branches. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch.maxSize` | Most approved pull requests one batch takes, at least 2; missing or invalid values fall back to 5. | `5` | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch.testWhileWaiting` | Tests ready reviewed green changes together on a trial branch while they wait for approval; off unless the value is JSON true. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch.checksRe` | Optional required check regex used only for the batch branch check wait. | repository checksRe | `~/.orca/software-factory/intake-policy.json` |
| `merge.batch.requiredCheckCount` | Optional required check count used only for the batch branch check wait. | repository requiredCheckCount | `~/.orca/software-factory/intake-policy.json` |
| `merge.ciTotalWaitMaxMinutes` | Optional total minute limit on the merge queue's wait for required CI checks, including time jobs spend queued; missing or invalid values fall back to 60 and setup/validate-policy.sh warns when it exceeds limits.ciWaitMaxMinutes. | `60` | `~/.orca/software-factory/intake-policy.json` |
| `merge.humanApprovalRequired` | A leftover flag from an earlier approval design; merge.mode and merge.allowBotMerge control approval now. No script reads this. | `true` | `~/.orca/software-factory/intake-policy.json` |
| `merge.method` | The merge method; setup/validate-policy.sh requires squash and the forge layer always squash merges. Validated by setup/validate-policy.sh only and not enforced by any factory script. | `squash` | `~/.orca/software-factory/intake-policy.json` |
| `merge.mode` | Whether a green, reviewed pull request merges as soon as every rule holds (auto) or waits for owner approval (onApproval). | `onApproval` | `~/.orca/software-factory/intake-policy.json` |
| `merge.queue.maxPassOvers` | Optional limit on how many times a waiting pull request may be passed over before the merge queue picks it next; absent, non-numeric or non-positive values fall back to 3. | `3` | `~/.orca/software-factory/intake-policy.json` |
| `merge.requiredCheckCount` | The minimum number of matching required checks that must pass before a merge; repository requiredCheckCount overrides it. | `2` | `~/.orca/software-factory/intake-policy.json` |
| `merge.requires` | The list of conditions a merge must meet; setup/validate-policy.sh requires a non-empty list, while bin/merge.sh hardcodes the condition checks. Validated by setup/validate-policy.sh only and not enforced by any factory script. | seven conditions in the template | `~/.orca/software-factory/intake-policy.json` |
| `merge.reviewWait` | Optional object with checks, bots and maxMinutes that makes bin/merge.sh wait for automated reviews before parking a pull request for owner approval. | unset | `~/.orca/software-factory/intake-policy.json` |
| `mode` | A descriptive label from the original design that no code path uses. No script reads this. | `hybrid` | `~/.orca/software-factory/intake-policy.json` |
| `modelNotes.architect` | Free text for marking a trial model and saying how it will be judged. No script reads this. | Example free text | `~/.orca/software-factory/intake-policy.json` |
| `models.architect` | Ordered model ids for the architect stage worker, first choice then failover. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.code-reviewer` | Ordered model ids for the review stage worker; the bot route also rejects a Code Reviewer reply from a model outside this list. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.developer` | Ordered model ids for the dev stage worker, first choice then failover. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.escalation` | Ordered model ids for the one-time escalation after a stage fails twice and for the root-cause step after two non-conflict fix rounds on a pull request, which bin/run.sh starts from this list; setup/validate-policy.sh checks the list and the Factory Lead follows models.escalation from the playbook. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.factory-lead` | Ordered model ids for the Factory Lead bot; setup/validate-policy.sh checks the list, while the Orca app bot model is the setting actually used. Validated by setup/validate-policy.sh only and not read by any factory script. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.pr-maintenance` | Ordered model ids for the fix stage worker, first choice then failover. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.qa-validator` | Ordered model ids for the qa stage worker, first choice then failover. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.spec-validator` | Ordered model ids for the spec stage worker. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `models.triage` | Ordered model ids for the triage stage worker, first choice then failover. | `<provider>/<model-id>`, `<provider>/<fallback-model-id>` | `~/.orca/software-factory/intake-policy.json` |
| `overlap.enabled` | Whether the overlap gate is on; false lifts existing overlap holds when the gate next runs. | `true` | `~/.orca/software-factory/intake-policy.json` |
| `overlap.ignore` | Global list of path globs that never cause an overlap hold. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `prComments.noEmDashes` | The intended no-dash rule for posted comments; the shims and scripts always rewrite or refuse dashes regardless. No script reads this. | `true` | `~/.orca/software-factory/intake-policy.json` |
| `prComments.signature` | The intended signature line for factory comments; the scripts hardcode Authored by AI instead. No script reads this. | `Authored by AI` | `~/.orca/software-factory/intake-policy.json` |
| `prScreenshots` | Whether pull request bodies include screenshots, one of off, ui-only or always; off by default. | `off` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.note` | A note in the example recording the seven roles chosen for the five-minute cache and why nothing uses the setting yet. No script reads this. | Example note | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.architect` | Prompt cache time for the Architect stage worker (planning), 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.idea-design` | Prompt cache time for the Idea lane design worker (planning), 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.spec-validator` | Prompt cache time for the Spec stage worker (plan check), 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.idea-criteria` | Prompt cache time for the Idea lane criteria worker (plan check), 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.scoring-judge` | Prompt cache time for every scoring judge worker started by bin/score-pr.sh (scoring), 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.code-reviewer-bot` | Prompt cache time for the standing Code Reviewer bot, not the review stage worker, 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `promptCache.ttl.architect-bot` | Prompt cache time for the standing Architect bot, not the architect stage worker, 5m or 1h; absent or invalid reads as 1h, and no worker launch uses it yet. | `1h` | `~/.orca/software-factory/intake-policy.json` |
| `reconciliation.healthEveryMinutes` | A minute interval between health sweeps in the original design; changing it does not change the sweep schedule, because the Orca automation sets it. No script reads this. | `60` | `~/.orca/software-factory/intake-policy.json` |
| `reconciliation.intakeEveryMinutes` | A minute interval between intake sweeps in the original design; changing it does not change the sweep schedule, because the Orca automation sets it. No script reads this. | `15` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.allowBotMerge` | Per-repository bot merge switch; a missing value follows merge.allowBotMerge and both must allow a merge. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.allowBotMergeLocked` | Stops bin/settings.sh from changing this repository's allowBotMerge while true; requires an explicit allowBotMerge false on the same repository. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch` | Per-repository batch merge settings; replaces the whole global merge.batch object when present. | follows `merge.batch` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch.enabled` | Turns batch merging on or off for this repository when its batch object is present. | follows the batch object | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch.maxSize` | Most approved pull requests one batch takes for this repository, at least 2; missing or invalid values fall back to 5. | follows the batch object | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch.testWhileWaiting` | Per-repository switch for testing ready reviewed green changes together on a trial branch while they wait for approval; off unless JSON true. | follows the batch object | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch.checksRe` | Optional required check regex used only for this repository's batch branch check wait. | repository checksRe | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.batch.requiredCheckCount` | Optional required check count used only for this repository's batch branch check wait. | repository requiredCheckCount | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.approval.command` | Optional per-repository approval comment command, checked before the per-forge and global commands. | follows `merge.approval.commandByForge` then `merge.approval.command` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.baseBranch` | The base branch the factory branches from, diffs against and merges into. | `main` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.checksRe` | The regex of CI check names the merge queue waits for; every matching check must pass. | `<CHECKS_RE>` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.forge` | The forge for this repository, github or gitlab; defaults to github. | `github` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.github` | The GitHub repository as owner/repo for a github repository. | `<github-owner>/<repo>` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.host` | The GitLab hostname for a gitlab repository; defaults to gitlab.com. | `gitlab.com` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.mergeMode` | Per-repository override of merge.mode, auto or onApproval. | follows `merge.mode` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.overlap.enabled` | Per-repository override of the overlap gate switch when it is a real boolean. | follows `overlap.enabled` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.path` | The local checkout path of the repository; a leading tilde is expanded. | `~/Code/<repo-checkout>` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.preMergeStatus` | Optional commit status context that must pass on the exact commit being merged before bin/merge.sh merges; absent or empty means no gate. The label in preMergeStatusLabel starts the run, and bin/merge.sh waits for the status on the head after updating from base. | empty (no gate) | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.preMergeStatusLabel` | Optional pull request label that starts the preMergeStatus run; bin/merge.sh removes it when already present and adds it again so the labeled event starts a fresh run. | `ci: macos` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.preMergeStatusWaitMinutes` | Optional total wait in minutes for the preMergeStatus commit status to pass after the run is requested; a status that stays pending for half the wait is restarted once by removing and re-adding the preMergeStatusLabel label. | `180` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.prScreenshots` | Per-repository override of prScreenshots, one of off, ui-only or always. | follows `prScreenshots` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.draftDuringQa` | GitHub only: opens a draft pull request after the developer finishes, keeps it draft while QA runs and marks it ready after QA passes; off by default and GitLab is unchanged. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.prTitleRule` | Text shown in stage prompts for pull request titles. | `Conventional Commits` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.project` | The GitLab project path under host, nested groups allowed and never a full URL, required for a gitlab repository. | none (required for GitLab) | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.requiredCheckCount` | How many matching CI checks must exist and pass for this repository; defaults to merge.requiredCheckCount, then 2. | `2` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.reviewWait` | Per-repository override of merge.reviewWait that wins over the global value. | unset | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.slug` | The lowercase slug used in claim, lock and state paths; defaults to the lowercase repository name. | `<project-slug>` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.stages.skip` | Per-repository override of stages.skip; an empty list switches both skippable stages back on. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.team` | The Linear team key for this repository; defaults to the first linear.teams entry. | `<TEAM>` | `~/.orca/software-factory/intake-policy.json` |
| `repositories.<project>.testCommands` | List of local check commands shown in stage prompts. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `scoring.enabled` | Turns on the advisory background scorer after a merge for listed repositories, off by default. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `scoring.combineSessions` | Sends scope-adherence and test-and-migration-quality to one judge session with one copy of the evidence when true; absent or any value other than JSON true means separate sessions. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `scoring.families.<family>` | Maps a model family name to substrings of model ids used by bin/score-pr.sh. | placeholder map | `~/.orca/software-factory/intake-policy.json` |
| `scoring.judgeFor.<family>` | Maps a builder family to a judge model from another family. The judge must be allowed by `scoring.judgeModels` when that list is set. | placeholder map | `~/.orca/software-factory/intake-policy.json` |
| `scoring.judgeModels` | Optional list of model ids allowed as scoring judges for bin/score-pr.sh; a judge must still belong to a different known family than the builder and never come from a provider in forbiddenProviders. | follows the values in `scoring.judgeFor`, or `claude-agent/claude-sonnet-5` and `opencode-go/deepseek-v4.1-flash` when that mapping is absent | `~/.orca/software-factory/intake-policy.json` |
| `scoring.note` | A note in the example describing how scoring families and judgeFor work. No script reads this. | Example description | `~/.orca/software-factory/intake-policy.json` |
| `scoring.repositories` | The repository names whose merges trigger the background scorer. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `stageRouting.botReplyTimeoutMinutes` | How many minutes the Code Reviewer bot gets to reply before a stopped (closed or missing) or silent (not closed and no active turn) chat falls back to a worker, from 3 to 30; a chat still working (last turn state `open`, with `running` also accepted) past it keeps waiting up to limits.workerHardCapMinutes. | `10` | `~/.orca/software-factory/intake-policy.json` |
| `stageRouting.codeReviewer` | Chooses whether code review runs as a worker or the Code Reviewer bot; the Factory Lead follows it from the playbook. No script reads this. | `worker` | `~/.orca/software-factory/intake-policy.json` |
| `stageRouting.codeReviewerBot` | The Orca bot name the bot review route messages. | `Code Reviewer` | `~/.orca/software-factory/intake-policy.json` |
| `stages.docsOnlyLabel` | The Linear label that makes a ticket skip triage and spec; an empty string turns the rule off. | `docs-only` | `~/.orca/software-factory/intake-policy.json` |
| `stages.normalPlanLabel` | The Linear label that always forces normal planning for the Architect, even when the ticket opts into a short plan; an empty string turns the force off, and a non-empty value must be a label name with no comma or control character. | `normal-plan` | `~/.orca/software-factory/intake-policy.json` |
| `stages.shortPlanLabel` | The Linear label that opts a qualifying ticket into shorter planning when the claim records `shortPlan` true; an empty string turns the opt-in off, and a non-empty value must be a label name with no comma or control character. | `short-plan` | `~/.orca/software-factory/intake-policy.json` |
| `stages.skip` | The validator stages turned off, naming only triage and spec. | `[]` | `~/.orca/software-factory/intake-policy.json` |
| `version` | The policy format version; setup/validate-policy.sh requires 1. Validated by setup/validate-policy.sh only and not enforced by any factory script. | `1` | `~/.orca/software-factory/intake-policy.json` |
| `watch.enabled` | Turns on watched pull request settings; approvals.sh ensures the watch label exists when it is true, but no sweep updates watched pull requests yet. | `false` | `~/.orca/software-factory/intake-policy.json` |
| `watch.label` | The forge label for watched pull requests, which never allows a merge. | `factory-watch` | `~/.orca/software-factory/intake-policy.json` |
| `watch.note` | A note in the example explaining what the watch settings do and that no sweep acts on a watched pull request yet. No script reads this. | Example description | `~/.orca/software-factory/intake-policy.json` |
| `watch.stateDir` | The relative state folder under ~/.orca/software-factory that holds one file per watched pull request. | `state/watch` | `~/.orca/software-factory/intake-policy.json` |

### Installer values

These are environment variables or terminal prompts for `setup/init.sh`; see [setup/INSTALL.md section 2](../setup/INSTALL.md#2-run-the-installer).

| Setting | What it does | Default | Where to change it |
| --- | --- | --- | --- |
| `PROJECT_NAME` | Required display name of the project, also the key in intake-policy.json; it must match the Linear project name exactly. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `GITHUB_REPO` | Required owner/repo of the code repository. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `TEAM` | Required Linear team key. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `CHECKOUT_PATH` | Required absolute path of the local checkout of the repository. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `LINEAR_WORKSPACE` | Required Linear workspace slug, the part of your Linear URL. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `CHECKS_RE` | Required regex of the CI check names the merge queue waits for. | none, prompted | Environment variable or prompt for `setup/init.sh` |
| `PROJECT_SLUG` | Optional lowercase name used in file names. | the repo name | Environment variable or prompt for `setup/init.sh` |
| `FACTORY_LEAD_BOT_ID` | Optional Orca bot id of the Factory Lead, filled into the Architect SOUL.md template. | `<factory-lead-bot-id>` placeholder | Environment variable or prompt for `setup/init.sh` |

### Settings made in an app

| Setting | What it does | Default | Where to change it |
| --- | --- | --- | --- |
| Each bot's model | The model each Orca bot runs on; it must match `models.<role>` in the policy, which stage workers use. | `<provider>/<model-id>` per bot | Orca app, the bot's model setting; see [Bot setup](GUIDE.md#bot-setup-one-time-manual) |
| Each bot's `SOUL.md` | The instructions file each bot reads, copied from the rendered template into its bot folder. | the template in `bots/<name>/SOUL.md` | `~/.orca/bots/<bot folder>/SOUL.md` |
| Sweep schedules and event automations | The cron schedules for the four sweeps and the event triggers that wake Factory Lead. | intake every 10 minutes, health and idea every 30 minutes, approval every minute, weekly score summary | Orca automations, starting from `automations/create-automations.sh` |
| `CLAUDE_REVIEW_ENABLED` repository variable | Turns on the optional read-only Claude pull request review workflow when set to true. | unset, so the review job is skipped | GitHub repository variables; see [Claude pull request review](GUIDE.md#claude-pull-request-review) |

### Script edits

Warning: `setup/init.sh upgrade` merges local script edits and reports conflicts.

| Setting | What it does | Default | Where to change it |
| --- | --- | --- | --- |
| Stage prompts | The per-stage instructions and check wording each worker receives. | prompt text in `bin/stage.sh` | `bin/stage.sh`, the `case $S in` block |
| Worktree folder | The parent folder under which per-ticket factory worktrees are created. | `~/orca/workspaces` | `worktree_of` in `bin/lib.sh`; `bin/cleanup.sh` and `bin/score-pr.sh` also hardcode `~/orca/workspaces` |
| Hardcoded label names | Label names built into scripts that cannot be changed in the policy alone. | the names in [the README Labels tables](../README.md#labels) | the scripts listed under the README Labels section, see [README Labels](../README.md#labels) |
