# Intake policy reference

This page is the key-by-key reference for the installed `~/.orca/software-factory/intake-policy.json`, the factory's source of truth.

[docs/GLOSSARY.md](GLOSSARY.md) keeps the one-line summary of every setting a user can change.

`setup/validate-policy.sh` is a small wrapper that runs `bin/validate-policy.sh`, which holds the structural check: it prints PASS, WARN or FAIL for each rule, and exit 0 means no FAIL.
`bin/validate-policy.sh --offline`, passed through by `setup/validate-policy.sh` and used by `setup/doctor.sh --offline`, skips the base branch rule probe and prints one WARN line per batch-enabled repository that the rule was not checked because of offline mode.

The example policy is `policy/intake-policy.example.json`.

Keys can differ between the shipped example value and the fallback a script uses when the key is absent; both are named in the Default column when they differ.

`No script reads this.` marks a key that is documentation or design only.

## Top level

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `version` | number (integer) | no script fallback; the example ships `1`, and the validator requires 1 | Policy format version. `setup/validate-policy.sh` requires 1. | `setup/validate-policy.sh` | yes |
| `enabled` | boolean | `false` | Master switch. While false, prechecks exit 1 and sweeps report only; `bin/merge.sh` and the idea lane refuse to act. | `bin/idea-list.sh`, `bin/idea-project-prepare.sh`, `bin/idea-project-verify.sh`, `bin/merge.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `prechecks/precheck-health.sh`, `prechecks/precheck-ideas.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `mode` | string | no script fallback; the example ships `hybrid` | Descriptive label from the original design that no code path uses. No script reads this. | No script reads this. | no |
| `prScreenshots` | string | `off` | Whether pull request bodies include screenshots, one of `off`, `ui-only` or `always`; off by default. Per repository override: `repositories.<project>.prScreenshots`. | `bin/pr-shots.sh`, `bin/pr.sh`, `bin/settings.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `approvedByUser` | string | no script fallback; the example ships `<yyyy-mm-dd the owner approved this policy>` | The date the owner approved the policy. The validator warns while it is still a placeholder; no factory script enforces it. | `setup/validate-policy.sh` | yes (warn) |
| `forbiddenProviders` | list of strings | `[]` when absent; the example ships `["<providers or harnesses the factory must never use>"]` | Providers or harnesses the factory must never use. `bin/score-pr.sh` refuses a judge from these providers; the playbook tells the lead not to use them; the validator warns while it is a placeholder. | `bin/score-pr.sh`, `setup/validate-policy.sh` | yes (warn) |

## dashboard

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `dashboard.actions.settings` | boolean | `false` | Lets the dashboard change settings through `bin/settings.sh set`; any value other than the JSON boolean `true` keeps changes off. | `bin/settings.sh`, `setup/validate-policy.sh` | yes |
| `dashboard.actions.approve` | boolean | `false` | Lets the dashboard record the owner's approval through `bin/owner-approve.sh`, which adds the approval label to one pull request after checking the claim and the head and diff shown; any value other than the JSON boolean `true` keeps the command off. | `bin/owner-approve.sh`, `bin/validate-policy.sh` | yes |
| `dashboard.actions.release` | boolean | `false` | Lets the owner release one ticket through `bin/owner-release.sh release`, which removes the plan approval label, moves the ticket to the first eligible state when needed and adds `agent-ready`; any value other than the JSON boolean `true` keeps the release command off while `list` still works. | `bin/owner-release.sh`, `bin/validate-policy.sh` | yes |

## stages

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `stages.skip` | list of strings | `[]` | Validator stages turned off, naming only `triage` and `spec`; absent or `[]` keeps both on. Per repository override: `repositories.<project>.stages.skip`. | `bin/lib.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `stages.docsOnlyLabel` | string | `docs-only` | The Linear label that makes a ticket skip `triage` and `spec` as a union with `stages.skip`; an empty string turns the rule off and matches no label. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `stages.shortPlanLabel` | string | `short-plan` | The Linear label that opts a qualifying ticket into shorter planning for the Architect prompt; the short plan also needs `shortPlan` true on the claim, and an empty string turns the opt-in off and matches no label. A non-empty value must be a label name with no comma or control character. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `stages.normalPlanLabel` | string | `normal-plan` | The Linear label that always forces normal planning for the Architect prompt, even when the ticket carries `short-plan` and the claim has `shortPlan` true; an empty string turns the force off and matches no label. A non-empty value must be a label name with no comma or control character. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |

## overlap

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `overlap.enabled` | boolean | `true` | Whether the overlap gate is on; `false` lifts existing overlap holds when the gate next runs. Per repository override: `repositories.<project>.overlap.enabled`. A non-boolean value falls through to the global value and never disables the gate. | `bin/projects.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `overlap.ignore` | list of strings | `[]` | Global list of path globs that never cause an overlap hold. Global only: a per-repository `overlap.ignore` is not read and the validator warns about it. | `bin/overlap.sh`, `bin/projects.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |

## linear

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `linear.workspace` | string | empty when absent; the example ships `<linear-workspace-slug>` | The Linear workspace slug. `setup/init.sh add-repo` checks it matches and upgrade reads it back; no sweep or stage script reads it. | `setup/init.sh` | no |
| `linear.teams` | list of strings | no script fallback; the example ships `["<TEAM>"]` | The Linear team keys the projects belong to. The first entry is the fallback team for a repository without its own `team`. | `bin/lib.sh`, `bin/status.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `linear.projects` | list of strings | no script fallback; the example ships `["<Project Name>"]` | The Linear project names the factory serves; the validator requires them to match the `repositories` keys. | `bin/lib.sh`, `bin/status.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `linear.excludedProjects` | list of strings | `[]` when absent; the example ships `["<Project the factory must never touch>"]` | Linear projects the factory must never touch. | `bin/idea-project-prepare.sh`, `bin/projects.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes (warn) |
| `linear.eligibleStates` | list of strings | no script fallback in `prechecks/precheck-intake.sh` and `setup/doctor.sh` (the validator requires it); `bin/lib.sh` falls back to `Todo`; the example ships `["Todo"]` | The Linear states intake picks tickets from. The first entry is also the state a reset claim returns to. | `bin/lib.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `linear.claimState` | string | `In Progress` | The Linear workflow state a claimed ticket moves to; `setup/doctor.sh` checks the state exists and `bin/remediate.sh` sets it when restarting a released claim. | `bin/remediate.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `linear.requiredLabels` | list of strings | no script fallback; the example ships `["agent-ready"]` | Labels the example says intake should require, while `prechecks/precheck-intake.sh` hardcodes `agent-ready` instead. No script reads this. | No script reads this. | no |
| `linear.excludedLabels` | list of strings | no script fallback; the example ships `["needs-human", "plan-approval-required", "aspirational", "security", "idea", "spec-ready"]` | The Linear labels that block intake, such as `needs-human` and `plan-approval-required`. | `prechecks/precheck-intake.sh`, `setup/validate-policy.sh` | yes (warn) |
| `linear.assignee` | string | `me` | Which Linear assignee intake accepts, where `me` means only issues assigned to the owner. | `prechecks/precheck-intake.sh` | no |
| `linear.assigneeNote` | string | no script fallback; the example ships `Example note` | A free note in the example explaining the `linear.assignee` values. No script reads this. | No script reads this. | no |
| `linear.minPriority` | number (integer) | no script fallback; the example ships `0` | The lowest priority intake would consider in the original design. No script reads this. | No script reads this. | no |
| `linear.order` | list of strings | no script fallback; the example ships `["priority", "dependencies", "createdAt"]` | The ticket order intended by the original design; the playbook orders by priority, then createdAt and dependencies. No script reads this. | No script reads this. | no |
| `linear.onlyIssues` | list of strings | `[]` | A test allowlist of ticket keys; when non-empty, intake only considers these tickets. | `prechecks/precheck-intake.sh`, `setup/validate-policy.sh` | yes |
| `linear.excludedTitlePrefixes` | list of strings | `[]` when absent; the example ships `["[TEST] or any prefix that marks throwaway tickets"]` | Title prefixes that mark throwaway tickets intake never claims and the event guard leaves alone. | `bin/event-guard.sh`, `prechecks/precheck-intake.sh`, `setup/validate-policy.sh` | yes (warn) |

## repositories

Every key in this section is per repository: the full path is `repositories.<project>.<key>`, where `<project>` is a key under `repositories` and a Linear project name.

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `repositories.<project>.forge` | string | `github` | The forge for this repository, `github` or `gitlab`. | `bin/lib.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `prechecks/precheck-health.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.host` | string | `gitlab.com` | The GitLab hostname for a GitLab repository. | `bin/lib.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `prechecks/precheck-health.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.project` | string | empty when absent; required for GitLab | The GitLab project path under `host`, nested groups allowed and never a full URL; required for a GitLab repository. | `bin/lib.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `prechecks/precheck-health.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.path` | string | no script fallback; the example ships `~/Code/<repo-checkout>` | The local checkout path of the repository; a leading tilde is expanded. | `bin/lib.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.github` | string | no script fallback; the example ships `<github-owner>/<repo>` | The GitHub repository as `owner/repo` for a GitHub repository. | `bin/lib.sh`, `bin/projects.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `prechecks/precheck-health.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.baseBranch` | string | no script fallback; the example ships `main` | The base branch the factory branches from, diffs against and merges into. | `bin/lib.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.slug` | string | derived from the repository name when absent; the example ships `<project-slug>` | The lowercase slug used in claim, lock and state paths; defaults to the lowercase repository name. | `bin/lib.sh`, `bin/status.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.team` | string | `linear.teams[0]` when absent; the example ships `<TEAM>` | The Linear team key for this repository; defaults to the first `linear.teams` entry. | `bin/lib.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.checksRe` | string | empty when absent; the example ships `<CHECKS_RE>` | The regex of CI check names the merge queue waits for; every matching check must pass. | `bin/lib.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.requiredCheckCount` | number (integer) | follows `merge.requiredCheckCount`, then `2`; the example ships `2` | How many matching CI checks must exist and pass; defaults to `merge.requiredCheckCount`, then 2. | `bin/lib.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.allowBotMerge` | boolean | follows `merge.allowBotMerge` when absent; the example ships `false` | Per-repository bot merge switch; a missing value follows `merge.allowBotMerge` and both must allow a merge. A repository can be stricter than the global switch, never looser. | `bin/lib.sh`, `bin/settings.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.allowBotMergeLocked` | boolean | `false` | Stops `bin/settings.sh set` from changing this repository's `allowBotMerge` while true; `bin/merge.sh` still reads `allowBotMerge`. Requires an explicit `allowBotMerge` false on the same repository. | `bin/settings.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.batch` | object | follows `merge.batch` when absent; no batch when that is absent too | Per-repository batch merge settings; replaces the whole global `merge.batch` object when present. | `bin/lib.sh`, `bin/approvals.sh`, `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.batch.enabled` | boolean | follows the effective batch object; required boolean when `batch` is present | Turns batch merging on or off for this repository; still ineffective while its base branch requires up to date branches. | `bin/lib.sh`, `bin/approvals.sh`, `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.batch.maxSize` | number (integer) | follows the effective batch object; at least 2 when `batch` is present | Most approved pull requests one batch takes for this repository; missing or invalid values fall back to 5 in `bin/merge-batch.sh`. | `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.batch.checksRe` | string | follows the repository `checksRe` when absent | Optional non-empty required check regex used only for this repository's batch branch check wait. | `bin/merge-batch.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.batch.requiredCheckCount` | number (integer) | follows the repository `requiredCheckCount` when absent | Optional count of required checks, at least 1, used only for this repository's batch branch check wait. | `bin/merge-batch.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.preMergeStatus` | string | `empty (no gate)` | Optional commit status context that must pass on the exact commit being merged; absent or empty means no gate. The label in `preMergeStatusLabel` starts the run, and `bin/merge.sh` waits for the status on the head after updating from base. | `bin/lib.sh`, `bin/merge.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.preMergeStatusLabel` | string | `ci: macos` | Optional pull request label that starts the `preMergeStatus` run; `bin/merge.sh` removes it when present and adds it again so the labeled event starts a fresh run. | `bin/lib.sh`, `bin/merge.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.preMergeStatusWaitMinutes` | number (integer) | `180` | Optional total wait in minutes for the `preMergeStatus` commit status to pass after the run is requested; a status that stays pending for half the wait is restarted once by removing and re-adding the label. | `bin/lib.sh`, `bin/merge.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.stages.skip` | list of strings | follows `stages.skip` when absent; the example ships `[]` | Per-repository override of `stages.skip`; an empty list switches both skippable stages back on. | `bin/lib.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.mergeMode` | string | follows `merge.mode`, then `auto` | Per-repository override of `merge.mode`, `auto` or `onApproval`. | `bin/lib.sh`, `bin/settings.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.testCommands` | list of strings | `[]` | List of local check commands shown in stage prompts. | `bin/stage.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.prTitleRule` | string | `Conventional Commits` | Text shown in stage prompts for pull request titles. | `bin/stage.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.prScreenshots` | string | follows `prScreenshots`, then `off` | Per-repository override of `prScreenshots`, one of `off`, `ui-only` or `always`. | `bin/pr-shots.sh`, `bin/pr.sh`, `bin/settings.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.draftDuringQa` | boolean | `false` | GitHub only: opens a draft pull request after the developer finishes, keeps it draft while QA runs, and marks it ready with the final body after QA passes; when false, or on GitLab, behavior is unchanged and `bin/pr.sh --draft` refuses. | `bin/lib.sh`, `bin/pr.sh`, `bin/remediate.sh`, `bin/recover.sh`, `bin/watchdog.sh`, `bin/cleanup.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.reviewWait` | object | follows `merge.reviewWait` when absent; unset otherwise | Per-repository override of `merge.reviewWait` that wins over the global value; ignored on GitLab like the global setting. | `bin/lib.sh`, `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.reviewWait.checks` | list of strings | `none (waits for no checks); required non-empty when reviewWait is set` | CI check names that must finish on the head for this repository's review wait before it settles; a check with a pending replacement is not complete. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.reviewWait.bots` | list of strings | `none (waits for no bots); required non-empty when reviewWait is set` | Review bot accounts that must review the head or report completion by comment for this repository's review wait before it settles. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.reviewWait.maxMinutes` | number (integer) | `20` | Minutes from the head push, or first observation when the push time is unreadable, to wait for the listed checks and bots before parking for this repository. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.overlap.enabled` | boolean | follows `overlap.enabled`, then `true` | Per-repository override of the overlap gate switch when it is a real boolean. A non-boolean value falls through to the global value. | `bin/projects.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `repositories.<project>.approval.command` | string | follows `merge.approval.commandByForge`, then `merge.approval.command`, then the forge default | Optional per-repository approval comment command, checked before the per-forge and global commands. | `bin/lib.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |

## review

`review` is global only and has no per-repository override. Short review after approval is off until `review.shortReview.enabled` is true. When enabled, a small change after an approved commit may be reviewed as a short review of the difference since that approved commit and the code it touches, provided there is no open blocking finding, history is not rewritten, the range is a linear change or a clean base merge only, every changed file is classifiable, and the changed code line count is strictly below `review.shortReview.maxChangedLines`. Workflows, permission changes, secrets, migrations and any unclassified or unreadable file fall back to a full review.

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `review.shortReview.enabled` | boolean | `false` | Turns on short reviews after an approval; while false, absent or unreadable every review is full. | `bin/lib.sh`, `bin/review-scope.sh`, `bin/review-trial.sh`, `bin/validate-policy.sh` | yes |
| `review.shortReview.maxChangedLines` | number (integer) | `100` | The strict upper limit on changed code lines (added plus removed) for a short review; documentation and image files do not count, files in neither the code list nor the skip list force a full review, and a base merge only range has zero lines. Global only. | `bin/lib.sh`, `bin/review-scope.sh`, `bin/validate-policy.sh` | yes |
| `review.shortReview.trialCount` | number (integer) | `10` | How many short reviews factory wide run with a companion full review alongside before a short review is used alone; held short verdicts count only when the companion completes and discarded ones never count. Global only. | `bin/lib.sh`, `bin/review-trial.sh`, `bin/validate-policy.sh` | yes |

## limits

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `limits.maxConcurrentImplementations` | number (integer) | `3 in the example; scripts fall back to 5` | The maximum number of active implementation claims that can progress at once. | `bin/recover.sh`, `bin/release-holds.sh`, `bin/remediate.sh`, `bin/settings.sh`, `bin/status.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `limits.maxHeldClaims` | number (integer) | `10` | The maximum number of held claims parked with `onHold` true across all projects. | `bin/status.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `limits.hours` | string | no script fallback; the example ships `24/7` | The working hours during which sweeps would run in the original design. No script reads this. | No script reads this. | no |
| `limits.maxRemediationAttempts` | number (integer) | `3` | How many PR Maintenance fix rounds for real problems (failed checks, open blocking review findings, open review threads, changes requested, stale review or approval, or an unreadable review record) a pull request gets before the claim is released with `needs-human`; clash-only base branch repair rounds do not count against this limit; after two non-conflict fix rounds the read-only root-cause step runs on `models.escalation` without charging this counter, and two root-cause tries without a written note ask the owner with the existing real-round limit values. | `bin/lib.sh`, `bin/recover.sh`, `bin/remediate.sh`, `bin/settings.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `limits.maxClashRounds` | number (integer) | `10` | How many base branch clash repair rounds one pull request may use before the owner is asked; a clash-only round does not count against `limits.maxRemediationAttempts`, while a conflict-only round with an open blocking review finding while the latest recorded review round is not APPROVED, an empty rounds list with an open blocking finding, an unreadable review record, an unresolved review thread or an outstanding changes-requested review counts as a real problem, and a missing or invalid value falls back to 10. | `bin/lib.sh`, `bin/recover.sh`, `bin/remediate.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `limits.maxConcurrentChecks` | number (integer) | `4 in the example and fallback` | The maximum number of local checks the factory runs at once across all workspaces and stages; every check takes one place in the shared queue under state/checks, e2e runs are exclusive, a missing, invalid or unreadable value falls back to 4, and lowering the limit stops no running check. | `bin/lib.sh`, `bin/with-check.sh`, `bin/validate-policy.sh`, `setup/report.sh` | yes |
| `limits.maxContextTokens` | number (integer) | `200000` | The size limit in tokens for the latest step context of each worker run and each Factory Lead chat; `bin/context-size.sh` only measures against it today, and nothing stops, restarts or compacts a run, while the validator warns below 100000. | `bin/context-size.sh`, `setup/validate-policy.sh` | yes |
| `limits.stageTimeoutMinutes` | number (integer) | `45` | How long a claim can sit in one stage without progress before the watchdog treats it as stuck; a live worker with recent activity is kept past it until the hard cap. | `bin/recover.sh`, `bin/status.sh`, `bin/watchdog.sh`, `setup/validate-policy.sh` | yes |
| `limits.ciWaitMaxMinutes` | number (integer) | `60` | How many minutes pending CI checks keep a claim alive before the watchdog can time it out. | `bin/recover.sh`, `bin/status.sh`, `bin/watchdog.sh`, `setup/validate-policy.sh` | yes |
| `limits.workerSilenceMinutes` | number (integer) | `30` | How long a live worker may go without observed activity before the watchdog stops it and releases its claim. | `bin/watchdog.sh`, `setup/validate-policy.sh` | yes |
| `limits.workerHardCapMinutes` | number (integer) | `180` | The hard cap in minutes on a claim without progress in one stage; the watchdog releases the claim past it however live its worker and overrides the fresh-push and pending-CI exemptions. | `bin/watchdog.sh`, `setup/validate-policy.sh` | yes |
| `limits.maxReviewRounds` | number (integer) | `3` | How many `CHANGES_REQUESTED` verdicts on one pull request start a review round before the loop stops and raises one owner question unless `limits.autoExtraReviewRounds` allows extra rounds; values below 1 are clamped to 1. | `bin/findings.sh` | no |
| `limits.autoExtraReviewRounds` | number (integer) | `0` | How many more fix rounds may start without an owner question after `limits.maxReviewRounds` changes-requested rounds; a whole number of at least 0, and any other value (negative, fractional, text, boolean or null) is read as 0. Above 0 an owner-choice marker or fix report owner choice stops and asks at any round (check stops at once) and an APPROVED review never stops, while with the key missing or 0 the behaviour and question text stay as before without a reason line; an owner-choice stop below the round limit uses a neutral first sentence and STOP line, a repeated finding takes the marker of its newest line and a line without it means no owner choice, and the owner-choice reason joins findings with ", " in jq without changing the owner text. An extra round requires an open factory review finding from the latest changes-requested review, treats an unresolved review thread or a person's change request next to the findings as a non-review blocker that stays a real-problem round, reads required checks at every stage with a failed or unreadable read kept a real-problem round, charges `extraReviewRounds` (only fix rounds actually started) and not `limits.maxRemediationAttempts` when open review findings are the only blocker, can also be started and recorded as the review kind by `bin/run.sh <KEY> fix` through the same shared eligibility test, moves a finished extra round on to review even on its last budget, and counts lost review worker or merge rerun continuations in `extraReviewRetries` (reset to 0 by a new extra round) with `bin/recover.sh` releasing and asking at `limits.maxRemediationAttempts` naming retries instead of used-up review rounds; a finding blocking in three changes-requested reviews (only blocking rounds count, even before limits.maxReviewRounds is reached) or a used-up budget still stops and asks, and the documentation suggests 6 for this factory while the shipped value stays 0. | `bin/findings.sh`, `bin/lib.sh`, `bin/remediate.sh`, `bin/recover.sh`, `bin/run.sh`, `setup/report.sh`, `setup/validate-policy.sh` | yes (warn) |

## heldAnswers

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `heldAnswers.ownerOnlyTopics` | list of strings | `merge, approval, secret, security, delete, cost, money, model, limit, production, priority, priorities, choice, choices, alternative, alternatives` | Words that mark a held triage question as owner-only so it goes straight to the owner instead of the Architect. | `bin/held-answer.sh`, `setup/validate-policy.sh` | yes |

## reconciliation

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `reconciliation.intakeEveryMinutes` | number (integer) | no script fallback; the example ships `15` | A minute interval between intake sweeps in the original design. The Orca automation sets the sweep schedule, so changing this does not change it. No script reads this. | No script reads this. | no |
| `reconciliation.healthEveryMinutes` | number (integer) | no script fallback; the example ships `60` | A minute interval between health sweeps in the original design. The Orca automation sets the sweep schedule, so changing this does not change it. No script reads this. | No script reads this. | no |

## models

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `models.factory-lead` | list of strings | no script fallback; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the Factory Lead bot. The Orca app bot model is the setting actually used; the validator checks the list. | `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.architect` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the architect stage worker, first choice then failover. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.spec-validator` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the spec stage worker. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.developer` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the dev stage worker, first choice then failover. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.qa-validator` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the qa stage worker, first choice then failover. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.code-reviewer` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the review stage worker; the bot route also rejects a Code Reviewer reply from a model outside this list. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/review-stage.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.pr-maintenance` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the fix stage worker, first choice then failover. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/remediate.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.triage` | list of strings | empty when absent; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the triage stage worker, first choice then failover. | `bin/lib.sh`, `bin/recover.sh`, `bin/release-holds.sh`, `bin/status.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |
| `models.escalation` | list of strings | no script fallback; the example ships `<provider>/<model-id>, <provider>/<fallback-model-id>` | Ordered model ids for the one-time escalation after a stage fails twice and for the root-cause step after two non-conflict fix rounds on a pull request, which `bin/run.sh` starts from this list; the validator checks the list and the Factory Lead follows it from the playbook. | `bin/run.sh`, `setup/setup.sh`, `setup/validate-policy.sh` | yes |

## promptCache

`promptCache` is the switchable prompt cache time per role, allowed values `5m` and `1h`, default `1h`.
Nothing uses it yet: `orca orchestration worker-start` has no per-worker environment option and a computer-wide setting is not allowed because it would also change Factory Lead and other work, so every worker and bot stays on `1h`.
It is global only and has no per-repository override.
Set a role back to `1h` or remove it to switch it back.

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `promptCache.note` | string | no script fallback; the example ships a note describing the chosen roles and why nothing uses the setting yet | A free note recording the seven roles chosen for the five-minute cache once Orca can pass the setting to one worker, and why nothing uses it yet. No script reads this. | No script reads this. | no |
| `promptCache.ttl.architect` | string | `1h` | Prompt cache time for the Architect stage worker (planning), `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.idea-design` | string | `1h` | Prompt cache time for the Idea lane design worker (planning), `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.spec-validator` | string | `1h` | Prompt cache time for the Spec stage worker (plan check), `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.idea-criteria` | string | `1h` | Prompt cache time for the Idea lane criteria worker (plan check), `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.scoring-judge` | string | `1h` | Prompt cache time for every scoring judge worker started by `bin/score-pr.sh` (scoring), `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.code-reviewer-bot` | string | `1h` | Prompt cache time for the standing Code Reviewer bot, not the review stage worker, `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `promptCache.ttl.architect-bot` | string | `1h` | Prompt cache time for the standing Architect bot, not the architect stage worker, `5m` or `1h`; absent or invalid reads as `1h`. No worker launch uses it yet. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |

## prComments

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `prComments.signature` | string | no script fallback; the example ships `Authored by AI` | The intended signature line for factory comments; the scripts hardcode `Authored by AI` instead. No script reads this. | No script reads this. | no |
| `prComments.noEmDashes` | boolean | no script fallback; the example ships `true` | The intended no-dash rule for posted comments; the shims and scripts always rewrite or refuse dashes regardless. No script reads this. | No script reads this. | no |

## merge

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `merge.humanApprovalRequired` | boolean | no script fallback; the example ships `true` | A leftover flag from an earlier approval design; `merge.mode` and `merge.allowBotMerge` control approval now. No script reads this. | No script reads this. | no |
| `merge.allowBotMerge` | boolean | `false` | The global switch that lets bots merge; bot merges are off by default, and a repository `allowBotMerge` must also allow them. | `bin/approvals.sh`, `bin/lib.sh`, `bin/merge.sh`, `bin/settings.sh`, `bin/status.sh`, `prechecks/precheck-approvals.sh`, `setup/doctor.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `merge.method` | string | no script fallback; the example ships `squash`, and the validator requires `squash` | The merge method; the validator requires `squash` and the forge layer always squash merges. | `setup/validate-policy.sh` | yes |
| `merge.requires` | list of strings | no script fallback; the example ships seven conditions in the template | The list of conditions a merge must meet; the validator requires a non-empty list, while `bin/merge.sh` hardcodes the condition checks. | `setup/validate-policy.sh` | yes |
| `merge.approvedByUser` | string | no script fallback; the example ships `<yyyy-mm-dd, only when allowBotMerge is true>` | The date the owner approved bot merging; the validator warns while it is a placeholder when bots may merge. | `setup/validate-policy.sh` | yes (warn) |
| `merge.mode` | string | `onApproval` in the example; scripts fall back to `auto` | Whether a green, reviewed pull request merges as soon as every rule holds (`auto`) or waits for owner approval (`onApproval`). `bin/lib.sh` falls back to `auto` if the key is missing. Per repository override: `repositories.<project>.mergeMode`. | `bin/lib.sh`, `bin/settings.sh`, `bin/status.sh`, `setup/init.sh`, `setup/validate-policy.sh` | yes |
| `merge.requiredCheckCount` | number (integer) | `2` | The minimum number of matching required checks that must pass before a merge; repository `requiredCheckCount` overrides it. | `bin/lib.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.ciTotalWaitMaxMinutes` | number (integer) | `60` | Optional total minute limit on the merge queue's wait for required CI checks, including time jobs spend queued; missing or invalid values fall back to 60 and the validator warns when it exceeds `limits.ciWaitMaxMinutes`. | `bin/lib.sh`, `setup/validate-policy.sh` | yes |
| `merge.reviewWait` | object | `unset` | Optional object with `checks`, `bots` and `maxMinutes` that makes `bin/merge.sh` wait for automated reviews before parking a pull request for owner approval. It runs only on that parking step, is GitHub only and is ignored on GitLab with a log line, and a per-repository `reviewWait` wins. | `bin/lib.sh`, `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.reviewWait.checks` | list of strings | `none (waits for no checks); required non-empty when reviewWait is set` | CI check names that must finish on the head before the review wait settles; a check with a pending replacement is not complete. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.reviewWait.bots` | list of strings | `none (waits for no bots); required non-empty when reviewWait is set` | Review bot accounts that must review the head or report completion by comment before the review wait settles. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.reviewWait.maxMinutes` | number (integer) | `20` | Minutes from the head push, or first observation when the push time is unreadable, to wait for the listed checks and bots before parking. | `bin/merge.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.queue.maxPassOvers` | number (integer) | `3` | Optional limit on how many times a waiting pull request may be passed over before the merge queue picks it next; absent, non-numeric or non-positive values fall back to 3. | `bin/merge-queue.sh`, `bin/merge.sh`, `setup/validate-policy.sh` | yes |
| `merge.batch` | object | no batch (off) when absent; the example ships `{"enabled": false, "maxSize": 5}` | Optional batch merge settings for approved pull requests of one repository; the whole object under `repositories.<project>.batch` replaces it. Off by default and GitHub only. | `bin/lib.sh`, `bin/approvals.sh`, `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.batch.enabled` | boolean | `false` in the example | Turns batch merging on for repositories that do not override `batch`; stays ineffective while the base branch still requires branches to be up to date. | `bin/lib.sh`, `bin/approvals.sh`, `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.batch.maxSize` | number (integer) | `5` in the example; missing or invalid values fall back to 5 in `bin/merge-batch.sh` | Most approved pull requests one batch takes, at least 2; candidates beyond the cap wait for the normal single path. | `bin/merge-batch.sh`, `setup/doctor.sh`, `setup/validate-policy.sh` | yes |
| `merge.batch.checksRe` | string | follows the repository `checksRe` when absent | Optional non-empty required check regex used only for the batch branch check wait, for checks such as `PR title` that only a pull request can report. | `bin/merge-batch.sh`, `setup/validate-policy.sh` | yes |
| `merge.batch.requiredCheckCount` | number (integer) | follows the repository `requiredCheckCount` when absent | Optional count of required checks, at least 1, used only for the batch branch check wait. | `bin/merge-batch.sh`, `setup/validate-policy.sh` | yes |
| `merge.approval.awaitingLabel` | string | `awaiting-merge-approval` | The pull request label Factory Lead adds while a pull request waits for owner approval. | `bin/lib.sh`, `bin/merge.sh`, `prechecks/precheck-health.sh` | no |
| `merge.approval.approvedLabel` | string | `merge-approved` | The pull request label that signals owner approval. | `bin/approval.sh`, `bin/lib.sh`, `bin/merge.sh`, `bin/status.sh` | no |
| `merge.approval.command` | string | `/merge` on GitHub, `factory-approve` on GitLab (the example ships `/merge`) | The exact comment the owner can post instead of the approved label to approve a merge; GitLab falls back to `factory-approve` and refuses a quick action starting with `/`. | `bin/lib.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `merge.approval.commandByForge` | object | `none` | Optional per-forge approval comment commands keyed by `github` or `gitlab`, checked before `merge.approval.command`. | `bin/lib.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `merge.approval.commandByForge.<forge>` | string | none (falls back to `merge.approval.command`, then the forge default) | The approval comment command for one forge key, `github` or `gitlab`; a GitLab command starting with `/` is replaced by `factory-approve`. | `bin/lib.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes |
| `merge.approval.ticketLabels.forceApproval` | string | `merge-approval-required` | The ticket label that forces `onApproval` mode and wins when both ticket labels are present. | `bin/lib.sh` | no |
| `merge.approval.ticketLabels.forceAuto` | string | `auto-merge-ok` | The ticket label that forces `auto` mode when `forceApproval` is absent. | `bin/lib.sh` | no |

## watch

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `watch.enabled` | boolean | `false` | Turns on watched pull request settings; `bin/approvals.sh` ensures the watch label exists when true, `bin/event-guard.sh` allows a labelled pull request, and `bin/post-merge-check.sh` lists conflicted watch-labelled pull requests. No sweep updates watched pull requests yet. | `bin/approvals.sh`, `bin/event-guard.sh`, `bin/lib.sh`, `bin/post-merge-check.sh`, `setup/validate-policy.sh` | yes |
| `watch.label` | string | `factory-watch` | The forge label for watched pull requests, which never allows a merge. | `bin/approvals.sh`, `bin/event-guard.sh`, `bin/lib.sh`, `bin/post-merge-check.sh`, `setup/validate-policy.sh` | yes |
| `watch.stateDir` | string | `state/watch` | The relative state folder under `~/.orca/software-factory` that holds one file per watched pull request. | `bin/lib.sh`, `bin/post-merge-check.sh`, `setup/validate-policy.sh` | yes |
| `watch.note` | string | no script fallback; the example ships `Example description` | A free note in the example explaining what the watch settings do and that no sweep acts on a watched pull request yet. No script reads this. | No script reads this. | no |

## stageRouting

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `stageRouting.codeReviewer` | string | no script fallback; the example ships `worker` | Chooses whether code review runs as a `worker` or the Code Reviewer `bot`; the Factory Lead follows it from the playbook. No script reads this. | No script reads this. | no |
| `stageRouting.codeReviewerBot` | string | `Code Reviewer` | The Orca bot name the bot review route messages. | `bin/review-stage.sh` | no |
| `stageRouting.botReplyTimeoutMinutes` | number (integer) | `10` | How many minutes the Code Reviewer bot gets to reply before the review falls back to a worker, from 3 to 30. | `bin/lib.sh`, `bin/recover.sh`, `bin/remediate.sh`, `bin/review-stage.sh`, `bin/status.sh`, `prechecks/precheck-health.sh`, `setup/validate-policy.sh` | yes |

## ideas

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `ideas.enabled` | boolean | `false` | Turns on the idea lane sweep; off by default. | `bin/idea-list.sh`, `bin/idea-project-prepare.sh`, `bin/idea-project-verify.sh`, `prechecks/precheck-ideas.sh` | no |
| `ideas.labels.idea` | string | `idea` | The Linear label that marks a ticket as an idea for the idea lane. | `bin/idea-create.sh`, `bin/idea-list.sh`, `bin/idea-post.sh` | no |
| `ideas.labels.specReady` | string | `spec-ready` | The Linear label set on an idea after the spec and split are posted. | `bin/idea-list.sh`, `bin/idea-post.sh`, `bin/idea-split.sh` | no |
| `ideas.labels.approveSplit` | string | `approve-split` | The Linear label the owner adds to approve creating child tickets from an idea. | `bin/idea-list.sh`, `bin/idea-post.sh`, `bin/idea-split.sh` | no |
| `ideas.labels.approveProject` | string | `approve-project` | The Linear label the owner adds to approve creating a Linear project from an idea. | `bin/idea-list.sh`, `bin/idea-post.sh`, `bin/idea-project-verify.sh`, `bin/idea-split.sh` | no |
| `ideas.labels.childPlanLabel` | string | `plan-approval-required` | The label put on idea-lane child tickets that blocks intake until the owner removes it. | `bin/idea-project-verify.sh`, `bin/idea-split.sh` | no |
| `ideas.labels.needsRevision` | string | `needs-revision` | The Linear label the owner adds to ask for a revised idea spec; the revision sweep removes it after posting. | `bin/idea-list.sh`, `bin/idea-revise-post.sh`, `setup/validate-policy.sh` | yes |
| `ideas.maxPerSweep` | number (integer) | `2` | The most ideas the idea sweep handles in one run. | `bin/idea-list.sh` | no |
| `ideas.maxRevisions` | number (integer) | `3` | The most revision rounds one idea may take before the owner takes over with needs-human. | `bin/idea-revise.sh`, `bin/idea-revise-post.sh`, `setup/validate-policy.sh` | yes |
| `ideas.childState` | string | `Todo` | The Linear state new tickets created by the idea lane start in. | `bin/idea-project-verify.sh`, `bin/idea-split.sh` | no |
| `ideas.models.design` | list of strings | no script fallback; the example ships `<provider>/<architect-model-id>, <provider>/<architect-fallback-model-id>` | Ordered model ids for the idea lane design pass, normally the Architect model first. | `bin/idea-run.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes (warn) |
| `ideas.models.criteria` | list of strings | no script fallback; the example ships `<provider>/<spec-validator-model-id>, <provider>/<spec-validator-fallback-model-id>` | Ordered model ids for the idea lane criteria pass, normally the Spec Validator model first. | `bin/idea-run.sh`, `bin/status.sh`, `setup/validate-policy.sh` | yes (warn) |
| `ideas.output` | string | no script fallback; the example ships `Example description` | A free note in the example describing what the idea lane posts to Linear. No script reads this. | No script reads this. | no |

## modelNotes

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `modelNotes.architect` | string | no script fallback; the example ships `Example free text` | Free text for marking a trial model and saying how it will be judged. No script reads this. | No script reads this. | no |

## scoring

| Key | Type | Default | What it does | Read by | Validated |
| --- | --- | --- | --- | --- | --- |
| `scoring.enabled` | boolean | `false` | Turns on the advisory background scorer after a merge for listed repositories, off by default. | `bin/finish.sh`, `setup/validate-policy.sh` | yes |
| `scoring.combineSessions` | boolean | `false` | Sends `scope-adherence` and `test-and-migration-quality` to one judge session with one copy of the evidence when `true`; absent or any value other than JSON `true` means separate sessions. | `bin/score-pr.sh`, `setup/validate-policy.sh` | yes |
| `scoring.repositories` | list of strings | `[]` | The repository names whose merges trigger the background scorer; each must match a key under `repositories`. | `bin/finish.sh`, `setup/validate-policy.sh` | yes |
| `scoring.note` | string | no script fallback; the example ships `Example description` | A free note in the example describing how scoring families and `judgeFor` work. No script reads this. | No script reads this. | no |
| `scoring.families.<family>` | list of strings | built-in default families when `families` and `judgeFor` are both empty; the example ships a placeholder map | Maps a model family name to substrings of model ids used by `bin/score-pr.sh`; a model belongs to the one family whose substring it contains. | `bin/score-pr.sh` | no |
| `scoring.judgeFor.<family>` | string | built-in default judge mapping when `families` and `judgeFor` are both empty; the example ships a placeholder map | Maps a builder family to a judge model from another family, used by `bin/score-pr.sh`; the judge must still be allowed by `scoring.judgeModels` when that list is set. | `bin/score-pr.sh`, `setup/validate-policy.sh` | yes (warn) |
| `scoring.judgeModels` | list of strings | `follows the values in scoring.judgeFor, or claude-agent/claude-sonnet-5 and opencode-go/deepseek-v4.1-flash when that mapping is absent` | Optional list of model ids allowed as scoring judges for `bin/score-pr.sh`; a judge must still belong to a different known family than the builder and never come from a provider in `forbiddenProviders`. | `bin/score-pr.sh`, `setup/validate-policy.sh` | yes |

## Override order

Each row states the resolution order for a setting that can be set globally and per repository.

| Key | Order |
| --- | --- |
| `prScreenshots` | `repositories.<project>.prScreenshots` when present, then global `prScreenshots`, then `off`. A value other than `off`, `ui-only` or `always` is treated as `off` by `bin/pr.sh` and `bin/pr-shots.sh`. |
| `merge.mode` | Ticket labels first: `merge.approval.ticketLabels.forceApproval` forces `onApproval` and wins over `forceAuto`; otherwise `repositories.<project>.mergeMode` when present, then global `merge.mode`, then `auto` in `bin/lib.sh` (`effective_mode`). If the ticket labels cannot be read it fails safe to `onApproval`. |
| `merge.allowBotMerge` | Both must allow: global `merge.allowBotMerge` must be true and `repositories.<project>.allowBotMerge` must be missing or true. A repository value of false turns merging off, an invalid repository value means no merge, and a repository can only be stricter than the global switch, never looser (`allow_bot_merge` in `bin/lib.sh`). |
| `merge.requiredCheckCount` | `repositories.<project>.requiredCheckCount` when present, then global `merge.requiredCheckCount`, then `2` (`bin/lib.sh`, `setup/doctor.sh`). |
| `merge.reviewWait` | The whole object in `repositories.<project>.reviewWait` when present, otherwise global `merge.reviewWait`; the per-repository object wins and its subkeys are not merged with the global object (`review_wait` in `bin/lib.sh`). |
| `merge.batch` | The whole object in `repositories.<project>.batch` when present, otherwise global `merge.batch`; the per-repository object wins and its subkeys are not merged with the global object (`batch_config` in `bin/lib.sh`), and checksRe and requiredCheckCount inside the winning object override the repository values for the batch run only. |
| `stages.skip` | `repositories.<project>.stages.skip` when the repository's `stages` object has a `skip` key, otherwise global `stages.skip`, default none. An empty per-repository list switches both skippable stages, `triage` and `spec`, back on. The `stages.docsOnlyLabel` skip is a union with the policy list and never removes a policy skip (`resolve_skip_list` in `bin/lib.sh`). |
| `overlap.enabled` | `repositories.<project>.overlap.enabled` when it is a real boolean, otherwise global `overlap.enabled` when it is a real boolean, otherwise on (`true`); a non-boolean value falls through to the global value and never disables the gate (`overlap_enabled` in `bin/projects.sh`). `overlap.ignore` is global only; a per-repository `overlap.ignore` is not read and `setup/validate-policy.sh` warns about it. |
| `merge.approval.command` | `repositories.<project>.approval.command` when non-empty, then `merge.approval.commandByForge.<forge>` for the repository's forge, then global `merge.approval.command`, then the forge default (`/merge` on GitHub, `factory-approve` on GitLab). On GitLab any command starting with `/` is replaced by `factory-approve` (`approval_cmd` in `bin/lib.sh`). |
| `linear.teams[0]` | `repositories.<project>.team` when present, otherwise the first entry of global `linear.teams` (`linear.teams[0]`), used wherever a repository team is resolved (`bin/lib.sh`, `prechecks/precheck-intake.sh`, `setup/doctor.sh`). |

Scheduled sweep state under `state/sweeps/<kind>/` is written by `bin/sweep.sh` and read by the sweep prompts; `bin/sweep-report.sh` reads only counters, dates and identifiers from Claude and OpenCode records and `logs/factory.jsonl`.
A missing `jq` or unreadable policy makes `bin/sweep.sh` print the reason and exit 0, while a script failure, gate exit 2 twice, dead job or job past 30 minutes produces a failure report and a session.
The policy keys above keep their defaults and meanings; the script-first sweeps add `bin/sweep.sh`, `bin/eligible.sh`, `bin/intake-start.sh`, `bin/handoffs.sh` and `bin/sweep-report.sh` as readers of existing keys.
