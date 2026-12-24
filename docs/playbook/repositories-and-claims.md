# Playbook: repositories and claims

## Repository selection
For intake and ideas visit every name printed by `bin/projects.sh`, including verified projects that inherit their source repository settings.
Health and slot counting run once per policy repository.
Match events to the exact project or repository identifier (the `github` owner/repo, or the GitLab `host` and `project`).
For each project use its team, path, forge (github or gitlab), github or host/project, baseBranch, checksRe and requiredCheckCount.
Set FACTORY_PROJECT to the exact Linear project name for every project-specific command, including event guards, idea workers and ticket helpers.
If the target is ambiguous, stop.
Run global sweeps and count global slots with FACTORY_PROJECT unset.
Use testCommands for local checks and prTitleRule for titles when specified.

## Claim (atomic, dedup)
1. Pick eligible issues per policy (the configured team and project, state Todo (linear.eligibleStates), label agent-ready, title not starting with a prefix in linear.excludedTitlePrefixes such as [FACTORY E2E TEST] (never claim or implement those), assignee per linear.assignee where "me" is the owner, no excluded label, and in linear.onlyIssues when that list is non-empty), ordered by priority then createdAt, then dependencies.
2. Count only claims that can progress: run `FACTORY_PROJECT= bin/claimctl.sh active --summary`, or subtract `bin/claimctl.sh held` from `bin/claimctl.sh active`.
   Stop when the active count reaches limits.maxConcurrentImplementations, and claim nothing when the held count has reached limits.maxHeldClaims; say which cap stopped the sweep and report both numbers in sweep summaries (for example, 2 active, 3 held).
3. Claim with bin/claimctl.sh claim <ISSUE>.
   Both precheck and claim read `orca linear issue <ISSUE> --relations --json`.
   Skip and log until all incoming blockers are Done or Canceled, including split and project tickets.
   Never proceed on unreadable relations.
   Claim creates state/claims/<slug>/<ISSUE>/state.json atomically by creating its directory and winning an exclusive token file there with noclobber.
   If it fails, skip.
   Then set Linear status to claimState and add the comment "Claimed by Software Factory.
   Authored by AI".
   Keep the assignee unchanged.
4. If a worktree and branch factory/<ISSUE> already exist from an earlier attempt, reuse them.
