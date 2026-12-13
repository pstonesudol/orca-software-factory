# Orca Software Factory (template)

**New here? Start with [docs/INIT.md](docs/INIT.md): it takes you from nothing to your first reviewed pull request, for your own repo and Linear team.**

A small, file-based control plane that turns agent-ready Linear tickets into reviewed pull requests, using [Orca](https://github.com/stablyai/orca) bots and OpenCode workers. A Factory Lead bot claims a ticket, runs one worker per stage (triage, architect, spec check, developer, QA, code review), opens the PR, drives CI, and then waits for you. Everything it knows lives in one policy file, one playbook, a handful of shell scripts and a state folder.

This is a template extracted from one working setup. Every project value is a placeholder. Nothing here is a product.

## Read this first

- **It runs on Orca with OpenCode.** The scripts call the `orca` CLI (worktrees, workers, bots, automations, Linear) and the `gh` CLI. Without Orca and OpenCode, it does nothing.
- **Unaffiliated.** This project is not affiliated with, endorsed by or supported by Orca, OpenCode, Linear, GitHub, Anthropic, Warp or any model provider. Product names are used only to say what this works with.
- **Tested on one project.** One repository, one Linear team, one macOS machine, about ten days of use, a handful of tickets. Treat it as a worked example, not a proven system.
- **Safe defaults.** The policy ships with `enabled: false`, `merge.allowBotMerge: false` and `merge.mode: onApproval`. With those, the factory can open and review a PR but never merges it. A human merges. Turning on bot merges is an explicit choice (see `docs/GUIDE.md`, "Merge mode choices").
- **No secrets, no tokens.** Nothing in this repo asks for a token. `gh` and `orca` keep their own sign-ins on your machine. `setup/init.sh` refuses any value that looks like a secret.

## What is unproven

- Any repository, language, CI setup or code forge other than the one it was built on. GitLab and other hosts are untested; the Git host adapter table in `docs/GUIDE.md` is a list of what to replace, not a tested port.
- Any operating system other than macOS. The scripts use BSD `date` and macOS paths in places.
- More than one project or more than a couple of tickets in parallel. The concurrency limit is configurable, but only low numbers were exercised.
- Long unattended runs. It has been supervised throughout. Machine sleep, Orca restarts and API outages were handled ad hoc (see the recovery and watchdog scripts), not tested systematically.
- The Orca event automations. The event rules (CI failed, review comment, issue created or moved) were scoped in the Orca UI, and the exact scope syntax was never verified from the CLI.
- Repos that do not use Conventional Commits or a pull request template. The stage prompts assume both and say so; edit `bin/stage.sh`, `docs/PLAYBOOK.md` and `ofs/stages/` if yours differ.
- Model quality and routing. The model list in the policy is an example. Failover paths were barely exercised, and one model was a trial.
- The scorers (`ofs/scorers/`, `bin/score-pr.sh`). They ran once on one PR, all three said "excellent", and the author thought two scores were too generous. Scores are advisory, judged by a different model family than the builder, and not benchmarked.
- Read-only rules for the judge and idea-lane workers are instructions in a prompt, not permissions anyone enforces.
- The `ofs/` folder as a portable description (see below).

## `ofs/` does not load in Warp

`ofs/` describes the factory in the [Open Factory Spec](https://github.com/warpdotdev/open-factory-spec) v0.1 format and was validated against that repo's JSON schemas. It is documentation and a portability layer. Orca runs the factory from `intake-policy.json`, the `SOUL.md` files, the playbook and the Orca automations, and nothing in Orca reads `ofs/`.

It does **not** load in Warp Factories. Warp's validator rejects `schemaVersion: "0.1"` (`FF_UNSUPPORTED_VERSION`) because its product uses `v1alpha1`, and a patched copy passed only after several changes (alias, uppercase roles, removing all `x-` extension keys, inlining stage prompts, renaming three triggers, and a supported runner shape). See `ofs/README.md`. The open spec has no implementer guide or conformance suite, so this template does not claim to be an OFS-compatible runtime.

## Layout

| Path | What it is |
|---|---|
| `docs/GUIDE.md` | The full operating guide: layout, first-run checklist, bot setup, merge modes, idea lane, adding projects, caveats, lessons |
| `docs/PLAYBOOK.md` | The procedure the Factory Lead follows. Installed as `PLAYBOOK.md` |
| `policy/intake-policy.example.json` | The policy: scope, labels, limits, models, merge rules. Installed as `intake-policy.json` |
| `bots/<name>/SOUL.md` | Nine bot templates (Factory Lead plus eight roles). Copy each into its Orca bot folder |
| `bin/` | Claims, locks, worker launch, PR, merge queue, finish, watchdog, recovery, idea lane, scoring |
| `prechecks/` | Cheap gates that decide whether an AI sweep wakes at all (exit 0 work, 1 nothing, 2 broken) |
| `shim/` | `gh` and `orca` wrappers that rewrite em and en dashes in posted text |
| `automations/` | The seven Orca automation prompts as plain text, plus a script with the create commands |
| `ofs/` | Open Factory Spec v0.1 description (see above), including three scorer rubrics |
| `setup/` | `INSTALL.md` and `init.sh` |

## Quick start

1. Read `setup/INSTALL.md`.
2. Run `setup/init.sh` from the root of this clone (use `--dry-run` first). It needs six values (`PROJECT_NAME`, `GITHUB_REPO`, `TEAM`, `CHECKOUT_PATH`, `LINEAR_WORKSPACE`, `CHECKS_RE`), as environment variables or answers in a terminal; see `docs/INIT.md` section 2. It fills in your project values and installs into `~/.orca/software-factory/` without touching your Orca bots or tokens.
3. Create the labels, bots and automations as described in the install guide, with the master switch off.
4. Dry run every script, then drive one low-risk ticket by hand with `merge.mode` set to `onApproval`.

## License

MIT, see `LICENSE`.
