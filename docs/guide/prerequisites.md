# Guide: prerequisites

## Prerequisites and first-run checklist

Start with the master switch off.
Nothing below acts on real tickets until step 9.

1. Orca installed and signed in, with the OpenCode harness working (`opencode models` lists your OpenCode ids; entries written as `claude/<model>` run in Claude Code instead, so check those against the Claude Code models Orca offers) and `gh` signed in as the repository owner with push and PR rights.
2. Linear connected (`orca linear` works) and the Linear labels created in the team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`.
   GitHub labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use.
   See [Labels](../../README.md#labels) in the README for what each label means and who adds it.
3. The repository checkout added to Orca, dependencies installed once, and its CI check names noted (set `checksRe` and `requiredCheckCount` in its repository block).
4. Copy `policy/intake-policy.example.json` to `~/.orca/software-factory/intake-policy.json`, fill the placeholders, keep `"enabled": false`, `merge.allowBotMerge` false and `merge.mode` onApproval for now.
   Copy `bin/`, `shim/`, `prechecks/`, `PLAYBOOK.md` and `playbook/` (from `docs/playbook/`) into `~/.orca/software-factory/`, make the scripts executable.
5. Create the ten bots (see Bot setup in [guide/bot-setup.md](bot-setup.md)), copy each `bots/<name>/SOUL.md` into its bot folder and fill the placeholders.
6. Set each bot's model in the Orca UI to the exact id in the table in [guide/bot-setup.md](bot-setup.md).
7. Create the automations from `prompts/` (see `prompts/create-automations.sh`).
8. Create a throwaway ticket whose title starts with `[FACTORY E2E TEST]`, unassigned, with `agent-ready`.
   List the prefix in `linear.excludedTitlePrefixes` so intake never claims it.
   Dry run every script with `--dry` (`watchdog.sh`, `recover.sh`, `approvals.sh`, `release-holds.sh`), run the prechecks and read their exit codes.
9. Put the ticket in `linear.onlyIssues`, set `enabled` to true, claim it by hand, and drive one full ticket with `merge.mode` onApproval while you watch.
   Fix the playbook, not the ticket, when something stops it.
   Then clear `onlyIssues`, and only after that consider `auto`.
