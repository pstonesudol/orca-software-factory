# OFS description of the Software Factory

This folder describes our factory in the [Open Factory Spec](https://github.com/warpdotdev/open-factory-spec) v0.1 format (`schemaVersion: "0.1"`). It was validated against that repo's JSON schemas.

**It is documentation and a portability layer, not what runs the factory.** Orca runs our factory from `intake-policy.json`, the bots' `SOUL.md` files, `PLAYBOOK.md`, the shell scripts in `bin/` and the Orca automations. Nothing in Orca reads `ofs/`. This tree restates that setup in a portable shape so it can be read, diffed and compared with other factories. If this folder and the live setup disagree, the live setup is right. Fix the description.

**It does not load in Warp Factories.** Warp's validator rejects `schemaVersion: "0.1"` (`FF_UNSUPPORTED_VERSION`), because its product uses `v1alpha1`. On 2026-12-10 we ran Warp's `validate_factory_files.py` on a copy of this folder. A patched copy passed only after all of these changes:

- `schemaVersion: v1alpha1`, plus a top-level `alias`.
- Uppercase worker roles (`FOREMAN`, `SPEC` and so on) and `GITHUB` as the code forge.
- Removing every `x-orca` and `x-governance` key. That loses our model failover, prechecks, merge rules, limits and text rules.
- Inlining the 18 stage prompts into `factory.yaml` and dropping `stages/`.
- Renaming three trigger names: `check_suite_completed` (with `conclusions: [failure]`), `pull_request_review_submitted` and `issue_state_changed`.
- Using the exact Linear team name (its full name, not the key <TEAM>).
- Using a runner shape and macOS version Warp supports.

The open spec has no implementer guide or conformance suite, so we do not claim to be an OFS-compatible runtime. We only claim the files match the v0.1 schemas and the cross-file rules in its `SPEC.md`.

Scorers (phase 1, advisory): `scorers/` holds three LLM-judge rubrics in OFS v0.1 format: `scope-adherence`, `test-and-migration-quality` and `review-quality`. Their scores are advisory only. Each is judged by a model from a different family than the one that built the work (work built by one model family is judged by a model from another family), and the rubrics are not yet benchmarked, so treat a score as a second opinion, not a gate. When `scoring.enabled` is true and the repository is in `scoring.repositories`, `bin/finish.sh` starts `bin/score-pr.sh <PR>` in the background after the merge, scoring each rubric at most once per pull request and filling in any missing rubric on a later run. The scorer reads GitHub and Linear read only and appends one line per scorer, naming the repository, to `logs/scores.jsonl`; a failing or stopped run is logged and changes no merge result, ticket, label or pull request. You can still run it by hand. The scorer labels use the OFS 0 to 1 scale (excellent 1.0, good 0.67, weak 0.33, fail 0.0; passing 0.67), which is the 3, 2, 1, 0 scale divided by 3. The judge model is chosen per run by the script, outside the OFS files.

Not included yet, on purpose: benchmarks, webhooks. We have no `skills/` either: none of our bots has a skill file today.

## Where each OFS file comes from

| OFS file | Describes | Our source |
|---|---|---|
| `factory.yaml` | name, repository, defaults, the blueprint, governance | `intake-policy.json` (limits, merge rules, models), `playbook/pipeline.md` (stage order), `README.md` |
| `factory.yaml` `workerDefaults` | the model every worker gets unless it overrides | `models` in `intake-policy.json` (your cheap default model) |
| `factory.yaml` `blueprint` | claim, the pipeline, the idea lane | `playbook/repositories-and-claims.md` (Claim), `playbook/pipeline.md` (Pipeline per issue), `playbook/idea-lane.md` (Idea lane), `playbook/merge.md` (Merge queue) |
| `factory.yaml` gates | `merge_approval`, `approve_split`, `plan_approval`, `install_approval` | `merge` block and `ideas.labels` in `intake-policy.json`; `bin/approvals.sh`, `bin/idea-split.sh`, `bin/install-fix.sh` |
| `factory.yaml` `x-governance` | merge rules, install rules, limits, forbidden providers, text rules | `intake-policy.json` and `bin/install-fix.sh` (copied, not authoritative) |
| `workers/<name>/worker.md` | one per Orca bot; body is the bot's `SOUL.md` | `~/.orca/bots/<bot>/SOUL.md` (live copy), templates in `bots/<name>/SOUL.md` |
| `stages/<name>.md` | what each blueprint stage does | `playbook/*.md`, `bin/run.sh`, `bin/pr.sh`, `bin/merge.sh`, `bin/finish.sh`, `bin/idea-*.sh` |
| `automations/<name>/automation.md` | the 7 Orca automations; body is the exact prompt | `prompts/*.txt`, `prompts/create-automations.sh` |
| `runners/mac.yaml` | the machine the workers run on | this Mac (Apple silicon, 10 cores, 32 GB) |

Worker names and the bots behind them:

| Worker (directory) | Orca bot | OFS role |
|---|---|---|
| `factory-lead` | Factory Lead | foreman |
| `lightweight-triage` | Lightweight Triage | triage |
| `architect` | Architect | spec |
| `spec-validator` | Spec Validator | verify |
| `developer` | Developer | implement |
| `qa-validator` | QA Validator | verify |
| `code-reviewer` | Code Reviewer | review |
| `pr-maintenance` | PR Maintenance | custom |
| `complex-escalation` | Complex Escalation | custom |
| `installer` | Installer | custom (maintenance, not a pipeline stage) |

## How to read the blueprint

- The root worker is the foreman, `factory-lead`. Stages it owns run inline in its session (claim, open-pr, merge-gate, finish, idea-claim, idea-post, idea-split). The other stages are child runs.
- Implementation lane: `claim` > `triage` > `architect` > `spec-check` > `develop` > `qa` > `open-pr` > `code-review` > `merge-gate` > `finish`, with `remediate` and `escalate` as the repair loop.
- Idea lane: `idea-claim` > `idea-design` > `idea-criteria` > `idea-post`. The owner chooses `approve-split` for `idea-split` or `approve-project` for the playbook's PROJECT flow with milestones and groomed tickets. These stages are not reachable from `start`. The idea sweep automation enters them directly, which the spec allows.
- Maintenance lane: `install-fix` is not reachable from `start` and is not part of the ticket pipeline. The owner runs the Installer bot with `bin/install-fix.sh <PR or commit> [TICKET]` after adding the Linear label `install-approved` and removing `install-approval-required` on the install ticket and linking the PR to that ticket; the approved head SHA is recorded and a different head is refused.
- Human gates: `merge_approval` (only when the effective merge mode is `onApproval`), `approve_split` (owner adds the Linear label `approve-split`), `plan_approval` (owner removes `plan-approval-required` and adds `agent-ready` per child), `install_approval` (owner adds `install-approved` and removes `install-approval-required` on the install ticket; the Installer maintenance stage is not reachable from the ticket pipeline).

## Things OFS 0.1 cannot say, and where we put them

- **Governance.** OFS 0.1 has no governance block. Its human controls are blueprint gates, `secrets`, `networkPolicy` and `cloudProviders`. We use gates, and we declare no secrets (credentials live in `gh` and Orca on this Mac). Everything else is under the extension key `x-governance`, copied from `intake-policy.json`.
- **Model failover.** A worker has one model in OFS. Our ordered failover list is under `x-orca.modelFailover` in each `worker.md`.
- **Prechecks.** Scheduled sweeps run `bin/sweep.sh <kind>` (exit 0 decision or failure report, 1 quiet, never 2) and the older `precheck-*.sh` gates stay installed as read-only checks. Under `x-orca.precheck` in each scheduled `automation.md`; event automations keep no precheck and their AI session.
- **Where a run lands.** `x-orca.runsIn` and `x-orca.resultsTo` on automations.
- **Master switch and merge.** `intake-policy.json` `enabled` is the master switch. Bots may merge in `<github-owner>/<repo>` only under the carve-out in the global agent rules: `allowBotMerge` true, `enabled` true, every `merge.requires` condition holds, squash only. This tree does not grant that permission, it only describes it.

## Guessed fields

Values we could not take from our own files or from the spec text. Check them before relying on them.

1. Event names and filter keys in `automations/*`: `github` `ci_failed` and `review_comment`, `linear` `issue_created` and `issue_moved`, and the filter keys `repos` and `teams`. The spec says these are runtime defined. We copied Orca's names.
2. Cron in UTC. Orca's schedules (`*/10`, `*/30`) are the same in any time zone, so the translation is exact for these.
3. Stage targeting for two automations: the intake sweep targets stage `claim` and the idea sweep targets stage `idea-claim`. In Orca both start the Factory Lead with a full prompt instead. The health sweep and the four event automations target the foreman by default.
4. `harness.type: opencode` and the model ids. The type is free text in the spec. Model ids are the exact provider-prefixed ids from `intake-policy.json`.
5. Worker roles for `spec-validator` (verify), `pr-maintenance` and `complex-escalation` (custom). The enum has no better fit.
6. `runners/mac.yaml`: `aarch64`, 10 vcpus, 32 GB, macOS `27.2`, and a `setupCommands` PATH line. OFS runners are meant as sandboxes, and this one is a real machine.
7. Blueprint transition wording (the natural-language `when` conditions) is ours, written from `playbook/*.md`. The code-review stage follows the bot route; the worker route is a fallback.
8. Worker bodies are the live `SOUL.md` files, which differ from the templates in `bots/` for factory-lead, architect, developer and complex-escalation. Each body says "change nothing until my owner says so", which is true of the live bots and should be read with the Factory handoffs and playbook rules.
9. Prompt text in `automations/` comes from `prompts/*.txt` in this repo, not from the live Orca automation list.

## Checking this folder

The files were checked against `schemas/*.json` from the open-factory-spec repo (JSON Schema 2020-12) and against the cross-file rules in `SPEC.md` section 5 (one foreman, runner and stage references exist, stage names unique, `end` reachable, stage targets carry no overrides, no duplicate YAML keys). There is no validator committed here.

Authored by AI
