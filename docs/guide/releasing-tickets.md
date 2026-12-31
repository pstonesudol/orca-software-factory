# Guide: releasing tickets

## Releasing tickets, ops-only tickets and Linear access

- **Release rule.**
  A child ticket from the idea lane is built only after the owner makes TWO changes: remove `plan-approval-required` (the plan approval) AND add `agent-ready`.
  With `plan-approval-required` still on, intake never claims it, even with `agent-ready` present.
- **Ops-only tickets.**
  If a ticket in the split is not a code change (a console or infrastructure setting, a permission, an owner action), start its description with `[ops only]` in the split checklist.
  `bin/idea-split.sh` then also labels it `needs-human`, so no triage run is wasted on it.
  A ticket that triage finds is not a code change gets `needs-human`, a comment, and returns to the pickup state; remove `agent-ready` from it so it is not reclaimed.
- **Linear access.**
  Every bot may read Linear with `orca linear`.
  Only Factory Lead writes to Linear (status, labels, comments, assignee, issues).
  Other bots report to Factory Lead by reply or handoff.
  Each bot's `SOUL.md` template in `bots/` carries this rule.
- **Precheck exit codes.**
  0 means work exists, 1 means nothing to do, 2 means the precheck itself is broken (message on stderr).
  Never read 2 as "no work".
  A quiet factory exits 1 on all three: intake ignores tickets with an active or held claim and tickets blocked by an incomplete incoming blocker; health wakes only when `bin/approvals.sh`, `bin/watchdog.sh` or `bin/recover.sh` with `--dry` prints a `WOULD ` line (or recover prints `unknown stage `), an open `factory/*` pull request needs action (orphaned claim, conflict, failing check, unresolved thread or stalled head; a factory-parked `needs-human` pull request wakes only for blockers `bin/remediate.sh` acts on, namely a conflict, an unresolved thread, a changes-requested review or a stale review or approval, not for being behind, an unknown merge state or failing CI alone, and a pending factory label removal still wakes the sweep; `security` is ignored), or `bin/cleanup.sh --pending` finds cleanup waiting; health also reads the Linear ticket labels for a claim left with the owner (ownerAskedAt set, or only the comment pending after the label was delivered) and wakes when `needs-human` is gone (a hand-back), staying quiet while the label is present or the read fails; ideas wakes only on an `IDEA`, `SPLIT` or `PROJECT` line for a valid key.
  A Linear ticket In Progress with no claim directory does not wake health on its own: the sweep reports those when it already woke for another reason.
- **Why sweeps once skipped a ready ticket.**
  The automation runner has a minimal PATH.
  The intake precheck could not find `orca`, the error was hidden, and the precheck exited 1 as if no work existed, so three sweeps in a row skipped an eligible ticket.
  The prechecks now set their own PATH and exit 2 with a message when `jq`, `orca` or Linear fail.
- **Listing and releasing tickets.**
  `bin/owner-release.sh list --json [--sf DIR]` lists the owner's open tickets in every configured project that lack `agent-ready` and are not ideas, spec-ready or finished, with their project, state, blockers and any recorded needs-human questions.
  `bin/owner-release.sh release KEY --json [--sf DIR]` releases one ticket by removing `plan-approval-required`, moving it to the first `linear.eligibleStates` entry when it is not already eligible and adding `agent-ready` last.
  Release refuses ideas, `needs-human`, finished tickets, unknown projects and tickets with an active claim, never removes `needs-human`, and is safe to run again.
  Release is refused unless `dashboard.actions.release` is the JSON boolean `true`; the switch is `false` by default, and `list` still works while it is off and reports `releaseEnabled`.
  Bots may run `bin/owner-release.sh list`, but bots must never run `bin/owner-release.sh release`; only the owner runs release.
  The JSON contract is in [docs/OWNER-RELEASE-JSON.md](../OWNER-RELEASE-JSON.md).
