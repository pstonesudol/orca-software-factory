# Playbook: release and holds

## Release rule, ops-only tickets, linear access, precheck codes
- Releasing a child ticket from the idea lane to the factory takes TWO changes by the owner: remove plan-approval-required (that is the plan approval) AND add agent-ready.
  With plan-approval-required still on, intake never claims it, even with agent-ready present (excludedLabels).
- Ops-only tickets: when the split contains a ticket that is not a code change (a console or infrastructure setting, a permission, an owner action), start its description with "[ops only]" in the split checklist ("- [ ] Title (size: XS) :: [ops only] what is done").
  bin/idea-split.sh then creates it with needs-human as well as plan-approval-required, so neither intake nor triage wastes a run on it.
  A triage worker that finds a ticket is not a code change labels it needs-human, comments why, releases the claim, and the issue returns to Todo; remove agent-ready from it so it is not reclaimed.
- Linear access: every bot may read Linear with orca linear.
  Only Factory Lead writes to it (status, labels, comments, assignee, issues); other bots report to Factory Lead by reply or handoff.
  This is a standing rule in each bot's SOUL.md.
- Prechecks (precheck-intake.sh, precheck-ideas.sh, precheck-health.sh, precheck-approvals.sh) use exit codes: 0 means work exists and the AI wakes, 1 means nothing to do, 2 means the precheck itself is broken and the reason is on stderr; never read 2 as "no work".
  They set their own PATH because the automation runner has a minimal one.
  On 2026-12-01 the intake sweep skipped ticket <TEAM>-<n> three times (9:15, 9:30, 9:45 PM) because the runner PATH lacked the Orca bin directory, `orca` was not found and the error was hidden, so the precheck exited 1 as if there were no work.
  Test any precheck with: env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-x.sh

### Held tickets: one Architect round
When a triage hold has open design questions, run `bin/held-answer.sh <KEY>` after recording `heldQuestions` on the claim and releasing it with `needs-human`.
`heldRound` counts completed rounds: leave it unset (or 0) on the first hold, and record `heldRound 1` only after the Architect round has been used, so the first hold asks the Architect (round 1) and the second hold escalates to the owner (round 2).
It prints one JSON object with `round`, `questions`, the matched `ownerOnlyTopics` and `nextStep`, and changes nothing itself.
- `nextStep` `ask-architect` (exit 0): send the question to the Architect bot with `orca orchestration send --to bot:Architect --chat new --type question`, including the ticket key, the questions and the plan path (FACTORY_PLAN.md), and raise no Needs-you item yet.
  The Architect only replies by bot message; it never writes to Linear.
  The Factory Lead reads the reply, posts it on the Linear ticket with a reason for each answer and ending with "Authored by AI", records the posted answer text on the claim before removing `needs-human` so intake claims the ticket again, and records `heldAnsweredBy architect` and `heldOutcome released` on the claim plus one `logs/factory.jsonl` line with the ticket, the round, who answered and the outcome.
  Store the answer with `bin/claimctl.sh set-json <KEY> heldAnswer "$(jq -Rs . <file>)"`, never `set-field`, which turns an answer such as `true` or `5` into a non-string.
  Each answer restates its question briefly.
  A later round is appended to the existing `heldAnswer` text under a round heading, never written over it.
  Record the completed round and outcome on the claim with `bin/claimctl.sh set-field`: `heldAnsweredBy architect`, `heldOutcome released` and `heldRound 1`.
- `nextStep` `escalate` (exit 3), on round 2 or any owner-only match: do not ask the Architect again.
  Create the Needs-you item instead with `orca bot item add --title '<plain-words ticket title>' --done-means '<what the owner decides>'`, then `orca bot item set <n> --status needs-you --comment '<questions and partial answers>' --ask '<question?>' [--option '<choice>']`, one `--ask` per open question, attaching the Architect's earlier answer from `previousAnswer` when there was one.
  The Factory Lead links the Linear ticket to every card about one ticket with `orca bot item link <n> '<Linear issue URL>'`.
  One card carries exactly one Linear ticket link.
  Without that link the status report shows the question with a null ticket key.
  Record `heldAnsweredBy owner` and `heldOutcome escalated` on the claim and write the same `logs/factory.jsonl` line with the ticket, the round, who answered and the outcome.
  When the owner answers, post the answer on the Linear ticket ending with "Authored by AI", store the posted answer text in `heldAnswer` with `bin/claimctl.sh set-json <KEY> heldAnswer "$(jq -Rs . <file>)"`, then set `heldOutcome released` with `bin/claimctl.sh set-field`, keeping `heldAnsweredBy owner`, before removing `needs-human` so intake claims the ticket again, and write the same `logs/factory.jsonl` line with the ticket, the round, who answered and the outcome.
  The same rules apply: never use `set-field` for `heldAnswer` because it turns an answer such as `true` or `5` into a non-string, each answer restates its question briefly, and a later round is appended to the existing text under a round heading, never written over it.
- A question that matches a word in policy `heldAnswers.ownerOnlyTopics` (case-insensitive whole words; defaults include merge, approval, security, delete, money, model, limit, production, priority, priorities, choice, choices, alternative and alternatives) or carries the `(owner)` marker copied from a ticket line the owner marked as an owner decision goes straight to the owner and is never sent to the Architect.
- The hold uses `needs-human` and the claim's `held*` fields (`heldQuestions`, `heldRound`, `heldAnsweredBy`, `heldOutcome`, `heldAnswer`), never `onHold`, which is reserved for the overlap gate, owner-decision parks and recorded waits and counts against `limits.maxHeldClaims`.
To park a claim waiting for another pull request or ticket, set the hold with `bin/claimctl.sh set-field <KEY> onHold true` first, then record the reason with `bin/claimctl.sh set-field <KEY> waitingForPr 144` or `bin/claimctl.sh set-field <KEY> waitingForIssue DEV-271`.
That order matters because `set-field onHold true` clears any stale `overlapPr`, `overlapIssue`, `blockerIssue`, `waitingForPr` and `waitingForIssue` before the new hold starts.
The report then shows `waiting-other-work` with reason `on hold, waiting for a recorded pull request or ticket` and names what it waits for in `blockedBy`, not `needs-you-decision`.
This covers the "waits for pull request 144, then gets a conflict fix" case, and no sweep lifts this hold, so the owner or Factory Lead does the conflict fix by hand and resumes the claim with `bin/claimctl.sh set-field <KEY> onHold false`, which deletes `waitingForPr` and `waitingForIssue` so the resumed claim is no longer reported as waiting on other work.
- `bin/stage.sh` puts `heldAnswer` in the spec of every stage, including triage and fix, in a labelled block that wins over the ticket text where they differ but never overrides the stage instructions or the Rules line, and stops the stage with an error when the recorded answer cannot be read.

## Listing and releasing owner tickets
- `bin/owner-release.sh list --json [--sf DIR]` lists the owner's open tickets in every configured project that lack `agent-ready` and are not ideas, spec-ready or finished, with their project, state, blockers and any recorded needs-human questions.
  It reads every page and reports a failed read as an error naming the project, never as a short list, and unreadable blockers are shown as unknown.
- `bin/owner-release.sh release KEY --json [--sf DIR]` releases one ticket by removing `plan-approval-required`, moving it to the first `linear.eligibleStates` entry when it is not already eligible and adding `agent-ready` last.
  It refuses ideas, `needs-human`, finished tickets, unknown projects and tickets with an active claim, never removes `needs-human`, and is safe to run again.
- Release is refused unless `dashboard.actions.release` is the JSON boolean `true`; the switch is `false` by default, and `list` still works while it is off and reports `releaseEnabled`.
- Bots may run `bin/owner-release.sh list`, but bots must never run `bin/owner-release.sh release`; only the owner runs release.
  The release answer is described in [docs/OWNER-RELEASE-JSON.md](../OWNER-RELEASE-JSON.md).

## Script-first prechecks and handoffs
The intake and health prechecks still exit 0 for work, 1 for nothing and 2 for a broken read, and every exit 0 prints one `wake` line naming a reason and the key or pull request, such as `eligible KEY`.
`bin/sweep.sh` never exits 2: a missing `jq` or unreadable policy prints the reason and exits 0 so a session sees it, and a script failure becomes a report with the script name, exit code and last 20 lines.
A script-started worker with `leadPending` equal to its dispatch waits for one session; `bin/recover.sh` and `bin/remediate.sh` skip it with no attempt charged, and once the worker has settled or asked a question, `bin/watchdog.sh` keeps it for `limits.stageTimeoutMinutes` from `leadReadyAt`, or from `leadTakenAt` when a session took that same signal later (recorded in `leadTakenFor`), or until the hard cap before releasing it with needs-human, while a live worker with no pending question keeps the usual live-worker checks.
An unreadable worker in `bin/handoffs.sh list` is reported as kept, never as settled, and `bin/handoffs.sh take` fails when the claim moved on or that same handoff signal was taken less than 30 minutes ago.
A `question` handoff tells the session to find the pending question with `orca orchestration inbox --pending-questions --json` and answer it with `orca orchestration reply --id <message id> --body '<answer>'`.
`bin/handoffs.sh take` records the signal in `leadTakenFor`, so a later result or a second question is listed again without waiting 30 minutes.
