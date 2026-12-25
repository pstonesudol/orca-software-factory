# Guide: prerequisites

## Prerequisites and first-run checklist

Start with the master switch off.
Nothing below acts on real tickets until step 9.

1. Orca installed and signed in, with the OpenCode harness working (`opencode models` lists your OpenCode ids; check `claude/<model>` entries against the Claude Code models Orca offers) and `gh` signed in as the repository owner with push and PR rights.
   `bin/run.sh` decides per policy entry: an entry written as `claude/<model>` starts in Claude Code with `--agent claude --model <model>` (the `claude/` prefix stripped), and every other entry starts through OpenCode with `--agent opencode --model <id>`.
2. Linear connected (`orca linear` works) and the Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`.
   GitHub labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use.
   See [Labels](../../README.md#labels) in the README for what each label means and who adds it.
3. The repository checkout added to Orca, dependencies installed once, and its CI check names noted (set `checksRe` and `requiredCheckCount` in its repository block; `requiredCheckCount` in the repository block overrides the global `merge.requiredCheckCount`, and the fallback when neither is set is 2).
4. Run the installer once as described in [setup/INSTALL.md](../../setup/INSTALL.md#2-run-the-installer); it copies `bin/`, `shim/`, the precheck scripts, `PLAYBOOK.md` and `playbook/` (from `docs/playbook/`), `prompts/`, `scorers/` and `bots-rendered/` into `~/.orca/software-factory/`, writes `intake-policy.json` with `"enabled": false`, `merge.allowBotMerge` false and `merge.mode` onApproval, writes `snapshot/` with `snapshot/manifest.json`, and makes the scripts executable.
   Then fill by hand in `intake-policy.json` the placeholders the installer lists at the end of its run: `approvedByUser`, `linear.excludedProjects`, `models.<role>`, `forbiddenProviders`, `ideas.models.design` and `ideas.models.criteria`, `merge.approvedByUser` when you set `merge.allowBotMerge` to true, and `scoring.families` and `scoring.judgeFor` when you enable scoring.
5. Create the ten bots (see Bot setup in [guide/bot-setup.md](bot-setup.md)); the installer renders each `SOUL.md` into `bots-rendered/<name>/SOUL.md` with the placeholders already filled.
   Copy each rendered `SOUL.md` into its bot folder under `~/.orca/bots/`; the only installer placeholder left is `<factory-lead-bot-id>` in the Architect SOUL.md unless `FACTORY_LEAD_BOT_ID` was set at install time.
6. Set each bot's agent and model with the commands in [guide/bot-setup.md](bot-setup.md).
7. Create the automations from `prompts/` (see `prompts/create-automations.sh`).
8. Create a throwaway ticket whose title starts with `[FACTORY E2E TEST]`, unassigned, with `agent-ready`.
   List the prefix in `linear.excludedTitlePrefixes` so intake never claims it.
   Dry run every script with `--dry` (`watchdog.sh`, `recover.sh`, `approvals.sh`, `release-holds.sh`, `remediate.sh`), run the prechecks and read their exit codes.
9. Put the ticket in `linear.onlyIssues`, set `enabled` to true, claim it by hand, and drive one full ticket with `merge.mode` onApproval while you watch.
   Fix the playbook, not the ticket, when something stops it.
   Then clear `onlyIssues`, and only after that consider `auto`.
