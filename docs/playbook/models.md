# Playbook: models

## Model IDs and the role to model map
Use exactly the IDs in intake-policy.json models (OpenCode ids verified against `opencode models`; `claude/<model>` entries run in Claude Code, so check those there).
Each list is ordered primary first, then the fallback used on failure, rate limit or timeout.

| Key | Who runs on it | Notes |
| --- | --- | --- |
| `factory-lead` | Orchestrator chats and sweeps | Leads intake, events, approvals and reports |
| `architect` | Stage architect | Plans and writes FACTORY_PLAN.md |
| `spec-validator` | Stage spec | Checks the plan against the issue |
| `developer` | Stage dev | Implements on factory/<ISSUE> |
| `qa-validator` | Stage qa | Runs checks and records evidence per criterion |
| `code-reviewer` | Stage review and the Code Reviewer bot route | Reviews the git diff |
| `pr-maintenance` | Stage fix | Fixes failing CI, review comments and conflicts |
| `triage` | Stage triage and the Lightweight Triage bot | Screens tickets before any build |
| `escalation` | The Complex Escalation bot and the two-failure escalation | Retries a stage once at the escalation model |
| `ideas.models.design` | Idea lane design pass | Follows the Architect list |
| `ideas.models.criteria` | Idea lane criteria pass | Follows the Spec Validator list |

A stage that fails twice escalates once to models.escalation; after that label the ticket needs-human, comment, release the claim and stop.
The Installer is a maintenance bot with no policy model key.
A `claude/<model>` entry runs that stage worker in Claude Code itself with `--agent claude --model <model>`; every other id runs through OpenCode. When the first entry of a role list fails to start with a clear error, `bin/run.sh` logs it with its reason and tries the next entry; an unknown or timed out start logs and starts nothing else. `ideas.models` and the scorer stay on OpenCode. To allow standalone Claude Code for a role, remove or narrow its `forbiddenProviders` entry (documentation only, no script enforces it).
