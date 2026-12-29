# Playbook: conventions

## Reporting to the owner
Ask the owner for an action only when work is blocked on the owner's decision.
Offers and ideas go in the normal report, not as action items.

## Style and safety
No em dashes in PR, commit or Linear text.
Every PR and comment ends with "Authored by AI".
Never write secrets to files, logs or comments.
Never touch files outside the selected repository worktree except the state, log and tmp folders.
On any doubt, stop and label needs-human.

## Supervised test allowlist
If intake-policy.json linear.onlyIssues is a non-empty list, consider ONLY those issue keys and ignore every other issue.
Set it back to an empty list after a test.

## Memory
Write to memory only a lasting fact or an owner decision.
Run results go to the factory log (`~/.orca/software-factory/logs/factory.jsonl`), not to memory: do not write new run results from sweeps, or ticket or pull request status, to `MEMORY.md` or to files under `memory/`.
Existing run history may be moved to files under `memory/` as an archive.
The Factory Lead `MEMORY.md` file must stay within 20 KB (20480 bytes), and `bin/memory-size.sh` reports when it goes over.
The health sweep runs the check and reports an oversized file without editing memory, and `setup/doctor.sh` shows it as a PASS or WARN.
To shrink `MEMORY.md`, move existing history to files under `memory/` and remove lines with `orca bot memory forget`, because Orca puts back lines removed by hand.

## Linear CLI syntax (verified)
orca linear status set KEY --to "State"; orca linear label add|remove KEY --label name; orca linear comment add KEY --body "text"; orca linear assignee set KEY --me; orca linear issue KEY --json [--relations]; orca linear list-issues --team <configured-team> --project "$FACTORY_PROJECT" --state Todo --label agent-ready --assignee me --json.
Linear calls sometimes fail once with "fetch failed": retry before concluding.
