# Guide: events

## Event chats and text rules

Event automations (CI failed, review comment, Linear issue created or moved) start with `bin/event-guard.sh`. It reports BUSY and the chat exits silently when the PR has an active `pr-<N>` lock, the ticket has an active claim (implementation, idea lane or test), the ticket belongs to the idea lane or has an excluded title prefix, or the PR is neither on a `factory/<KEY>` branch nor carrying the watch label while watching is on.
Only a FREE result lets the chat act, and then it takes the PR lock first, including when the pull request is a labelled outside one.
The merged pull request event is the one event that does not call `bin/event-guard.sh`: the merged pull request is finished, so it re-reads the pull request, confirms the merge into its base branch, runs `bin/post-merge-check.sh` once, hands a conflict on a `factory/<KEY>` branch to `bin/remediate.sh` once, only reports a labelled non-factory pull request, and never merges, approves or pushes.
The live `github.pr_merged` automation is created by hand after an install, once the owner agrees and with `OWNER_REPO` filled in, and an existing GitLab webhook automation needs its prompt updated to the new `event-gitlab-webhook.txt` text.
`gh` and `orca` run through the shims in `shim/` (put first on PATH by `bin/lib.sh`), which rewrite em dashes and en dashes to plain hyphens in comments, PR and ticket text and bot messages; `review-comment.sh` also refuses to post a body that still contains one.

Bots that follow a "change nothing until my owner says so" rule will stop and ask the owner for approval even when Factory Lead says the owner approved.
Approve inside the bot's own chat, or give the bot the permission in its SOUL.md, before relying on a bot handoff that writes to a repo.
