# Automation prompts

The exact prompt text of every Orca automation the factory uses, one file each (`*.txt`), plus `create-automations.sh` with the `orca automations create` commands.
All of them run as the Factory Lead bot, in a new chat per run. No secrets are stored here: ids of repos, teams and workspaces were left out, and paths use `~` or `$HOME`.

| File | Automation | Trigger | Precheck gate | Runs in | Results to |
|---|---|---|---|---|---|
| `event-ci-failed` | Factory event: github.ci_failed | `github.ci_failed` | `none` | new | thread |
| `event-review-comment` | Factory event: github.review_comment | `github.review_comment` | `none` | new | thread |
| `event-issue-created` | Factory event: linear.issue_created | `linear.issue_created` | `none` | new | thread |
| `event-issue-moved` | Factory event: linear.issue_moved | `linear.issue_moved` | `none` | new | thread |
| `health-sweep` | Factory health sweep | `FREQ=HOURLY;BYMINUTE=0` | `precheck-health.sh` | new | chat |
| `idea-sweep` | Factory idea sweep | `*/30 * * * *` | `precheck-ideas.sh` | new | chat |
| `intake-sweep` | Factory intake sweep | `*/15 * * * *` | `precheck-intake.sh` | new | chat |
| `score-summary-sweep` | Factory score summary | `0 9 * * 1` | `none` | new | chat |

Edit a prompt in place with `orca automations edit <id> --prompt "$(cat prompts/<file>.txt)"`.
The four scheduled sweeps were created from the CLI; the four event automations were scoped to the GitHub repo or the Linear team in Orca, and that scope syntax was not verified here. The score summary's weekly trigger is a placeholder cadence to be confirmed by the owner.

Authored by AI
