# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- A ticket carrying the Linear label `docs-only` now skips the `triage` and `spec` stages as a union with any policy skip list, records the reason per stage on the claim, and shows `docs-only label` or `the policy asked for it` in logs and the PR skip line. Configure the label with `stages.docsOnlyLabel` (an empty string turns it off).
- `prechecks/precheck-approvals.sh`, `automations/approval-sweep.txt` and the approval sweep automation command check for an owner merge approval every minute and wake the AI only when a covered claim in `awaiting-approval` has a signal that `bin/approvals.sh` would accept, read only, skipping excluded projects by key and `owner/repo` and repositories with `allowBotMerge` false.
- `bin/overlap.sh` rejects a readable plan with no usable `## Files to change` file list with exit 3 before any forge call or claim write, and the developer prompt names the ordered pre-handoff checks (lint, typecheck, unit tests, planned e2e specs, shellcheck only for shell repositories, plan or policy extras) and requires one PASS, FAIL or SKIPPED line per check with the exact command.
- `bin/watchdog.sh` no longer counts time waiting on checks that are queued or in progress toward `limits.stageTimeoutMinutes`, never releases a claim whose pull request received a push inside the window, caps that CI wait at `limits.ciWaitMaxMinutes` (default 60) from the head push (scoped to the current head and reset on stage change or reclaim), enforces that deadline independently of a stage heartbeat, lets a permanent CI failure reach stalled-claim handling while failing closed on transient check or open pull request read failures, and `bin/recover.sh` preserves the same bounded pending-CI and fresh-push exemptions.
- `bin/worker-report.sh` prints workers per merged pull request from `logs/factory.jsonl`. Each worker start now logs one line with `event`, ticket, stage, model and dispatch, plus `cost` only when the provider reports one, and the merged line carries `event` and `pr`.
- Open source essentials: CI and MIT badges, a contributing guide, a code of conduct, a security policy with a contact, a changelog and issue templates.
- A "Further improvements" list in the README covering the security policy, issue templates and changelog.
- `bin/clear-approval.sh` now voids the recorded code review as well as clearing a stale owner approval when a maintenance push changes the pull request's own code, at any claim stage and before the pull request goes back to code review.
- Held claims (`onHold` true) no longer count against `limits.maxConcurrentImplementations`; `limits.maxHeldClaims` (default 10) caps parked claims, `claimctl.sh active --summary` and `claimctl.sh held` report the split, and the intake precheck stops when either cap is reached.
- Policy `overlap.enabled` (a real JSON boolean, default true, with a per-repository override) can turn the overlap gate off so nothing new is held and existing overlap holds lift, and `overlap.ignore` lists path globs that never cause a hold; the intake precheck wakes a parked claim when the gate is off or every recorded overlap path is ignored.
- `bin/review-stage.sh finish` accepts a late Code Reviewer bot reply for the current head while the fallback worker reviewer is still live and stops that worker (if the stop fails, it accepts only when a successful worker-show reports the worker settled; a live or unreadable status exits 5 without posting), ignores a late reply after the worker review is posted, an invalid late reply while the fallback worker is still live, or no live review worker, `start` clears `reviewPostedHead` so an explicit new bot review is not discarded as already posted, and `bin/review-comment.sh` records `reviewPostedHead` and `reviewPostedAt` for both verdicts; `stageRouting.botReplyTimeoutMinutes` (3 to 30, default 10) is read through one shared helper and validated by `setup/validate-policy.sh`.
- `bin/held-answer.sh` and policy `heldAnswers.ownerOnlyTopics` give a held triage ticket one Architect round before escalating to the owner, with `bin/claimctl.sh set-json` for list-valued claim fields.

### Fixed

- Base-only updates from the base branch keep the owner's merge approval and the carried factory review when the PR's own change is unchanged: the shape fingerprint no longer includes the @@ section context text that a base edit above a hunk can change (pull request 74 lost its approval though its own change was identical), the base-window remap uses each base hunk's actually edited old-line span so a PR hunk starting in a base hunk's unchanged leading or trailing context is shifted by the accumulated offset instead of being voided, malformed or truncated base hunk bodies fall back conservatively to the whole header old range, and approval void logs and comments in `bin/merge.sh` and `bin/clear-approval.sh` now name the reason (patch id differs, patch shape differs, hunk headers changed with no base movement, base did not touch a file, hunk position not explained, compare refused, or a missing or unreadable fingerprint).

[Unreleased]: https://github.com/pstonesudol/orca-software-factory/commits/main
