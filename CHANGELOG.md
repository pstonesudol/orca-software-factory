# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `bin/overlap.sh` rejects a readable plan with no usable `## Files to change` file list with exit 3 before any forge call or claim write, and the developer prompt names the ordered pre-handoff checks (lint, typecheck, unit tests, planned e2e specs, shellcheck only for shell repositories, plan or policy extras) and requires one PASS, FAIL or SKIPPED line per check with the exact command.
- `bin/release-holds.sh` runs in the health sweep right after `bin/approvals.sh`: it rechecks claims held on an overlapping pull request, an overlapping ticket or a recorded blocker ticket, releases the hold and starts the next stage when the blocker merged, closed, or is Done or Canceled, reserves a free global implementation slot before lifting the hold (leaving the claim parked when `limits.maxConcurrentImplementations` is full), checks the global active claim list across repositories, leaves owner-decision holds untouched, never clears `blockerIssue` before the gate decides, and fails closed when a blocker cannot be read; the overlap gate skips claims whose Linear ticket is Done or Canceled, `blockerIssue` holds always read Linear state, `blockerIssue` and overlap holds are reported as waiting for their blocker instead of an owner decision, and `bin/release-holds.sh --dry` is listed with the other installer dry runs.
- `bin/watchdog.sh` no longer counts time waiting on checks that are queued or in progress toward `limits.stageTimeoutMinutes`, never releases a claim whose pull request received a push inside the window, caps that CI wait at `limits.ciWaitMaxMinutes` (default 60) from the head push (scoped to the current head and reset on stage change or reclaim), enforces that deadline independently of a stage heartbeat, lets a permanent CI failure reach stalled-claim handling while failing closed on transient check or open pull request read failures, and `bin/recover.sh` preserves the same bounded pending-CI and fresh-push exemptions.
- `bin/worker-report.sh` prints workers per merged pull request from `logs/factory.jsonl`. Each worker start now logs one line with `event`, ticket, stage, model and dispatch, plus `cost` only when the provider reports one, and the merged line carries `event` and `pr`.
- Open source essentials: CI and MIT badges, a contributing guide, a code of conduct, a security policy with a contact, a changelog and issue templates.
- A "Further improvements" list in the README covering the security policy, issue templates and changelog.
- `bin/clear-approval.sh` now voids the recorded code review as well as clearing a stale owner approval when a maintenance push changes the pull request's own code, at any claim stage and before the pull request goes back to code review.
- Held claims (`onHold` true) no longer count against `limits.maxConcurrentImplementations`; `limits.maxHeldClaims` (default 10) caps parked claims, `claimctl.sh active --summary` and `claimctl.sh held` report the split, and the intake precheck stops when either cap is reached.
- Policy `overlap.enabled` (a real JSON boolean, default true, with a per-repository override) can turn the overlap gate off so nothing new is held and existing overlap holds lift, and `overlap.ignore` lists path globs that never cause a hold; the intake precheck wakes a parked claim when the gate is off or every recorded overlap path is ignored.

[Unreleased]: https://github.com/pstonesudol/orca-software-factory/commits/main
