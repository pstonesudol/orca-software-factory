# DEV-553: Why Factory Lead chats stay open

## 1. Summary and recommendation

On 2026-12-21 at 21:48 ET (2026-12-22 02:48 UTC), `Factory Lead` had 1,891 chats: 1,639 open and 252 closed. The open pile is almost entirely scheduled sweeps: 925 intake chats, 825 health chats, 65 idea chats and 24 conflict-check chats account for 1,839 of 1,891 (97%). Only four chats came from event automations, and the other three event automations (`github.review_comment`, `linear.issue_created`, `linear.issue_moved`) plus the GitLab webhook have zero chats. Orca does close chats, but not on a useful schedule for this factory: all 252 closed chats are sweep runs last active from 2026-12-14 onward, while orca also keeps 1,637 of the 1,639 open chats as background sessions even though their runs finished long ago. The JSON has no close timestamp and no source/automation field, so sources were classified by run title and first ask.

**Recommendation:** Keep the event automations on new chats with `--results-to thread` and keep the precheck gates, file the draft Orca request below for chat close/archive and automation-chat retention, and move the high-frequency sweeps to one dedicated reused chat per sweep with `--runs-in chat:<id>` starting with health (the largest open-chat source at 761 open, and 0 of its latest 100 prechecks skipped) only as a staged owner-approved trial that accepts the long-context cost and the risk that a closed reused chat fails later runs until the automation is edited.

## 2. Method and data snapshot

- Snapshot command time: 2026-12-21 21:48:38 ET (2026-12-22 02:48:38 UTC), Orca 1.4.318.
- Commands: `orca bot chats --bot "Factory Lead" --json` (1,639 chats, all open) and `... --all --json` (1,891 chats, 252 closed). Counts are a point-in-time snapshot; the open count moved to 1,640 while finishing the report.
- Other read-only inputs: `orca --version`, `orca bot --help`, `orca bot chats --help`, `orca bot chats open --help`, `orca bot asks --help`, `orca automations --help`, `orca automations list`, `show`, `runs`, `trigger-options`, `create|edit|remove|run|cancel-run|runs|show|list --help`, `orca chat --help`, `orca chat rename --help`, `orca agent --help`, `orca agent list|show --help`, `orca workspace cleanup --help` and its `rules|preview|run|report` help, `orca skills get orca-cli`, `orca skills get orca-cli --reference automations`, `orca workspace cleanup rules --json`, `report --json` and `preview --json`. Factory inputs: `automations/README.md`, `automations/create-automations.sh`, `~/.orca/software-factory/logs/factory.jsonl` and read-only Orca session metadata.
- JSON chat fields: `id`, `title`, `lastActivityAt`, `lastAsked`, `lastSaid`, `home`, `homeOf`, `self`, `closed`, `reason`. There is no automation id, trigger/source, createdAt or closedAt field. Closed rows only carried `reason: "ended"`.
- Classification order: run-title prefix for the named automations; title plus first ask for the 44 Architect approval-watch runs and one wake run; Home flag/title for Home Chat; handoff subject for one chat; the remaining one chat was unclassified. A chat is counted on the local ET day of its `lastActivityAt` (the only date in the JSON), not its creation day.
- Limits: a chat that received later worker or item mail has the day of its last activity, not its start day. The 44 approval-watch runs and 1 wake run belong to automations that are not in the current `orca automations list`; they are counted separately rather than matched to the README automations. Run history returned the latest 100 runs per automation (407 rows with 7 event runs), so precheck counts cover that window only. No live automation, chat or Orca data file was changed.

## 3. Answer 1: sources and counts

Table 1. Chats by source in the snapshot.

| Source | Open | Closed | Total |
|---|---:|---:|---:|
| Factory intake sweep | 742 | 183 | 925 |
| Factory health sweep | 761 | 64 | 825 |
| Factory idea sweep | 62 | 3 | 65 |
| Factory conflict check | 23 | 1 | 24 |
| github.ci_failed event automation | 4 | 0 | 4 |
| Architect approval-watch runs (handoff-derived, not in README) | 44 | 0 | 44 |
| One-time wake automation (DEV-203 step 2) | 0 | 1 | 1 |
| Handoff chat (Architect spike) | 1 | 0 | 1 |
| Home Chat | 1 | 0 | 1 |
| Unclassified (`Software Factory`, no ask or reply) | 1 | 0 | 1 |
| **Total** | **1,639** | **252** | **1,891** |

The four other event automations (`github.review_comment`, `linear.issue_created`, `linear.issue_moved`, GitLab webhook) have zero chats. The live `orca automations list` at snapshot had eight automations (four events, conflict check, health, idea, intake); approval sweep and score summary were not installed, and no GitLab webhook was listed. The 44 watch runs are titled `Diagram PRs waiting for approval...`, `CI check PRs...` and `Project PRs...`, with first asks quoting an Architect handoff; they are automation runs from automations that no longer appear in the list. The unclassified chat is one old chat with an empty ask/reply; its source cannot be recovered from the JSON.

Table 2. Chats by last-activity day (America/New_York) and source. `Other` is the last six rows of Table 1 combined.

| Day | Intake | Health | Idea | Conflict | Other | Total | Closed |
|---|---:|---:|---:|---:|---:|---:|---:|
| 12-01 | 6 | 13 | 1 | 0 | 4 | 24 | 0 |
| 12-02 | 0 | 24 | 0 | 0 | 0 | 24 | 0 |
| 12-03 | 0 | 10 | 0 | 0 | 0 | 10 | 0 |
| 12-09 | 0 | 3 | 0 | 0 | 0 | 3 | 0 |
| 12-10 | 13 | 24 | 3 | 0 | 0 | 40 | 0 |
| 12-11 | 0 | 24 | 0 | 0 | 0 | 24 | 0 |
| 12-12 | 0 | 23 | 0 | 0 | 0 | 23 | 0 |
| 12-13 | 23 | 24 | 2 | 0 | 1 | 50 | 0 |
| 12-14 | 580 | 49 | 5 | 2 | 13 | 649 | 197 |
| 12-15 | 95 | 46 | 1 | 0 | 5 | 147 | 2 |
| 12-16 | 56 | 50 | 0 | 5 | 16 | 127 | 7 |
| 12-17 | 20 | 192 | 44 | 6 | 11 | 273 | 8 |
| 12-19 | 57 | 185 | 9 | 0 | 0 | 251 | 32 |
| 12-20 | 54 | 96 | 0 | 1 | 0 | 151 | 4 |
| 12-21 | 21 | 62 | 0 | 10 | 2 | 95 | 2 |
| **Total** | **925** | **825** | **65** | **24** | **52** | **1,891** | **252** |

No chats had activity on 12-04 through 12-08 or 12-18 ET. 12-21 covers only through 21:48 ET. The 12-14 spike (580 intake chats) is far above the current `*/10` cadence and dominates historical intake volume. After the DEV-533 and DEV-535 changes on 12-20 and 12-21 (work-aware prechecks and slower cadences), the daily total fell from 251 on 12-19 and 151 on 12-20 to 95 on 12-21, and idea dropped to zero chats on 12-20 and 12-21. Health stayed high (62 on 12-21) because its precheck still returned exit 0 on every recent run.

Cross-checks: the latest intake chat title (`run 9685`) matches the latest completed intake run; health `run 827` matches the latest completed health run. `orca automations runs` shows the effect of the gates: in the latest 100 runs of each scheduled automation (400 runs), 277 were `skipped_precheck` and never started a chat, 121 completed and 2 dispatch-failed: intake 83 skipped / 17 completed, idea 100 skipped, conflict 94 skipped / 6 completed, health 0 skipped / 98 completed / 2 dispatch-failed. The seven `github.ci_failed` runs map to only four chats because later runs on the same thread reuse the chat session. `~/.orca/software-factory/logs/factory.jsonl` has 4,977 rows and records in-run stages (104 `health-sweep` entries), but it is written inside started runs and has no row for skipped prechecks, so it is not a chat-start ledger.

## 4. Answer 2: when Orca closes a chat, and why these stay open

- **Documented:** `orca bot chats --help` says closed chats take no mail and are hidden unless `--all`, naming "earlier Home Chats and chats Orca closed once finished or quiet". `orca bot chats open --help` says it gives a chat its tab back and "works for a running chat that is not shown ... and for most closed chats, such as a task chat Orca closed once its task finished." `orca automations cancel-run --help` says a run still starting is refused until it has started, and that cancel-run "does not stop an agent that is still working; close its chat or terminal for that", with no CLI chat-close command. No help text or bundled skill guide documents a quiet threshold, retention period or auto-close setting.
- **Observed:** `closed` is a live listing state, not a stored close event: compared with open chats, the closed set has no close timestamp and only `reason: "ended"`. All 252 closed chats are sweep runs (183 intake, 64 health, 3 idea, 1 conflict, 1 wake); none are the 4 event chats, 44 watch runs, Home Chat, handoff chat or unclassified chat. Their last activity is 2026-12-14 through 2026-12-21; no chat older than 2026-12-14 is closed, while open chats date back to 2026-12-01. In read-only local Orca session metadata, 1,637 of the 1,639 open chats (plus 2 visible tabs) are held as background sessions, and 0 of the 252 closed chats are visible or in the background table. Closed chats can therefore still exist and be reopened, but are neither shown nor backgrounded.
- **Observed:** the closed/open split is not explained by run outcome: in the retained run history, intake run 9630 and health run 805 both completed normally and are closed, while 126 other completed runs are open; skipped precheck runs have no chat at all. The factory prompt and scripts contain no chat-close call, and no factory script or automation closes chats.
- **Guess:** a chat becomes closed when its session tab is retired and it is not kept in the background (closing the tab after opening it, replacing an earlier Home Chat, deleting its workspace, or Orca retiring it after it finishes or goes quiet). The cluster of 197 closures with last activity on 12-14 suggests a tab-state change or migration around then, but the JSON cannot prove which trigger closed each batch. Most chats stay open because Orca backgrounds finished automation runs instead of closing them, so 1,639 finished chats remain addressable and listed; the help phrase "once finished or quiet" describes an exception path, not the normal fate of these sweep chats.

## 5. Answer 3: can the factory create fewer chats?

### Options from the documented CLI

- `--runs-in chat:<id>` (one chat per sweep): `orca automations create --help` and the automation reference say `--runs-in chat` continues the bot's Chat (its Home Chat in normal use), and `chat:<id>` continues that existing chat; a run whose chat was closed fails rather than going elsewhere. A dedicated chat id per sweep avoids mixing sweeps, but it must stay open; `--runs-in chat` would mix all sweeps and owner handoffs into Home Chat. Rotation requires editing the automation to another chat id, and there is no documented command to close the old one.
- `--reuse-session`: documented only for existing-workspace automations ("Use `--reuse-session` only with existing-workspace automations to submit later runs to the previous live automation session when it is still available"; skill guide: only for existing-workspace automations, falling back to a fresh session if the terminal is gone). Bot automations select their conversation with `--runs-in`, and `show` reports `reuseSession: false`; the help does not offer `--reuse-session` as a bot-chat mechanism, so it is not an applicable switch for `--bot` automations.
- One chat per ticket for events: already effectively in place. `--results-to thread` is the default for event-only automations that start a new conversation, and later events on the same thread/PR/issue run in the chat that owns the thread when one is open. Observed: 7 `github.ci_failed` runs used 4 chats, all still open. Events are not the pile and need no change.
- Precheck gates: already avoid most runs where installed. Latest 100 retained runs per automation: 277 of 400 skipped before starting (69%); idea 100/100, conflict 94/100, intake 83/100, health 0/100. A skipped run creates no chat. Health remains the main gap: 825 chats total and 98 of its latest 100 runs started.

### Risks of reusing chats

- **Long context and cost:** one chat per sweep accumulates every run prompt, tool output and reply (health is every 30 minutes, up to 48 turns/day; intake every 10 minutes when not skipped). Context grows until compaction; repeated instructions and history reuse can raise token cost and cause the agent to confuse old and new runs.
- **Mixed tickets:** a single sweep chat still mixes different tickets and claims across time; using `--runs-in chat` (Home Chat) also mixes owner handoffs and questions from all sweeps.
- **Stuck or closed chat blocks every later run:** `chat:<id>` fails if that chat is closed, and a stuck or compacting chat delays the next run; recovering means reopening the chat or editing the automation. This is especially risky for the every-minute approval sweep, where per-run isolation matters and a closed chat would block all approval wakes.
- **Harder audit and rollback:** run output no longer lives in a per-run chat matching the run title; run history still has per-run records, but reading a run's conversation means filtering a long shared transcript. Reverting requires an owner-approved edit per automation.

## 6. Answer 4: is there a supported way to close or archive a chat?

**Checked, read-only, and found no chat close/archive command:** `orca --help`; `orca bot --help` (create, list, set, chats, asks, chats open, reply, connectors, import, tools, post, google-setup, composio); `orca bot chats --help`; `orca bot chats open --help`; `orca bot asks --help`; `orca bot list|set|reply|connectors --help`; `orca automations --help` and `list|show|create|edit|remove|run|cancel-run|runs|trigger-options|watch-pr`; `orca chat --help` and `orca chat rename --help`; `orca agent --help`, `orca agent list|show --help`; `orca terminal close --help`; and the bundled `orca-cli` guide plus automations reference.

- `orca bot chats` only lists, with `--all` showing closed rows; `orca bot chats open` only opens a tab. There is no `close`, `archive` or `delete` chat subcommand, and `orca chat` only has `rename`.
- `orca automations remove` removes an automation "and its run history"; it is not a chat close command. `orca automations cancel-run` marks a run failed and explicitly says to close its chat or terminal, but offers no command to do so. `create`/`edit` expose `--runs-in`, `--results-to`, `--precheck` and `--reuse-session`, but no retention or auto-close setting.
- `orca terminal close` closes terminals and tabs for a workspace, not bot chats.
- `orca workspace cleanup rules --json` is a related settings surface but workspace-only: currently `bot-workspaces` on ("Delete finished bot workspaces", after work lands or 7 idle days), `merged` on, `unchanged` off, `inactive` on (30 days, delete), `automation-runs` off ("Delete finished automation workspaces"), `orchestration-workers` off ("Delete released worker workspaces"). The read-only preview listed 29 worktree rows and no chat rows; the recent cleanup report showed only kept worktrees (bot-work-active, uncommitted changes, waiting). It deletes workspaces and worker worktrees, not chat history, and archive support is not present for workspace rules either.
- Public Orca docs/repository were not reachable from this session (search returned no results); documentation findings come from local Orca 1.4.318 help and bundled guide.

### Draft Orca request (Draft, not sent)

> **Problem:** The `Factory Lead` bot has 1,891 chats (1,639 open, 252 closed) after three weeks, mostly one new chat per scheduled sweep run. The `orca bot chats --help` text says Orca closes chats "once finished or quiet", but finished runs stay open and listed, and `orca bot chats --json` has no close time or automation/source field.
>
> **Numbers (2026-12-21 21:48 ET):** 1,639 open / 252 closed / 1,891 total; intake 925, health 825, idea 65, conflict 24; of the latest 400 scheduled runs, 277 skipped their precheck and 123 created chats.
>
> **Ask:** add `orca bot chats close <id>` (and a safe bulk/filter form such as older than N days or one automation) and/or a documented automation-chat retention setting (keep last N runs or close after N days). Also document the real auto-close rule and expose `closedAt`, close reason and source/automation in `orca bot chats --json` so operators can audit and clean up without editing Orca data files.

## 7. Draft follow-up tickets

**Draft, not created. Title: Trial one reused chat for the Factory health sweep (DEV-xxx).**
Problem: health is the largest open-chat source (761 open, 64 closed; 98 of its latest 100 runs started a chat) and no supported Orca close/archive command exists to drain existing chats. Acceptance: owner approves a time-boxed trial of `--runs-in chat:<id>` with one dedicated open chat for health, keep events on new chats and `--results-to thread`, record context size, cost, failures and any closed-chat failures, and define rollback to `--runs-in new`; no live change is made by this investigation. Size: S.

**Draft, not created. Title: Track the Orca request for bot chat close/archive and automation-chat retention (DEV-xxx).**
Problem: closing or archiving existing Factory Lead chats requires a manual UI action or editing Orca's own data, both unacceptable for routine factory operation; 1,639 chats already remain open. Acceptance: owner decides whether to send the draft Orca request, and if sent, track a supported close/archive command plus retention setting and a documented auto-close rule; any cleanup of existing chats uses only a documented Orca command after owner approval. Size: S.

Authored by AI
