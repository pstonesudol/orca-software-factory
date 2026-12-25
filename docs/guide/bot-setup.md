# Guide: bot setup

## Bot setup (one time, manual)

Bots are created in Orca, one per role.
A bot's agent is `opencode` by default, and a role whose policy list uses `claude/<model>` entries runs in Claude Code, so that bot's agent is `claude`.
`orca agent installed` lists the agent ids and `orca bot set --agent` changes one; [guide/models.md](models.md) covers the policy form.
A bot's model, agent and reasoning effort are changed with `orca bot set --bot <name> --agent <agent> --model <id>`.
`orca agent models --agent <agent>` lists the valid model ids, and `--model default` resets the model and options to defaults.
The Orca UI shows the same setting, so either way works.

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
| Installer | `<provider>/<model-id>` | maintenance role for the live factory; see "Installer role" in [guide/installer.md](installer.md) |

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

Templates for every bot SOUL.md are in `bots/`.
Fill `<Project Name>`, `<TEAM>` and `<github-owner>/<repo>`.

## Escalation bot permission

The Complex Escalation bot has one narrow permission, in its own `SOUL.md` (`~/.orca/bots/complex-escalation/SOUL.md`, template in `bots/complex-escalation/SOUL.md`, section "Factory handoffs").
When a handoff comes from Factory Lead for a factory PR (branch `factory/<TICKET>` in the repository, with an active claim) it may fix, commit and push to that branch without asking again.
It never merges, never pushes to main, never touches a PR or branch outside an active claim, never changes policy or branch protection, and hands off with `RESULT: NEEDS HUMAN` when the fix is unclear or beyond the ticket.
Every other rule in the file stays.
Remove the section to take the permission away.
