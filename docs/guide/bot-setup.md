# Guide: bot setup

## Bot setup (one time, manual)

Bots are created in Orca, one per role.
A bot's agent is `opencode` by default.
`bin/run.sh` decides per policy entry: an entry written as `claude/<model>` starts in Claude Code with `--agent claude --model <model>` (the `claude/` prefix stripped), and every other entry starts through OpenCode with `--agent opencode --model <id>`.
When a role's list is mixed, set the bot's agent to match the first entry: when asked for the role's first entry, `bin/run.sh` tries the entries in order with each entry's own agent, and tries the next entry only after a clear start error.
`orca agent installed` lists the agent ids and `orca bot set --agent` changes one; [guide/models.md](models.md) covers the policy form.
A bot's model, agent and reasoning effort are changed with `orca bot set --bot <name> --agent <agent> --model <id>`.
Set the Code Reviewer bot to review in its own chat instead of starting worker agents with `orca bot set --bot "Code Reviewer" --code-work self`; this makes the bot review by itself instead of starting worker agents.
`orca agent models --agent <agent>` lists the valid model ids, and `--model default` resets the model and options to defaults.
`orca-factory setup` can set each bot's agent and model from the policy after a yes, using the first entry of `models.<role>` and the same `claude/<model>` rule.
The Installer is skipped because the policy has no Installer entry, so set its agent and model by hand.
The policy `models.<role>` list and the bot settings stay the same list, so update both when a model changes.
The Orca UI shows the same setting, so either way works.

For `--agent opencode`, `orca agent models --agent opencode` lists ids in `<provider>/<model-id>` form, the same as the policy entry: for the policy entry `opencode-go/deepseek-v4.1-flash`, run `orca bot set --bot "Developer" --agent opencode --model opencode-go/deepseek-v4.1-flash`.
For `--agent claude`, the `--model` value is the policy entry without `claude/`, and `orca agent models --agent claude` lists those bare model ids: for the policy entry `claude/claude-sonnet-5-6`, run `orca bot set --bot "Code Reviewer" --agent claude --model claude-sonnet-5-6`.

Set these exact ids, copied from the policy entry for the bot's role:

| Bot | `--model` with `--agent opencode` | `--model` with `--agent claude` | Notes |
|---|---|---|---|
| Factory Lead | `<provider>/<model-id>` | `<model-id>` | orchestrator; its address is `bot:<id>`, use the id not the name |
| Architect | `<provider>/<model-id>` | `<model-id>` | the planning role; a stronger model is worth it here |
| Spec Validator | `<provider>/<model-id>` | `<model-id>` | independent check of the plan; a different model from the Architect is better |
| Developer | `<provider>/<model-id>` | `<model-id>` | a cheaper model is enough for small tickets |
| QA Validator | `<provider>/<model-id>` | `<model-id>` | |
| PR Maintenance | `<provider>/<model-id>` | `<model-id>` | |
| Code Reviewer | `<provider>/<model-id>` | `<model-id>` | independent from the Developer: use a different model family. It may report itself without the provider prefix; the script treats that as the same model |
| Lightweight Triage | `<provider>/<model-id>` | `<model-id>` | cheap and fast |
| Complex Escalation | `<provider>/<model-id>` | `<model-id>` | used sparingly; see the Escalation permission below |
| Installer | `<provider>/<model-id>` | `<model-id>` | maintenance role for the live factory; see "Installer role" in [guide/installer.md](installer.md) |

Pitfalls found in practice:

- **Aliases drift.**
  Provider aliases such as `latest` or a bare family name point at the newest model of a family.
  A bot set to an alias can report a newer model id than the one on your approved list, and the review is then refused.
  Always pick the full id, never the alias.
- **The prefix is invisible to the bot.**
  A bot can only report `<model-name>`, not `<provider>/<model-name>`.
  Compare the part after the provider prefix, and read the real setting from Orca if you need proof.
- **Duplicate entries.**
  The model list often shows the same model twice (an alias and a full id for the same model).
  Only the ids in your policy are approved.
  Never use a metered or unapproved provider.
- **Two bots with one name.**
  An old setup can leave two folders named Factory Lead in `~/.orca/bots`.
  Address bots by id (`orca bot list`), and delete the stale one.
- **Read-only SOUL rule.**
  Template SOUL.md files say "change nothing until my owner says so".
  A bot with that rule asks you for approval even when Factory Lead says you approved, and then waits.
  Approve in the bot's chat, or write the permission into its SOUL.md.
- **Models used by stage workers** come from `models.<role>` in the policy, not from the bot settings.
  Keep the two lists the same.

Copy each rendered `SOUL.md` from `bots-rendered/` into its bot folder under `~/.orca/bots/` as in step 5 of the [prerequisites](prerequisites.md#prerequisites-and-first-run-checklist) page.
The only placeholder that may remain is `<factory-lead-bot-id>` in the Architect `SOUL.md` unless `FACTORY_LEAD_BOT_ID` was set at install time.

## Escalation bot permission

The Complex Escalation bot has one narrow permission, in its own `SOUL.md` (`~/.orca/bots/complex-escalation/SOUL.md`, template in `bots/complex-escalation/SOUL.md`, section "Factory handoffs").
When a handoff comes from Factory Lead for a factory PR (branch `factory/<TICKET>` in the repository, with an active claim) it may fix, commit and push to that branch without asking again.
It never merges, never pushes to main, never touches a PR or branch outside an active claim, never changes policy or branch protection, and hands off with `RESULT: NEEDS HUMAN` when the fix is unclear or beyond the ticket.
Every other rule in the file stays.
Remove the section to take the permission away.
