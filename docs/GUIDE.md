# Software Factory operating guide

> Paths in this guide are the installed layout under `~/.orca/software-factory/`. In this repository `policy/intake-policy.example.json` is installed as `intake-policy.json`, `docs/PLAYBOOK.md` as `PLAYBOOK.md`, `automations/` as `prompts/` and `prechecks/` at the top level; `setup/init.sh` does the copying and fills in your project values. Anything in this guide that names a bot id, ticket, repository or check is a placeholder.

A small, file-based control plane that turns Linear tickets into merged pull requests using Orca bots and OpenCode workers. A "Factory Lead" bot claims eligible tickets, runs one worker per stage (triage, architect, spec check, developer, QA, code review), opens the PR, drives CI, merges when every rule holds, and closes the ticket. Everything the factory knows lives in one policy file, one playbook, a few shell scripts and a state folder.

It ran end to end for the first time on 2026-12-01: one test ticket and then real tickets, all merged by the factory. `docs/role-usage-notes.md` covers the whole first day (six small tickets); the other figures in this guide come from different windows of the same early use.

## Worker runs and cost

Each worker start writes one `logs/factory.jsonl` line with `event:"worker_start"`, `issue`, `stage`, `model` and `dispatch`, plus a numeric `cost` only when the provider reports one (never estimated). The merged line from `bin/finish.sh` carries `event:"merged"` and `pr`. `bin/worker-report.sh [--days N] [--json]` reads the log without writing anything and prints workers per merged pull request, per ticket and per stage, and the summed cost over lines that report one (or "cost: not reported").

`bin/status.sh --json` prints the version 1 status document defined in `docs/STATUS-JSON.md`. It is read only: it reads the policy, claim state under `state/claims` and the tail of `logs/factory.jsonl` under `~/.orca/software-factory`, plus local Orca workspace directories and read-only Orca automation and worker listings to fill `claims[].worker.live`, `claims[].workspace.name` and `sweeps[]`. It writes no factory file, removes its temporary scratch directory on exit, and makes no Linear or forge call. A failed or timed-out Orca read marks the `orca` source `failed` with message `orca not reachable` while keeping partial data, and the command still exits 0; the `linear` and `forge` sources report `not-requested` and `--remote` is refused with exit 2.

## Layout

Install it at `~/.orca/software-factory/`:

| Path | What it is |
|---|---|
| `intake-policy.json` | Source of truth: scope, labels, limits, models, merge rules. Copy `policy/intake-policy.example.json` and fill it in. |
| `PLAYBOOK.md` | The procedure the Factory Lead follows. Every sweep and event chat reads it. |
| `bin/` | Scripts: claims, locks, worker launch, PR, merge queue, finish, cleanup, watchdog, restart recovery. |
| `precheck-intake.sh`, `precheck-health.sh`, `precheck-ideas.sh`, `precheck-approvals.sh` | Cheap deterministic gates (from `prechecks/`) that decide whether an AI sweep needs to wake at all: intake counts only unclaimed, unblocked eligible tickets, health asks the real dry-run remediation scripts and inspects `factory/*` pull requests, ideas matches real work lines, and approvals wakes only for an approval signal on an awaiting claim in a covered repository. |
| `state/claims/<slug>/<KEY>/state.json` | One directory per ticket. `mkdir` is the atomic claim. |
| `state/watch/<slug>/pr-<N>.json` | One file per watched pull request, holding its own recorded state. |
| `state/locks/` | Lock directories: `pr-<slug>-<N>` (pass `pr-<N>` to `lock.sh`), global `merge-queue` and `e2e`. |
| `logs/factory.jsonl` | One JSON line per action. |

## ofs/ folder

`ofs/` describes this factory in the Open Factory Spec v0.1 format. It is documentation and a portability layer only: Orca runs the factory from `intake-policy.json`, the `SOUL.md` files, `PLAYBOOK.md` and the Orca automations, and nothing in Orca reads `ofs/`. It does not load in Warp Factories (Warp requires `v1alpha1` and rejects `0.1`). See `ofs/README.md` for what was checked and what would have to change.

## Scoring (phase 1, advisory)

`bin/score-pr.sh <PR>` scores one factory PR against the rubrics in `ofs/scorers/` (install them at `~/.orca/software-factory/scorers/`). Scores are advisory, judged by a different model family than the builder, and not yet benchmarked. A judge must be from a different known family than the builder and never from a provider in `forbiddenProviders`. The allowed judges come from `scoring.judgeModels` when that list is present; when it is absent, the values in `scoring.judgeFor` are allowed, or the script's built-in defaults when neither `scoring.families` nor `scoring.judgeFor` is set. A judge is never required to be listed in `models.spec-validator`. The script only reads GitHub and Linear and writes `logs/scores.jsonl`. Scoring is no longer manual only: when `scoring.enabled` is true and the repository's policy key is in `scoring.repositories`, `bin/finish.sh` starts the scorer in the background after the ticket is Done. Every score line names the repository in a `repo` field. A per-repository, per-PR lock and a per-rubric check of `scores.jsonl` keep a repeated finish from scoring the same rubric twice on a PR, while a later run can still fill in a missing rubric. If one scorer has no usable judge, that scorer is recorded as failed with its reason in `logs/factory.jsonl` and writes no score line, while the other scorers still run. A failing or stopped scorer is logged to `logs/factory.jsonl` (and its output goes to `logs/score-pr.log`) and changes no merge result, ticket, label or pull request. The health sweep runs `bin/score-failures.sh` and reports every merged pull request whose scoring failed, with the reason, once per pull request; the health precheck wakes for a new failure and stays quiet for one already reported. There is still no scheduled scorer sweep, and old pull requests are not scored automatically.

Scoring a missed pull request by hand: run `bin/score-pr.sh <PR>` on the merged pull request. Add `--only <scorer-slug>` to score a single rubric, and `--builder-model <model-id>` when the factory log has no builder model on record (for example a pull request the factory did not build). `--dry` prints the plan and starts no judge. A manual run appends to `logs/scores.jsonl` exactly like a background run and does not change the pull request, ticket or merge result.

There is a weekly score summary: `bin/score-summary.sh` reads `logs/scores.jsonl` without writing anything and reports trends per judge and per developer model plus the most common reasons for low scores, and the `score-summary-sweep` automation has the Factory Lead summarize it in chat on a placeholder weekly cadence.

## Watched pull requests

The top-level `watch` block in `intake-policy.json` names pull requests the factory did not open but must keep up to date with the base branch. It has three keys: `enabled` (off by default), `label` (default `factory-watch`) and `stateDir` (default `state/watch`). The label never allows a merge. Each watched pull request's own state is kept at `state/watch/<slug>/pr-<N>.json` under `~/.orca/software-factory`, and the label is created on the forge on first use. `bin/event-guard.sh` lets a pull request event chat act on a labelled pull request when watching is on. `bin/post-merge-check.sh [--dry]` checks one repository per call (set `FACTORY_PROJECT` when the policy has more than one): it covers open `factory/<TEAM>-<N>` branches from this repository (not forks), and with `watch.enabled` true watch-labelled pull requests, skips drafts, forks it cannot push to, and prints `conflict <slug> <PR> <head> <base tip>` for each conflicted pull request whose head or base branch tip changed since its last listing. It exits 0 when at least one is listed, 1 when there is nothing to do and 2 when a read failed (still printing what it found); `--dry` writes and posts nothing. A labelled, open, non-draft, conflicted fork the factory cannot push to gets one comment with a hidden marker that only counts in a comment from the factory account, and the script never pushes or updates a branch. The state file records `lastConflict` (head, base tip and time) and, for that comment, `forkCommentAt` and `forkCommentHead`; updating watched pull requests is still a later change. An older installation adds the block to its own `intake-policy.json` by hand, because `setup/init.sh upgrade` never touches the policy.

## Prerequisites and first-run checklist

Start with the master switch off. Nothing below acts on real tickets until step 9.

1. Orca installed and signed in, with the OpenCode harness working (`opencode models` lists your OpenCode ids; entries written as `claude/<model>` run in Claude Code instead, so check those against the Claude Code models Orca offers) and `gh` signed in as the repository owner with push and PR rights.
2. Linear connected (`orca linear` works) and the Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`. GitHub labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use. See [Labels](../README.md#labels) in the README for what each label means and who adds it.
3. The repository checkout added to Orca, dependencies installed once, and its CI check names noted (set `checksRe` and `requiredCheckCount` in its repository block).
4. Copy `policy/intake-policy.example.json` to `~/.orca/software-factory/intake-policy.json`, fill the placeholders, keep `"enabled": false`, `merge.allowBotMerge` false and `merge.mode` onApproval for now. Copy `bin/`, `shim/`, `prechecks/` and `PLAYBOOK.md` into `~/.orca/software-factory/`, make the scripts executable.
5. Create the ten bots (see Bot setup below), copy each `bots/<name>/SOUL.md` into its bot folder and fill the placeholders.
6. Set each bot's model in the Orca UI to the exact id in the table below.
7. Create the automations from `prompts/` (see `prompts/create-automations.sh`).
8. Create a throwaway ticket whose title starts with `[FACTORY E2E TEST]`, unassigned, with `agent-ready`. List the prefix in `linear.excludedTitlePrefixes` so intake never claims it. Dry run every script with `--dry` (`watchdog.sh`, `recover.sh`, `approvals.sh`, `release-holds.sh`), run the prechecks and read their exit codes.
9. Put the ticket in `linear.onlyIssues`, set `enabled` to true, claim it by hand, and drive one full ticket with `merge.mode` onApproval while you watch. Fix the playbook, not the ticket, when something stops it. Then clear `onlyIssues`, and only after that consider `auto`.

## Bot setup (one time, manual)

Bots are created in Orca (one per role, harness `opencode`). A bot's model is a UI setting stored by Orca; there is no CLI to change it.

See [Meet the bots](../README.md#meet-the-bots) in the README for what each bot does and how work moves between them; this guide keeps the model settings and the detailed rules.

Set these exact ids:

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
| Installer | `<provider>/<model-id>` | maintenance role for the live factory; see "Installer role" below |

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

## Installer role

The Installer bot is a maintenance role, not a pipeline stage. It carries one merged fix from this template repository into the live factory at `~/.orca/software-factory` with `bin/install-fix.sh <PR or commit>`, run from the template checkout at the merged commit. Pull requests are tested on Linux and `main` on macOS, so install only from a `main` commit whose macOS CI run passed (`gh run list --workflow CI --branch main --commit <sha>`); the script does not check this itself. Copy `bots-rendered/installer/SOUL.md` into its `~/.orca/bots/` folder like the other bots.

The owner approves each install on its Linear ticket by adding the label `install-approved`; the label `install-approval-required` blocks the install until the owner removes it. The Installer only reads Linear labels and never adds `install-approved` itself. Pass the ticket as the second argument or set `INSTALL_TICKET`; for a PR only the branch name may supply it, and the PR URL must appear in the ticket's Linear attachments. The approved head SHA is recorded in `state/install-approvals/<TICKET>.json` and a different head is refused. The command takes the atomic `install` lock for the whole run, refuses while any implementation or idea claim is active or while the merge-queue, e2e or any per-PR lock is held, and new pr-<N>, merge-queue or e2e lock acquisitions refuse while that lock is held, backs up every changed file and the prior manifest under `backups/install-<UTC-stamp>/`, applies only the installer-owned files of that fix through `setup/init.sh upgrade`, runs the template tests, dry-runs the sweeps and prechecks, and restores the backup on any failure. It prints the backup path and a one-line rollback command on success and failure. It never touches `intake-policy.json`, `logs/` or the owner's bot folders. See `PLAYBOOK.md`, "Installer role", for the full checklist.

## Merge mode choices

| Choice | Policy | What the bots do |
|---|---|---|
| auto | `merge.mode` auto, `merge.allowBotMerge` true, repository `allowBotMerge` missing or true | Squash merge once every `merge.requires` condition holds (CI green, review comment APPROVED for the latest head, no unresolved threads, no changes-requested review still standing from any reviewer other than the factory account, no conflicts, no `needs-human` or `security` label). |
| onApproval | `merge.mode` onApproval, `merge.allowBotMerge` true, repository `allowBotMerge` missing or true | Stop at a green, reviewed PR/MR (claim stage `awaiting-approval`). Merge only after the owner adds the `merge-approved` label or comments exactly `merge.approval.command` (`/merge` by default on GitHub, a plain word by default on GitLab). Approval survives base-only updates while the PR's own change keeps the same patch id, changed files, hunk count and order and file mode headers (including a new file's own mode); the @@ section context text is ignored because a base edit above the hunk can change it, and the base-window check remaps every hunk's old start line through the base's actually edited line spans in the base's own commits, even when the raw hunk headers are unchanged, to confirm it equals the new start line; with no base movement the exact hunk line numbers must also match, and a hunk moved in a file the base did not touch, or a shift not produced by the base's own edits at those positions, voids the approval. A malformed or truncated base hunk whose body line counts do not match its header is never trusted: its whole header old range is treated as edited and an overlap voids the approval. Per ticket, the Linear label `merge-approval-required` forces this and `auto-merge-ok` forces auto. |
| bots never merge | `merge.allowBotMerge` false, or repository `allowBotMerge` false | The bots open and maintain the PR and report it ready. A human merges. This is the default and needs no carve-out. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/merge-approval.dark.svg">
  <img alt="The PR is green, reviewed and waiting. The owner approves it. The factory updates the branch and checks CI, review and diff again, then either squash merges or, if the diff changed, asks for approval again." src="assets/merge-approval.light.svg" width="420">
</picture>

[Static view: what happens at merge approval](assets/merge-approval.still.svg)

Each repository under `repositories` may also set its own `allowBotMerge` (true or false). Both the global switch and the repository value must allow a merge, so a repository can be stricter than the global switch, never looser. A missing repository value follows the global switch, so existing policies work unchanged, and any unreadable or invalid value means no merge. With the global `merge.allowBotMerge` off, or the repository's own `allowBotMerge` false, the factory never merges: `bin/merge.sh` checks the policy before every merge and stops at the ready-for-approval step instead. A repository set to false still builds, reviews and readies the PR, then stops and says the owner merges by hand; `merge-approved`, `/merge` and the ticket label `auto-merge-ok` do not override it, and a policy change during the wait counts on the next check. A PR merged by hand in a forbidden repository still finishes its ticket.

Rebuild it with `bash docs/assets/build-merge-approval.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0). It regenerates the three SVGs from docs/assets/src/merge-approval.ofk.

If your global agent instructions say agents must never merge, add a narrow carve-out for the first two choices. Wording used here:

> Exception (approved by the owner on <date>): Software Factory. Bots run from ~/.orca/bots may merge a pull request in <github-owner>/<repo> only when ~/.orca/software-factory/intake-policy.json has merge.allowBotMerge true, the repository's own allowBotMerge is not false (a missing repository value follows the global switch; both must allow a merge, and an unreadable or invalid value means no merge), the policy's enabled flag is true, and every condition in merge.requires holds. Squash merges only. When the policy sets merge.mode to onApproval, or the ticket carries the Linear label merge-approval-required (and not auto-merge-ok), a bot may merge only after the owner approves by adding the PR label merge-approved or by commenting exactly /merge on the PR. Auto-merge and bypassing branch protections remain forbidden. This exception applies to nothing else.

## Forge layer

`bin/forge.sh` defines one `cr_*` ("change request") function per operation the scripts need from a Git host: view, list,
create, comment, read comments, diff, checks, labels, unresolved review threads, latest reviews per reviewer, update from base, squash merge, default
repo info, auth check, whoami. Every function returns normalised JSON (the shape is documented at the top of
`bin/forge.sh`), so a caller never sees a forge-specific field name. A repository's `forge` policy field picks the
implementation: `github` (the default, so an existing policy with no `forge` field is unchanged) or `gitlab`. Only
`bin/forge-github.sh`, `shim/gh` and `bin/nodash.sh` run `gh`; only `bin/forge-gitlab.sh`, `shim/glab` and
`bin/nodash.sh` run `glab`; everything else calls `cr_*`. `bin/score-pr.sh`, `setup/doctor.sh` and
`prechecks/precheck-health.sh` set `FORGE_READONLY=1`, which makes every write function refuse and return 99, so they
can never comment, label, merge or otherwise change a pull request or merge request.

A GitLab repository's policy entry sets `host` (the hostname, defaults to `gitlab.com`) and `project` (the path under
that host, nested groups allowed: `group/sub/project`, never a full URL). The host travels with every call, so a
`gitlab.com` repository and a self-hosted one can be used side by side, and `setup/doctor.sh` checks `glab` sign-in once
per host rather than once for the whole install; it never asks for `gh` when no repository uses GitHub, and never asks
for `glab` when none uses GitLab. Every GitLab write (`bin/forge-gitlab.sh`) goes through `glab api ENDPOINT -X METHOD
--input FILE --hostname HOST`, never a `glab mr`/`glab label` subcommand: `glab mr create` was confirmed live to
inspect the current directory's own git remotes even with `-R` given, and refuse with "none of the git remotes
configured for this repository point to a known GitLab host" when none of them do, which is exactly the folder the
Software Factory runs its scripts from (a GitHub checkout); `glab api ... --hostname` never reads local git state at
all, so nothing in this layer depends on the caller's current directory. The merge endpoint (`PUT
.../merge_requests/:iid/merge`) is always sent `squash: true` and the exact reviewed `sha`, with no
`merge_when_pipeline_succeeds` field at all (there is no auto-merge any more, now that this is a plain API call
instead of glab's own CLI, which defaulted it on in 1.134.0), to pin the merge to the commit that was reviewed, which
GitHub's `gh pr merge` already does implicitly through the merge queue's own re-checks. GitLab's `/merge` note is a
built-in quick action that
merges the request on its own, so `merge.approval.command` defaults to a plain word (`factory-approve`) on a GitLab
repository instead of GitHub's default `/merge`. The command can also be set per repository
(`repositories[name].approval.command`) or per forge (`merge.approval.commandByForge.<forge>`), checked in that
order before the policy-wide `merge.approval.command`; whichever one wins, `bin/lib.sh`'s `approval_cmd()` itself
refuses to hand a GitLab repository a command starting with `/`, falling back to `factory-approve` instead, and
`setup/validate-policy.sh` also fails a policy whose effective GitLab command would be a quick action. Every title,
description, comment body and squash message `bin/forge-gitlab.sh` posts also has every carriage return stripped
first, then a leading space added to any line that now starts with `/`: GitLab itself deletes carriage returns
before it looks for a quick action, so without stripping them first a line such as `"\r/merge"` would not look like
a quick action to this layer's own check while still being read as one by GitLab, letting quoted text from an
untrusted source (a CI log, an issue, another comment) merge the request on its own. The same text also has every em
and en dash rewritten to a plain hyphen, the same cleaning `bin/nodash.sh` does for `gh` and `orca`: `bin/forge-gitlab.sh`
does this itself, since its own writes are now raw `glab api` calls that `bin/nodash.sh` (run through `shim/glab`)
never sees text inside at all. See `setup/INSTALL.md`, "GitLab repositories", for the policy block.

GitLab's own default permissions let anyone with at least the Reporter role add a label to a merge request (GitLab's
permissions documentation lists "Merge requests: Add labels" starting at Reporter, below Developer and Maintainer),
and the `merge-approved` label alone is this bot's approval signal: on GitLab, anyone with Reporter access or above
on the project can trigger a real squash merge this way, not only someone who could push code or approve a merge
request themselves. Restrict who holds Reporter access (or above) on a project using label-based approval, or set
`merge.approval.commandByForge.gitlab` (or a per-repository `approval.command`) to a comment-based signal instead if
that is a tighter fit for the project's access model.

The GitLab side was built against the real GitLab REST API and against `glab` 1.134.0's own output, is covered by
stub tests built from that real output, and was driven end to end against a real, disposable GitLab project: a merge
request opened, commented on, labeled, rebased from its base branch (including a real conflict and its resolution),
checked through a real pipeline, reviewed, approved and squash merged through `cr_squash_merge`, with `main` and an
unrelated merge request on that project never touched; see the Status table in the README. Two choices worth knowing: "update from
base" always rebases (`PUT .../merge_requests/:iid/rebase`), because GitLab's API has no endpoint that merges the
target branch into the source branch the way GitHub's `update-branch` does, only the rebase endpoint. Because `rebase_in_progress` only
reads back reliably with `include_rebase_in_progress=true`, and `detailed_merge_status`'s `need_rebase` value does
not cover every merge method, "updated" is only reported once the polled source branch's diff base is independently
confirmed to equal the target branch's current head commit; a rebase call that fails, a status that cannot be read,
a wait that times out, or a base that still does not match is an API error for `bin/merge.sh` to retry, never
"updated". Checks come from the merge request's `head_pipeline` jobs (its merge request pipeline or its branch
pipeline, whichever GitLab attached, verified against the current head sha), matched by name against `checksRe`
exactly like GitHub check names. Both forges report every run, including duplicate names, and the merge gate counts
distinct check names: for a name with several runs it uses the newest started run (ordered by when the run began,
not when it finished), while any pending run of that name keeps
the name pending, so an older failure followed by a newer pass is a pass and an older pass with a newer pending run is
not green; a failed job is a fail even when GitLab's own `allow_failure` would let the pipeline pass, since
a required check that failed must never count as passed. One level of child (downstream) pipelines reached through
trigger jobs also counts, read from whichever project they actually live in (a child pipeline can be in another
project) with a fallback to the older bridges route on a 404 from an older GitLab; any other failure there is a real
error, never an empty "no child pipelines". A trigger (bridge) job itself also counts as a check, by its own name and
status, next to whatever jobs its child pipeline has: a trigger job can fail, or still be waiting, before its child
pipeline even exists, and that must never be invisible just because the jobs it eventually creates would be green.
Child pipelines are only ever expanded one level deep, never recursively into a grandchild pipeline.

A project with merged-results pipelines or merge trains turned on breaks this entirely: the pipeline GitLab attaches
to a merge request there runs against a synthetic merge commit, not the branch's own head, so `head_pipeline.sha`
never equals the merge request's `sha` and `cr_checks` always returns an empty list for it, which the merge gate
reads the same way it would read a repository with no CI at all. `setup/doctor.sh` warns when a GitLab repository's
project has either setting on (`cr_repo_info`'s `mergePipelines` field); there is no code fix for this today, only
the warning, so turn merged-results pipelines and merge trains off for a repository this layer merges into, or treat
`requiredCheckCount`/`FACTORY_ALLOW_NO_CHECKS` accordingly.

`glab api` has no `--jq` flag in 1.134.0, unlike `gh api`, so `bin/forge-gitlab.sh` always pipes its own output into a
separate `jq`, checking that `jq`'s own exit status too (an output `jq` cannot parse is an error, never an empty
result), and never relies on `glab api --paginate`'s own json output (which concatenates one array per page with no
separator) instead of its `ndjson` output. `_gl_get`/`_gl_get_all`, the two functions every `glab api` call goes
through, also keep `glab`'s stdout and stderr apart on a successful call (a notice `glab` itself prints to stderr,
such as an update check, is discarded rather than risking corrupting the JSON on stdout) and combine the two only to
report a failure.

Nothing here was tried on, or is shaped for, a third forge. Bitbucket, Gitea and others would need their own
`bin/forge-<name>.sh` implementing the same `cr_*` functions.

See also `docs/role-usage-notes.md` for what each role contributed in the first real runs.

## How it runs

1. **Intake sweep** (every 10 minutes) and **health sweep** (every 30 minutes) are Orca automations with the precheck scripts as gates. Event automations (CI failed, review comment, Linear issue created or moved) wake the Factory Lead as well.
2. **Claim**: eligible ticket (team, project, state Todo, label `agent-ready`, assignee per policy, no excluded label, title without an excluded prefix), under the concurrency limit on claims that can progress. A claim with `onHold` true uses no implementation slot and counts against `limits.maxHeldClaims`; the sweep stops at either cap and reports both counts (for example, `2 active, 3 held`). Claim = `bin/claimctl.sh claim <KEY>`, Linear to In Progress, a comment.
3. **Pipeline**: `bin/run.sh <KEY> <stage> <model>` starts one worker per stage in the ticket's worktree. Workers get the ticket text as untrusted data.
4. **PR**: `bin/pr.sh`. Title must follow `prTitleRule` (default Conventional Commits), body must follow the repo's PR template. `bin/pr.sh` refuses, exit 2, when the branch conflicts with or is behind the base, and nothing is pushed; `bin/review-stage.sh start` enforces the same rule before requesting a bot review, confirming branch ancestry independently on both GitHub and GitLab for every reported state except conflict, behind and unknown (conflict and behind are returned without an ancestry read, so a failing supplemental read never downgrades a definitive behind), so a behind branch is refused even when the forge reports clean, unstable, blocked, draft, has_hooks or not_approved.
5. **Merge queue**: `bin/merge.sh` merges one PR at a time: update branch, wait for the required checks on the new head, re-check every rule, squash merge, verify the result. In `onApproval` mode it stops first and waits for the owner (see Merge modes).
6. **Review record**: the factory pushes as the owner and cannot approve its own PR, so `bin/review-comment.sh` posts the code reviewer verdict, findings and QA evidence on the PR as a comment ending with "Authored by AI". `bin/merge.sh` refuses to merge a PR without that comment for the latest head (a pure branch update carries it over). Before the fix stage starts, `bin/stage.sh` lists every open review thread's id, path and line (untrusted text: never the thread's own wording) in the worker spec so the worker can recognise the ones it addresses, and says so in the spec instead of leaving the list out silently when the threads could not be read; path and line are for recognition only, since a line number drifts once a fix moves code around. After a pr-maintenance fix is pushed and before the PR goes back to review, `bin/resolve-threads.sh <KEY> <PR> --fixed <file>` resolves only the review threads the worker named as a `FIXED-THREAD: <thread id>` line each, the id only, saved to `<file>`; a changed file alone never resolves a thread. A name is the thread's id only: a line of `<file>` not starting with `FIXED-THREAD:` is ignored outright, never read as a name, and anything named that is not shaped like a thread id (a path, a `path:line`, prose) is refused and reported, making the run exit nonzero while every other named thread still resolves. A stale id matching no open thread (most often one already resolved on an earlier run) is reported as unmatched without failing the run. It never resolves a thread whose first comment is not from a bot, or is from the signed-in owner account; on GitLab bot identity is confirmed from the user's own `bot` field on the Users API, never a username suffix, and an unconfirmed identity stays open; on GitHub every review-thread page is read and a failed or truncated page resolves nothing. It also never resolves a thread with a reply from a person: the factory posts from the owner's own account, so login cannot tell the two apart, and any non-bot reply whose text, trailing whitespace trimmed, does not end with "Authored by AI" counts as a person's; a thread whose replies could not all be read (a failed read, or more reply pages than were fetched than `bin/forge-github.sh` and `bin/forge-gitlab.sh` fetch) stays open and is reported too. It posts one PR comment listing what it resolved and why, rewriting any em or en dash in the generated text, such as a filename, to a plain hyphen before the no-dash check, only when something was resolved, and exits nonzero on a failed read, resolve call or comment post, leaving the affected threads open; a failed summary comment is saved under the claim and posted on the next run, even when no thread is still open. A forge or instance with no resolve route (a GitLab 405 on the resolve call) is skipped with one log line and exit 0 after posting any summary for threads already resolved in the run; a GitLab 404 is a real failure, never a clean skip, and on GitHub every nonzero `gh` exit from the resolve call, including `gh`'s exit 4 for authentication required, is a real failure and never an unsupported skip. This is what `bin/merge.sh`'s "no unresolved review threads" rule relies on no longer needing a manual resolve.
7. **Finish**: `bin/finish.sh` sets Linear Done, comments the PR link, releases the claim, starts the background scorer for enabled repositories, backs up uncommitted workspace files to `~/.orca/software-factory/backups/`, then removes the worktree and the local and remote `factory/<KEY>` branch. A failed backup or removal is logged as `REMOVAL FAILED` and the ticket gets `needs-human`; the ticket stays Done.
8. **Health**: `bin/watchdog.sh` releases claims stuck longer than `limits.stageTimeoutMinutes` with `needs-human`; time waiting on checks that are queued or in progress is exempt only up to `limits.ciWaitMaxMinutes` (default 60) from the pull request head push (or a timer tied to the current head), enforced even when a heartbeat kept the stage timeout fresh, and a push to the claim's pull request inside the window does not count as a stall. Before releasing a claim for a stage timeout, the watchdog checks the claim's worker: a live worker with recent activity inside `limits.workerSilenceMinutes` (default 30) is neither stopped nor released and the reason is logged, a live worker whose activity is `working` with a non-empty `projection.stage.backgroundWait` is also kept as active even when its last observation is old so a long background command is not mistaken for silence, activity `done` counts as finished only when the dispatch is also completed or failed, a worker that exited or cannot be found is released as before, a live worker silent for `limits.workerSilenceMinutes` is stopped and released, a missing, null or malformed `backgroundWait` counts as absent, `limits.workerHardCapMinutes` (default 180) releases any claim however live its worker and also overrides the fresh push and pending-CI exemptions, and an unreadable worker status does not count as dead on the first try while a sweep that skips the probe clears the stale retry count; the CI-wait and hold rules otherwise apply unchanged, except that the hard cap overrides the fresh push and pending-CI exemptions. A failed open pull request lookup keeps the claim unreleased, a transient check read fails closed, and a permanent CI failure still reaches stalled-claim handling. `bin/recover.sh` resumes or resets claims that have no live worker after a restart, applying the same bounded pending-CI and fresh-push exemptions. The health sweep runs `bin/release-holds.sh` right after `bin/approvals.sh`: it rechecks each overlap or blocker hold (overlapPr, overlapIssue or blockerIssue), reruns the overlap gate when the blocking pull request merged or closed or the blocking ticket is Done, Canceled or no longer active, reserves a free global implementation slot, and starts the next stage with no human step; with limits.maxConcurrentImplementations full the claim stays parked for a later sweep, and a hold with none of those fields is an owner decision and is never released. `bin/remediate.sh` is the deterministic sweep for open `factory/*` pull requests themselves (a released claim, or any other claim with no live worker and no `pr-<N>` lock, whose pull request has an unresolved review thread, a conflict, a changes-requested review from someone other than the factory account, or a stale factory review or owner approval after a head change): it starts one `pr-maintenance` fix worker under the `pr-<N>` lock, counted against `limits.maxRemediationAttempts`, and leaves the pull request with the owner (one Linear `needs-human` label and comment, `ownerAskedAt` recorded only after both notifications succeed) when the attempts are used up, the claim is `onHold`, or the ticket or pull request carries a `needs-human` or `security` label. When the owner removes `needs-human` from the Linear ticket, or a re-claim shows the ticket had been left with the owner, the owner ask fields are cleared and attempts reset to 0 so the next blocker is remediated again; the hand-back also clears the claim's pending-updates journal so a stale journaled attempt cannot be added back; `bin/recover.sh` makes the same hand-back check before its attempt cap so a handed-back claim is not released with `needs-human` again. A Linear ticket response with missing or non-array labels or invalid JSON is unreadable, never a hand-back. A released claim is marked stage fix under the claim lock and capacity reservation before the reservation is released, so two sweeps cannot take the same implementation slot; a busy or clear-failure start restores the released stage and its release reason under the claim lock only when the claim is still at stage fix with the dispatch this sweep left, and keeps the Linear status at the released state so a later sweep can retry, while an unknown start result (`bin/run.sh` exit 7) keeps the claim at stage fix with its recorded dispatch so it still counts as a used slot. All four take `--dry`.

When triage holds a ticket with open questions, the Factory Lead gives the Architect bot one round to answer them before the owner is asked: the questions go to the Architect, the Factory Lead posts the reply on the Linear ticket signed "Authored by AI" and removes `needs-human`, and no Needs-you item is raised. Questions about spending money or changing a limit or model, behaviour on live production sites, priorities and choices between real alternatives, merge approval, and anything the ticket marks as an owner decision (a line containing "(owner)") never go to the Architect. They are matched against the word list in policy `heldAnswers.ownerOnlyTopics` (defaults include merge, approval, security, delete, money, model, limit, production, priority, priorities, choice, choices, alternative and alternatives) and go straight to the owner, and a second hold on the same ticket also escalates to the owner with the Architect's earlier answers attached. `heldRound` counts completed rounds: leave it unset or 0 on the first hold and record `heldRound 1` only after the Architect round has been used. Every later stage spec built by `bin/stage.sh` carries the recorded answers in a labelled block.

`bin/cleanup.sh` runs in the same sweep. It backs up uncommitted files with `bin/backup-worktree.sh` and then removes merged-done workspaces (claim stage `done` and latest change request merged) and canceled-clean workspaces (Linear ticket Canceled, no active claim, no open change request, no commits beyond the base branch). In the merged-done case the workspace HEAD counts as merged when it equals, or is an ancestor of, the merged change request head; a missing head is fetched in a real run, and `--dry` and `--pending` prove it through a throwaway object store without touching the checkout, holding the workspace when the head cannot be read or fetched. After removal the local branch `factory/<KEY>` is deleted only when the same proof holds or it has no commits beyond `origin/<base>`, and kept with a logged note otherwise without failing the sweep. A workspace with unmerged commits is never removed, a failed backup keeps the workspace, and held or failed workspaces are reported with their reasons. It also removes old `score-*` judge workspaces and `tmp/score-*` evidence folders when their scorer lock is not held and they are older than `FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS` (default 24 hours). `bin/cleanup.sh` also closes workers whose claim is no longer at the worker's stage (claim `done` or `released`, a current dispatch whose recorded `dispatchStage` differs from the claim stage, and stranded ids kept in `staleDispatchIds`, with an older single-value field migrated forward) once its measured idle age passes `FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS` (default 6 hours; empty, non-numeric or zero falls back to 6), skipping `onHold` claims, live pull request or merge queue locks, future review waits, live `working` workers, missing or unrecognized activities and unreadable worker status. It reads the real worker-show shapes: a settled worker with an open `reclaimable` terminal is released with `worker-release`, aged by its newest worker or dispatch timestamp; a live worker whose turn finished (`activity` `done`; `idle` is accepted for older hosts) is first recorded as observed idle and stopped with `worker-stop` only after it stays idle past the threshold across sweeps, because live worker-show output has no turn-end timestamp; when `dispatch.progressUpdatedAt` is newer than that observation marker the marker moves forward to the progress time and is re-checked just before closing, while a missing or unreadable progress time is ignored; cleanup re-reads the dispatch and stop record under the claim lock, judging and closing only that dispatch and skipping with one logged line when the dispatch changed or the claim was released; a refreshed `working` status aborts an idle-only stop; a worker whose terminal is already `released` or `retained` by the user is recorded without a worker call or a repeated warning; one stop line is logged per worker and a failed close warns without failing the sweep. Freeing a claim or advancing a stage closes that stage's worker automatically once it has reported, while a worker that has not reported stays alone; when advancing a stage does not close the old worker, its dispatch is kept in `staleDispatchIds` for the next cleanup sweep. `--pending` keeps its previous workspace and scoring behavior and does not wake for worker-only work.

Factory worktrees are created from a bot chat, and Orca records such a worktree as a child of that bot, so its sessions list under the bot instead of under their project. Passing `--no-parent` to `orca worktree create` does not stick in that case, so every factory worktree creation is followed by `orca worktree set --worktree path:<path> --no-parent` (`bin/recover.sh` runs it, and the playbook asks the lead to run it after the manual create). Starting a stage worker with `--worktree path:<path>` only reuses the worktree and does not move it back under a bot.

## Stage routing: code review by worker or by bot

`stageRouting.codeReviewer` is `worker` (default) or `bot`. In bot mode `bin/review-stage.sh` messages the Code Reviewer bot, which replies with a verdict, the head it reviewed and the model it ran on; Factory Lead rejects a reply for another head, without a verdict, or from a model outside `models.code-reviewer` (for a late reply while the fallback worker is still live it ignores the reply instead so no second worker starts), and otherwise posts the PR comment itself. No reply within `stageRouting.botReplyTimeoutMinutes` (3 to 30, default 10) falls back to the worker route. A late reply for the current head that arrives while the fallback worker reviewer is still live is accepted: the worker is stopped and the verdict is posted as usual, and if the stop fails it is accepted only when a successful worker-show reports the worker settled (otherwise BUSY exit 5). A late reply is ignored once the worker review has been posted for the current head, when an invalid late reply arrives while the fallback worker is still live, or when no review worker is live. A new start clears the previous reply state and `reviewPostedHead` so an explicit new bot review for the same head is not ignored as already posted. The bot cannot see its provider prefix, so a reply model id matches a policy id exactly or on the part after the provider prefix (`<model-name>` for `<provider>/<model-name>`); the canonical policy id is recorded. Any other model is rejected and the worker route runs when no fallback worker is live. Pilot it with the owner watching before relying on it.

## Turning off triage and spec validation

Two stages can be skipped per project: `triage` and `spec`. Triage judges whether a ticket is small, clear and in scope. The spec validator checks that the plan covers every acceptance criterion without exceeding scope. Every other stage is protected and can never be skipped.

Skipping is sensible for small tickets the owner wrote or checked. Do not skip when the scope is unknown, for medium or large work, or for data or migration work. A project with mixed ticket sizes should leave both stages on.

Set the effective list in `intake-policy.json`: `stages.skip` applies to every project, and `repositories.<project>.stages.skip` overrides it for one project. Only `triage` and `spec` are allowed; `setup/validate-policy.sh` refuses any other name and the factory drops it. Run `setup/doctor.sh` to confirm the effective on or off state for each project; it prints one `stages: triage ..., spec ...` line per project.

Per ticket, a Linear issue carrying the `docs-only` label (set by the owner) also skips `triage` and `spec`. The docs-only list is a union with the policy list and never removes a policy skip; a stage named by both keeps the policy reason. The claim records the list and the reason per stage in `.skipReasons`, and the logs and the PR skip line say `docs-only label` or `the policy asked for it`. Only `triage` and `spec` can ever be skipped this way. Configure the label name with `stages.docsOnlyLabel` (default `docs-only`); an empty string turns the docs-only rule off and matches no label. A ticket without the label, or one whose Linear issue cannot be read, runs every stage as before.

## Model roster

`models.<role>` in the policy is an ordered list per role: first choice, then the failover used on failure, rate limit or timeout. Only ids from providers you allow in the policy are used; check every OpenCode id against `opencode models` after any change, and check a `claude/<model>` entry against the Claude Code models Orca offers, since it runs in Claude Code rather than OpenCode. `ideas.models.design` follows the Architect list and `ideas.models.criteria` the Spec Validator list. A trial model can be marked in `modelNotes` with how it will be judged. The bots' own model settings (Orca UI) are separate from this list and should match it.

A policy entry written as `claude/<model>` starts that stage worker in Claude Code itself with `--agent claude --model <model>` (the `claude/` prefix is stripped); every other model id starts through OpenCode with `--agent opencode --model <id>`. The OpenCode Claude plugin does not offer the Claude 5.6 models, which is why code review can run `claude/claude-sonnet-5-6` first and `claude/claude-opus-5-6` second this way. When the model asked for is the first entry of `models.<role>` and fails to start with a clear error, `bin/run.sh` tries the remaining entries in order and logs one line per failed model with its reason; any other explicit model is tried once. An unknown or timed out start result is logged and no other model is started. `ideas.models` and `bin/score-pr.sh` stay on OpenCode and do not accept the `claude/` form. Allowing standalone Claude Code for a role means removing or narrowing that provider's entry in `forbiddenProviders`; no script enforces `forbiddenProviders`, it is documentation only.

## Event chats and text rules

Event automations (CI failed, review comment, Linear issue created or moved) start with `bin/event-guard.sh`. It reports BUSY and the chat exits silently when the PR has an active `pr-<N>` lock, the ticket has an active claim (implementation, idea lane or test), the ticket belongs to the idea lane or has an excluded title prefix, or the PR is neither on a `factory/<KEY>` branch nor carrying the watch label while watching is on. Only a FREE result lets the chat act, and then it takes the PR lock first, including when the pull request is a labelled outside one. `gh` and `orca` run through the shims in `shim/` (put first on PATH by `bin/lib.sh`), which rewrite em dashes and en dashes to plain hyphens in comments, PR and ticket text and bot messages; `review-comment.sh` also refuses to post a body that still contains one.

Bots that follow a "change nothing until my owner says so" rule will stop and ask the owner for approval even when Factory Lead says the owner approved. Approve inside the bot's own chat, or give the bot the permission in its SOUL.md, before relying on a bot handoff that writes to a repo.

## Releasing tickets, ops-only tickets and Linear access

- **Release rule.** A child ticket from the idea lane is built only after the owner makes TWO changes: remove `plan-approval-required` (the plan approval) AND add `agent-ready`. With `plan-approval-required` still on, intake never claims it, even with `agent-ready` present.
- **Ops-only tickets.** If a ticket in the split is not a code change (a console or infrastructure setting, a permission, an owner action), start its description with `[ops only]` in the split checklist. `bin/idea-split.sh` then also labels it `needs-human`, so no triage run is wasted on it. A ticket that triage finds is not a code change gets `needs-human`, a comment, and returns to the pickup state; remove `agent-ready` from it so it is not reclaimed.
- **Linear access.** Every bot may read Linear with `orca linear`. Only Factory Lead writes to Linear (status, labels, comments, assignee, issues). Other bots report to Factory Lead by reply or handoff. Each bot's `SOUL.md` template in `bots/` carries this rule.
- **Precheck exit codes.** 0 means work exists, 1 means nothing to do, 2 means the precheck itself is broken (message on stderr). Never read 2 as "no work". A quiet factory exits 1 on all three: intake ignores tickets with an active or held claim and tickets blocked by an incomplete incoming blocker; health wakes only when `bin/approvals.sh`, `bin/watchdog.sh` or `bin/recover.sh` with `--dry` prints a `WOULD ` line (or recover prints `unknown stage `), an open `factory/*` pull request needs action (orphaned claim, conflict, failing check, unresolved thread or stalled head, ignoring `needs-human` and `security`), or `bin/cleanup.sh --pending` finds cleanup waiting; health also reads the Linear ticket labels for a claim left with the owner (ownerAskedAt set, or only the comment pending after the label was delivered) and wakes when `needs-human` is gone (a hand-back), staying quiet while the label is present or the read fails; ideas wakes only on an `IDEA`, `SPLIT` or `PROJECT` line for a valid key. A Linear ticket In Progress with no claim directory does not wake health on its own: the sweep reports those when it already woke for another reason.
- **Why sweeps once skipped a ready ticket.** The automation runner has a minimal PATH. The intake precheck could not find `orca`, the error was hidden, and the precheck exited 1 as if no work existed, so three sweeps in a row skipped an eligible ticket. The prechecks now set their own PATH and exit 2 with a message when `jq`, `orca` or Linear fail.

## Idea lane

Rough ideas get a spec and a proposed split before anyone builds them. An idea ticket has the Linear label `idea`, sits in the team and project, is assigned to the owner and has no `agent-ready`. It never enters implementation intake (`idea` and `spec-ready` are in `linear.excludedLabels`). The owner can also brainstorm with the Architect bot in chat and say "file this idea"; the bot asks Factory Lead by bot message to create the ticket (`bin/idea-create.sh`).

The idea sweep (every 30 minutes, gated by `precheck-ideas.sh`, enabled by `ideas.enabled`) claims an idea, runs read only design and criteria workers, posts a spec, a split checklist and a checked project plan, then swaps `idea` for `spec-ready`. It uses no implementation slot and writes no code. Create `approve-project` alongside the other team labels. Choose one:

- `approve-split`: create the checklist as sub-issues in the current project.
- `approve-project`: create a Linear project with 2 to 5 milestones and groomed tickets. Factory Lead verifies placement, labels and blockers and registers the project for the idea's repository. `bin/projects.sh` lists eligible names. Exclusions still win. Both approval labels together trigger `needs-human`.

For project mode, connect Linear MCP to Factory Lead and authorize it in the owner's workspace. It acts as the owner. The connector can set projects to Canceled but cannot archive or delete them. Keep `state/ideas/` and `state/projects.json` across upgrades so retries reuse ids. Without the connector the lead flags the idea for help and creates nothing.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/idea-lane.dark.svg">
  <img alt="An idea gets a spec and a plan from the factory. The owner chooses approve-split to create tickets or approve-project to create a Linear project with milestones, then releases each ticket with agent-ready." src="assets/idea-lane.light.svg" width="420">
</picture>

[Static view: idea to tickets or a project](assets/idea-lane.still.svg)

To release either kind of ticket, remove `plan-approval-required` and add `agent-ready`. Manual tasks also carry `needs-human`. Intake logs and skips tickets until all incoming blockers are Done or Canceled.

Rebuild it with `bash docs/assets/build-idea-lane.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0). It regenerates the three SVGs from docs/assets/src/idea-lane.ofk.

## Merge modes and owner approval

`merge.mode` in the policy is `auto` (merge as soon as every `merge.requires` condition holds) or `onApproval`. A Linear label per ticket overrides it: `merge-approval-required` forces `onApproval`, `auto-merge-ok` forces `auto` (if both are present, `onApproval` wins; if the labels cannot be read, `onApproval`). Create both labels in the team, and the two PR/MR labels below in the repository, before using the mode.

In `onApproval` mode the bot does everything up to a green, reviewed, conflict-free PR or MR, then stops. It adds the label `awaiting-merge-approval`, comments on the PR/MR and the Linear issue, and leaves the claim in stage `awaiting-approval` (no watchdog timeout; it holds a concurrency slot). Bots push as the owner, so a GitHub "Approve" cannot be used, and GitLab's own approval feature is not used either. The owner approves by adding the `merge-approved` label or by commenting exactly `merge.approval.command` on the PR/MR (`/merge` by default on GitHub, a plain word such as `factory-approve` by default on GitLab; see "GitLab repositories" above for why). `bin/approvals.sh`, run at the start of every sweep, detects the signal, re-verifies every condition on the latest head, updates the branch, re-tests, squash merges, marks Linear Done and releases the claim. Approvals are carried over only when the diff changed because the base branch moved underneath the PR/MR and the base branch's own history confirms it: the PR's own change (merge-base..head) must keep the same patch id (`git patch-id --verbatim`), the same changed files, hunk count and order and file mode headers (including a new file's own mode); the @@ section context text is ignored because a base edit above a hunk legitimately changes it, as happened on pull request 74, and hunk positions are proven separately by the base-window check. That check reads each head's merge-base against the current base branch; if both merge-bases are the same commit, the exact unnormalized hunk headers (line numbers included) must also match, and if they differ, the base branch's own diff between them must explain each hunk's new start line by remapping the old start line through the base's own edits in that file, even when the raw hunk headers are identical. Each base hunk's edited old-line span is derived from its body (the first and last edited old line, with an insertion counted as the gap just before the old line it precedes), so a PR hunk whose start line lies in a base hunk's unchanged leading or trailing context is remapped by the offset accumulated before it; only a base edit whose edited span actually covers the PR hunk's start line is an unexplained overlap. A base hunk whose body old or new line counts do not match its header is malformed or truncated and is never trusted: its whole header old range is treated as edited, so an overlap voids. Every file whose raw hunk line ranges moved must also appear in the base branch's own changed-file list between the two merge-bases, so a hunk moved in a file the base did not touch, or a shift not produced by the base's own edits at those positions, voids the approval. When all checks pass, the review approval is carried over, the owner's approval is kept, and the PR or MR merges. If the PR's own change differs, or the patch id or structural shape is missing or cannot be computed, or the base-window check fails, the approval is void and the owner is asked again; the log line and the PR/MR comment name the reason (patch id differs, patch shape differs, hunk headers changed with no base movement, base did not touch `<file>`, hunk position not explained in `<file>`, compare refused, or a missing or unreadable fingerprint). If a merge-base, the base's changed-file list or the base's own diff cannot be fetched after retries, or that diff cannot be parsed, `merge.sh` exits 6 and keeps the approval for the next sweep instead of voiding it or merging. The one exception: if the diff of the owner-approved head itself can never be read (force-push or rebase made it unreachable), that is not transient, so it voids the approval instead of retrying forever. When a pr-maintenance fix or other automatic push changes the PR or MR's own code, `bin/clear-approval.sh <KEY> <PR>` runs immediately after the push and before the PR or MR goes back to code review: it voids the recorded code review (sets `reviewApproved` false and posts a comment that the earlier review is void and a new review is needed) as well as clearing the owner's approval, removes `merge-approved` and restores `awaiting-merge-approval` in one forge call (`cr_label_swap`, never a separate remove and add) and refreshes the awaiting baseline, and its clearance comment and log name the same reason. `bin/merge.sh`'s own void path at the approval re-check uses the same single-call swap. A push that leaves the PR or MR's own change unchanged, whether only a branch update was added or only the base branch moved, keeps both the review and the approval. Bots never add `merge-approved` and never post a comment that is only the approval command.

### Waiting for automated reviews (`merge.reviewWait`)

`merge.reviewWait` is optional, either globally under `merge` or per repository under `repositories[name]` (the repository value wins). Shape: `{"checks":["Claude review"],"bots":["chatgpt-codex-connector[bot]"],"maxMinutes":20}`. With no `reviewWait` the behaviour is unchanged. `setup/validate-policy.sh` checks the shape and `setup/doctor.sh` shows the effective value per repository.

Before `bin/merge.sh` parks a green, reviewed PR for owner approval, it waits until every listed check has completed on the current head (`pass`, `fail` or another terminal state, and no newer pending run of that check is still present) and every listed bot has submitted a review (any state) whose commit is that head. The head also counts as settled once `maxMinutes` have passed since it was pushed; the push time comes from the repository activity feed, falling back to first observation when it cannot be read, never from the commit's own date, so a commit made offline or pushed late still gets the full window. While it is not settled the PR is not parked: the claim keeps its stage, nothing is marked needs-human, no label or comment is posted, and `bin/merge.sh` exits 7 (`bin/watchdog.sh` reruns it on every health sweep while `reviewWaitUntil` is set, so a review landing mid-window parks at once without charging an attempt or releasing the claim; the deadline is pinned per head so rechecks cannot extend it; `bin/recover.sh` skips the claim). A non-wait failure from `bin/merge.sh` and a successful merge (exit 0) clear the wait fields so normal recovery and stale-claim handling resume; if the owner approves during the wait and `bin/watchdog.sh`'s rerun merges successfully, the next recovery sweep finishes the claim rather than leaving it in stage `merging` with stale wait fields. On timeout `bin/merge.sh` parks the PR anyway, and both the PR comment and the Linear message name each missing check or review and any GitHub read error that prevented settling. Read errors count as not settled and then as a timeout with the reason given, so they never block forever.

The wait applies only to the parking step. Findings posted during the wait go through the existing paths: unresolved threads go to pr-maintenance, and a formal CHANGES_REQUESTED review is handled by DEV-263. An approved PR, including a base-only update that keeps the approval, never waits again. On GitLab `reviewWait` is ignored with a log line.

Rollout: the template repository ships with `reviewWait` unset. Set it for the running orca-software-factory policy only after the owner approves; leave pdcdemscheckin and honeysummer unset until asked.

Two rules for the owner's part:

- The lead may repair claim state without asking only through `bin/claimctl.sh` where it can express the repair (a raw edit of `state.json` only when it cannot), after confirming no worker is live on that claim (check `dispatchId` and confirm with `orca orchestration worker-show --dispatch <dispatchId> --json` that the worker is settled) and no other sweep is mid-write on it (for example, the claim's `updatedAt` is not from the last few seconds); the `claim-<PROJECT_SLUG>-<KEY>` lock does not exclude `bin/claimctl.sh`'s set-stage, release, heartbeat, set-field and skip, which do read-modify-write without taking it (for example, `bin/watchdog.sh` calls the unlocked release command), so holding that lock does not protect a raw edit. The lead backs the file up next to it as `state/claims/<slug>/<ISSUE>/state.json.bak-<timestamp>`, appends a line to `logs/factory.jsonl`, and tells the owner afterwards. For re-claiming a released or done ticket, the lead calls `bin/claimctl.sh claim <KEY>` directly and does not take the `claim-<PROJECT_SLUG>-<KEY>` lock first: the command acquires that same lock internally and exits 1 if it cannot. This covers claim state only: never the policy, the scripts, approval labels or merges, and never approval-related fields (stage `awaiting-approval`, any recorded approved head or patch-id/fingerprint, or the review record such as `reviewApproved`, `botVerdict`, `botHead`), which still go through the scripts (`review-stage.sh`, which sets `reviewApproved`, `botVerdict` and `botHead`, and `approvals.sh`/`merge.sh`/`watchdog.sh`, which handle the awaiting-approval stage).
- The lead asks the owner for an action only when work is blocked on the owner's decision. Offers and ideas go in the normal report, not as action items.

## Claude pull request review

`.github/workflows/claude-review.yml` gives every pull request one automatic, read-only Claude review under the check name `Claude review`. It runs on `pull_request` only (never `pull_request_target`), skips drafts, forks and bot authors, and may only read code and post review comments: it cannot edit, commit, push, merge or close a pull request. It is off by default, and with the gate unset the job is skipped, so no check fails.

Set it up in the repository:

1. Give the Claude GitHub app access to the repository.
2. Run `claude setup-token` and save the result as the repository secret `CLAUDE_CODE_OAUTH_TOKEN`.
3. Set the repository variable `CLAUDE_REVIEW_ENABLED` to `true`. Any other value, or leaving it unset, keeps the job skipped.

Open review comments stop the factory from merging: `bin/merge.sh` requires no unresolved review threads on the latest head, so a Claude finding must be answered or fixed and the review run again before the pull request can merge. A changes-requested formal review from any reviewer other than the factory account also blocks a merge just like an unresolved thread, until that reviewer later approves or the review is dismissed.

To make the review a required check, first turn it on and prove it with a small test pull request. Then, in the running policy for this repository, set `checksRe` to `^(tests|Claude review)$` and `requiredCheckCount` to `2`. Never make it required before it has run successfully at least once, or every pull request blocks. The merge gate counts distinct check names and takes the newest started run for each name, with any pending run for that name keeping it pending; when it waits, the message names any required checks still missing by name when `checksRe` is a fully anchored literal alternation, and otherwise reports how many of the required checks have reported.

## Shared versus per project

| Shared by every project | Per project |
|---|---|
| `PLAYBOOK.md`, `bin/` scripts, the lock and claim mechanics, the log | the `linear` block (team, project, labels, assignee) and the `repositories` entry |
| Model roster and fallbacks, `forbiddenProviders` | repo checkout path, GitHub repo, base branch |
| Merge rule shape (`merge.requires`, squash only) | which local checks the architect puts in the plan, the repo's PR template and title rules |
| Limits (`maxConcurrentImplementations` active slots, `maxHeldClaims` held cap, remediation attempts, stage timeout, CI wait cap) | optional lower limits, `excludedProjects`, the `onlyIssues` test allowlist |

## Adding another Linear project and GitHub repo

1. **Policy**: run `setup/init.sh add-repo --dry-run` with the new values, then repeat without `--dry-run` (see [INIT](INIT.md)). Keep `enabled` false while testing. Give each project a unique, stable `PROJECT_SLUG` for its claim directory.
2. **Repo in Orca**: add the checkout as a repo in Orca so `orca worktree create --repo name:<repo name>` works. Install dependencies once in the checkout.
3. **Linear**: create the label `agent-ready` and the excluded labels (`needs-human`, `plan-approval-required`, `aspirational`, `security`) in the team if they do not exist. Confirm the states Todo, In Progress and Done exist. Tickets are picked up from `linear.eligibleStates` (Todo) and returned there when a claim is reset or released.
4. **GitHub**: confirm `github`, `path`, `baseBranch`, `checksRe` and `requiredCheckCount` for the new repo. Set `testCommands`, `prTitleRule`, `mergeMode` and `allowBotMerge` if needed; a missing repository `allowBotMerge` follows the global `merge.allowBotMerge`, both must allow a merge, and an invalid value means no merge. Read the repo's PR title rule, PR template and branch protection. Make sure `gh` is signed in with push and PR rights and the bot may merge only if you set `merge.allowBotMerge` to true, the repository's `allowBotMerge` is not false, and recorded who approved it.
5. **Selection**: use `FACTORY_PROJECT="Project Name" bin/claimctl.sh show <your-team>-123` for ticket commands; `ENG-1` in older examples is only an example ticket key. A single project is selected automatically. Run `claimctl.sh active`, `watchdog.sh`, `recover.sh`, `approvals.sh` and `remediate.sh` without a selector for all projects. Implementation slots are shared. Held claims (`onHold` true) use no slot and count against the shared `limits.maxHeldClaims` cap; `claimctl.sh active --summary` and `claimctl.sh held` show the split.
6. **Test first**: set `linear.onlyIssues` to a single throwaway ticket, run a dry intake, run one ticket end to end with you watching, then set `onlyIssues` back to `[]` and `enabled` to true.
7. **Automations**: the existing intake and health sweeps cover every configured project. Check event subscriptions and bot instructions for the added repo separately.

When upgrading an older installation, use the updated scripts, prechecks and playbook together. Copy the old `CHECKS_RE` from the installed `bin/lib.sh` and `merge.requiredCheckCount` into the first block as `checksRe` and `requiredCheckCount`. Set `team` and `slug` before adding projects. Existing `state/claims/<KEY>` claims stay in place: their recorded `repo` selects the project, or the original first `linear.projects` entry if no repo was recorded. Keep that entry first until legacy claims finish.

## Intake pause and one-command update

To update the live factory without watching for a quiet moment, run from the template checkout:

```bash
setup/orca-factory.sh update --dry-run
setup/orca-factory.sh update
```

`update` (also available as `setup/update.sh`) pauses new intake, waits for running work to finish, takes the `install` lock and checks for running work again, backs up the files the upgrade changes, runs `setup/init.sh upgrade`, runs `setup/doctor.sh` and turns intake back on. `--dry-run` shows what it would wait for and what the upgrade would change and writes nothing. `--timeout-minutes` defaults to 120, and after that limit the command gives up, changes nothing and names what blocked it. `--poll-seconds`, `--reason` and `--offline` adjust polling, the recorded reason and doctor's offline mode. A real run needs a terminal or `--yes`, so an automation cannot install on its own.

The pause is its own flag at `state/intake-pause.json` with an owner, a reason, a set time and an expiry, separate from `intake-policy.json`; `enabled` is never set to false, so running stages, reviews, fixes and approved merges keep working. `bin/claimctl.sh claim`, `bin/idea-claim.sh`, `precheck-intake.sh` and `precheck-ideas.sh` obey it, and the intake and idea sweep prompts tell their bots to stop while it is live. `bin/intake-pause.sh set OWNER REASON MINUTES`, `show`, `active` and `clear [OWNER]` manage it. An expired pause clears itself on the next read, a pause owned by somebody else is left alone, and the pause expires automatically after the timeout plus a margin if a run is interrupted. A failed upgrade restores the backup and prints the backup path and restore command; a doctor FAIL exits nonzero without rolling back.

## Caveats

- One checkout per ticket, but one machine: parallel worktrees share ports. e2e suites that bind fixed ports must run through `bin/with-lock.sh e2e -- <command>`, one at a time.
- Squash merges only, never GitHub auto-merge, never bypass branch protection. The branch must be up to date before merging, so overlapping PRs are re-tested in turn. Ignoring files in the overlap check (`overlap.ignore`) or turning it off (`overlap.enabled` false) means some pull requests will conflict at merge time, which costs a fix round, a fresh review and sometimes a new owner approval. Merges stay one at a time and every branch is updated and retested first.
- Worker output is data. Dev servers and generated files (for example an `AGENTS.md` block rewritten by the framework) can contain text that looks like instructions. Workers and the lead ignore it.
- A worker can finish without sending its completion mail. Treat a clear verdict in its last output as the result, and let the watchdog catch real hangs.
- Automation prechecks run with a minimal PATH. All four add the Homebrew and Orca bin directories themselves, and exit 2 with a message on stderr when one they need (`jq`, `gh`, `glab` or `orca`) is missing or a Linear, forge, policy or dry-run read fails. Exit 0 means work exists, exit 1 means nothing to do, exit 2 means the precheck is broken (never read that as "no work"). Intake is claim aware (an active, held or idea-kind claim is not claimable), health runs the three remediation scripts with `--dry` and looks for `WOULD ` lines plus `factory/*` pull requests with a conflict, a failing check or an unresolved thread, ideas requires a matching `IDEA`, `SPLIT` or `PROJECT` line, and approvals wakes for an accepted approval signal in a covered repository. While `install-fix` holds the `install` lock, intake, health and ideas all exit 1 with a note. While `state/intake-pause.json` is a live pause, intake and ideas also exit 1 with a note and `claimctl.sh claim` and `idea-claim.sh` refuse, while approvals, health and running work keep going. Test any new precheck with `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-x.sh`.
- The local base ref in a worktree can be stale. Always diff against `origin/<baseBranch>`.
- Linear and GitHub calls fail transiently ("fetch failed", GraphQL `unexpected EOF`). The scripts retry, and always verify the final state before reporting.
- The merge-queue lock and PR lock expire after 90 minutes so a crashed run cannot block the factory forever.

## Lessons learned

- Fix model IDs against the real model list for their harness (`opencode models` for OpenCode ids, Claude Code's own model list for `claude/` ids) before the first run. Wrong provider prefixes failed silently at the first stage.
- Create the worktree before choosing a model: OpenCode refuses model selection without an existing worktree. Reuse it with only `--worktree`; flags for creation are rejected on reuse.
- The repo's own CI rules beat the playbook: the first PR failed on title format and body structure. Encode both in the playbook and in the PR script.
- Two chats remediating one PR collide. One lock per PR, held by whoever edits or merges it.
- Trust but verify worker reports: diff and `git status` yourself. One worker reported extra files only because it diffed against a stale `main`.
- Check the diff for what a fix added, not only what it removed. A review follow-up showed that the PR itself introduced a low-contrast focus outline.
- Cheap prechecks keep the AI sweeps from waking when there is nothing to do: intake checks enabled, free non-held slots, the held cap (`limits.maxHeldClaims`), eligible tickets with the right assignee, active and held claims, and blockers; health asks the real remediation scripts with `--dry` and inspects only `factory/*` pull requests; ideas matches real work lines.
- Keep a dry-run mode and a single-ticket allowlist (`onlyIssues`) for every new behavior.

Authored by AI

<!-- Claude review trial: safe to close without merging. -->
