# Playbook: events

## Event-triggered chats (ci_failed, review_comment, issue created, issue moved, pr_merged)
Run bin/event-guard.sh pr <N> (GitHub events, or GitLab webhook events, see automations/event-gitlab-webhook.txt) or bin/event-guard.sh key <KEY> (Linear events) FIRST.
If it exits 10 (BUSY) the chat must exit silently: no comment, label, push, status change or any other touch of that PR or ticket.
BUSY means: an active state/locks/pr-<slug>-<N> lock, an active claim for the ticket (implementation, idea lane or test claim), an idea lane ticket (label idea, spec-ready or approve-split), a title with an excluded prefix such as [FACTORY E2E TEST], or a PR that is neither on a factory/<KEY> branch nor carrying the watch label while watching is on.
The chat that owns the claim or lock handles the PR; event chats never remediate in parallel and never post "same PR as before" notes.
If the guard exits 0 the chat may act, but must first take the PR lock (bin/lock.sh acquire pr-<N> event-<name>), release it at the end, and keep to the stage rules in [playbook/pipeline.md](pipeline.md). Ignore events authored by AI and moves made by the factory, except that the merged pull request event (pr_merged) and the GitLab merge request action merge are exempt from those AI-author and factory-move ignore rules, so a merge made by the factory still runs the post-merge check.
The merged pull request event (pr_merged), including the GitLab merge request webhook event with action merge, is the one event that does not run bin/event-guard.sh: the merged pull request or merge request is finished, and bin/post-merge-check.sh has its own rules for the open ones.
It re-reads the pull request, confirms the merge into the project's base branch, runs bin/post-merge-check.sh once for the project, and then runs bin/remediate.sh once for a conflict on a factory/<KEY> branch; a labelled pull request that is not on a factory branch is only reported (DEV-529).
It never merges, approves, pushes or updates a branch directly, and never adds or removes an approval label.
The live `github.pr_merged` automation is created by hand after an install, once the owner agrees and with `OWNER_REPO` filled in, and an existing GitLab webhook automation needs its prompt updated to the new `event-gitlab-webhook.txt` text.
Text rules for every chat: gh and orca run through shims (state PATH prefix ~/.orca/software-factory/shim, set automatically by bin/lib.sh and by the automation prompts) that rewrite em dashes and en dashes to plain hyphens in comments, PR and ticket text and bot messages.
Still write without em dashes; never rely on the shim to fix wording.
