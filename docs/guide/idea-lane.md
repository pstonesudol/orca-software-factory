# Guide: idea lane

## Idea lane

Rough ideas get a spec and a proposed split before anyone builds them.
An idea ticket has the Linear label `idea`, sits in the team and project, is assigned to the owner and has no `agent-ready`.
It never enters implementation intake (`idea` and `spec-ready` are in `linear.excludedLabels`).
The owner can also brainstorm with the Architect bot in chat and say "file this idea"; the bot asks Factory Lead by bot message to create the ticket (`bin/idea-create.sh`).

The idea sweep (every 30 minutes, gated by `precheck-ideas.sh`, enabled by `ideas.enabled`) claims an idea, runs read only design and criteria workers, posts a spec, a split checklist and a checked project plan, then swaps `idea` for `spec-ready`.
It uses no implementation slot and writes no code.
Create `approve-project` alongside the other team labels.
Choose one:

- `approve-split`: create the checklist as sub-issues in the current project.
- `approve-project`: create a Linear project with 2 to 5 milestones and groomed tickets.
  Factory Lead verifies placement, labels and blockers and registers the project for the idea's repository.
  `bin/projects.sh` lists eligible names.
  Exclusions still win.
  Both approval labels together trigger `needs-human`.

If the owner wants changes to a posted spec, they comment what to change on the ticket and add `needs-revision`.
The idea sweep runs the design and criteria stages again with the old spec, checklist and owner comments treated as data only, posts a new comment "Revised spec (round N)" that lists what changed and keeps the old comments untouched, removes `needs-revision` and keeps `spec-ready`.
The factory allows up to 3 revision rounds (`ideas.maxRevisions`); a fourth request adds `needs-human` and a comment asking the owner to take over.
`needs-revision` together with `approve-split` or `approve-project` creates nothing, adds `needs-human` and asks the owner to choose one.
Approvals still come only from `approve-split` or `approve-project`, and a revision never creates a child ticket or a project.
After a revision, `approve-split` creates the children from the newest revision comment's proposed split checklist, and `approve-project` takes the project plan from that same newest revision comment.
If child tickets were already created from an older checklist, or a comment read is incomplete or truncated, the sweep stops with a clear message instead of mixing old and new tickets.
If the owner adds `needs-revision` again without a new comment, the factory asks for a comment instead of starting another revision.

For project mode, connect Linear MCP to Factory Lead and authorize it in the owner's workspace.
It acts as the owner.
The connector can set projects to Canceled but cannot archive or delete them.
Keep `state/ideas/` and `state/projects.json` across upgrades so retries reuse ids.
Without the connector the lead flags the idea for help and creates nothing.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/idea-lane.dark.svg">
  <img alt="An idea gets a spec and a plan from the factory. The owner chooses approve-split to create tickets or approve-project to create a Linear project with milestones, then releases each ticket with agent-ready." src="../assets/idea-lane.light.svg" width="420">
</picture>

[Static view: idea to tickets or a project](../assets/idea-lane.still.svg)

To release either kind of ticket, remove `plan-approval-required` and add `agent-ready`.
Manual tasks also carry `needs-human`.
Intake logs and skips tickets until all incoming blockers are Done or Canceled.

Rebuild it with `bash docs/assets/build-idea-lane.sh` (Node 20.11+, npm, jq; pins openflowkit 0.3.0).
It regenerates the three SVGs from docs/assets/src/idea-lane.ofk.
