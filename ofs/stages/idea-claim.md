Idea sweep step 1. Run bin/idea-list.sh and take each "IDEA <KEY>" line, at most ideas.maxPerSweep per sweep. If ideas.enabled is not true, report only and stop.

An idea ticket is in the configured team and project, has the label idea, is assigned to the owner, has no agent-ready, and is in any state except Done or Canceled. Claim it with bin/idea-claim.sh <KEY> (atomic, kind idea, comment "Claimed by Software Factory (idea lane)... Authored by AI"). Idea claims use no implementation slot, but the watchdog covers them.

The idea lane never writes code, opens pull requests, creates branches or worktrees, or merges, and never touches a ticket labeled agent-ready. If a step fails twice, label the idea needs-human, comment why and release the claim.
