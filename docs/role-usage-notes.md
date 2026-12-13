# Role usage notes

What each role contributed on the first day of real runs of one working setup, and a first opinion on which roles earn their place. It is one project, six small tickets, all easy copy or front-end changes, so treat it as a starting point for your own audit, not as evidence.

Source: the factory log (`logs/factory.jsonl`, about 160 lines) plus the PR and ticket records. Test tickets, the idea lane test and the repair path tests are noted but not counted. "Outcome change" means the stage's output changed what happened: scope cut, fix pushed, merge blocked or corrected.

| Role | Stage runs | Passes | Failures | Outcome changes |
|---|---|---|---|---|
| Factory Lead (orchestrator) | no stage worker; 7 claims, 6 PR merges, 3 PR repair rounds on one ticket by lead chats | n/a | n/a | n/a |
| Lightweight Triage | 7 | 6 proceed | 1 (model id error on a first run) | 0 |
| Architect | 7 | 6 | 1 (model id error on a first run) | 1 (two of six items were already done, scope cut) |
| Spec Validator | 6 | 6 approved | 0 (no rejections) | 0 (minor wording notes, non-blocking) |
| Developer | 6 | 6 | 0 | n/a (it does the work; one wrong "pre-existing failure" claim, corrected by QA) |
| QA Validator | 6 | 6 pass | 0 | 1 (a low contrast focus outline noted, fixed before merge) |
| Code Reviewer | 6 worker runs, plus 2 bot route attempts (1 refused on model id, 1 approved) | 6 approved | 0 changes requested | 0 blocking (flagged injected text once, a commit scope nit once) |
| PR Maintenance | 2 (a contrast fix, and the bot fixing a test PR) | 2 | 0 | 2 |
| Complex Escalation | 2 (a worker fixed a test PR; the bot handoff stalled waiting for owner approval) | 1 | 1 | 1 (test only) |

Notes: one ticket needed three extra repair rounds (PR body, title, branch update) by lead and event chats, which the table does not credit to PR Maintenance. The idea lane ran once: the Architect model wrote the spec and the Spec Validator model added ten open questions and a split check, which was the Spec Validator's most useful output so far.

## Do Triage and Spec Validator earn their place?

**Triage: not as a separate stage for owner-curated tickets.** Seven runs, six proceeded, nothing was stopped or changed. Every ticket was small and already labeled `agent-ready` by the owner, so there was nothing to filter. It is cheap and takes a couple of minutes. A reasonable alternative is to fold a "clear, small, in scope, otherwise needs-human" check into the Architect prompt for owner-curated tickets, and keep the Triage role for tickets whose scope is unknown (tickets created by other people, imported issues).

**Spec Validator: only for bigger work.** Six approvals, zero rejections. It added two small wording catches and a few optional notes, none of which changed an outcome. Its idea-lane criteria pass was genuinely useful. A reasonable policy is to run it for M and L tickets, data or migration work, and idea-lane criteria, and skip it for XS and S single-file copy changes.

Caveat: six tickets, all easy, no data or migration work. No rejections may reflect easy tickets and a strong plan rather than a useless validator, so revisit after tickets with real risk have run.

Authored by AI
