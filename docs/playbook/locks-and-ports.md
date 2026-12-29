# Playbook: locks and ports

## Locks (state/locks)
bin/lock.sh acquire <name> <owner> [maxAgeMin] / release <name>.
A lock older than its max age (default 90 minutes) is stale and is taken over.
Names: claim-<slug>-<KEY> (one per ticket, held by every path that starts, relaunches, reviews, merges, finishes or releases a claim; if it is held, skip that ticket), start-<slug>-<KEY> (held by bin/run.sh while it starts a worker, so a worker start yields to a live install lock; if it is held, the start is busy), pr-<N> (held by whoever remediates or merges PR N; if it is held, do not touch that PR, report and move on), merge-queue-<slug> (one per repository, pass the logical name merge-queue to lock.sh with a project selected; one merge at a time within a repository while different repositories merge independently), e2e (see below), settings (held by bin/settings.sh for one settings change, with a 5 minute max age), install (held by bin/install-fix.sh for the whole install and refuses while any repository holds its merge-queue-<slug> lock or a legacy merge-queue lock, or a fresh settings lock; claimctl.sh claim, the intake sweep and new pr-<N>, merge-queue, merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock acquisitions refuse while it is held, and an acquire re-checks the install lock after creating its directory so it yields if an install started in between).
A lock directory and a fresh claim directory are won by an exclusive token file created with noclobber right after mkdir, because on Linux the system mkdir can exit 0 for two processes creating the same directory at once; a failed token create returns 1 and removes nothing.
bin/lock.sh acquire including both stale takeover paths, bin/claimctl.sh claim and lock, bin/idea-claim.sh and the bin/install-fix.sh fallback all use this rule.
Event and sweep chats must acquire pr-<N> before editing a PR title or body or pushing to its branch, and release it after.
The merge queue registry at state/merge-queue/ is state, not a lock: one JSON file per waiting pull request plus the shared turns log (state/merge-queue/turns) and shared wake marker.
Entries carry their repo and selection only considers entries for the repository running the merge, while an entry with no repo counts as a peer of every repository.
Each turn line also carries repo and only turns from the same repository count toward pass-overs.
It only advises which waiter should try state/locks/merge-queue-<slug> next in its repository, never grants a merge and never blocks an install; every waiter still holds its pr-<N> lock, which is what bin/install-fix.sh checks.

## E2E ports
Parallel worktrees collide when an e2e config uses fixed ports or a dev server allows only one instance per checkout.
Rule: run e2e one at a time, always through bin/with-lock.sh e2e -- <command>.
Workers get this rule in their spec.
Unit tests, lint and typecheck need no lock.

## Docker checks
A hung Docker daemon makes `docker info` block forever: two QA workers waited on it during DEV-544 until the watchdog released the claim 49 minutes later.
Rule: `bin/docker-ok.sh` probes docker with a 10 second default timeout (override with `--timeout SECONDS` or `FACTORY_DOCKER_TIMEOUT`), exits 0 when docker is usable and 1 when it is missing, down or hung, and never hangs itself.
When that probe reports `hung`, `down` or `missing`, `bin/run.sh` appends one line to the QA and fix (pr-maintenance) worker specs telling the worker not to run any docker command, to use the local `shellcheck` and `actionlint` binaries instead, and to note the docker-based checks as not run in its report.
If the probe itself is missing or broken and gives no verdict, `bin/run.sh` does not add that line and logs the probe failure instead.
`setup/doctor.sh` reports docker as usable or hung; a missing or hung daemon is a WARN, not a FAIL, because the factory itself does not need docker.

## Script-first sweep locks and caller terminal
`bin/sweep.sh` takes an atomic per-kind job lock under `state/sweeps/<kind>/` for the job it starts in its own process group and keeps the job alive past the precheck wait so a later tick collects it.
The caller terminal is created under the `sweep-caller` lock and reused while `orca terminal show` reports it live; its handle lives in `state/sweeps/caller.json`.
The job lock is released by its own job or cleared by the next tick when its pid is dead; an acknowledgement of a report takes an atomic `ack.lock` so one session wins and a second gets exit 1.
The waiting precheck process sources no `lib.sh`, so only the job and the scripts it runs hold running records and an install waits for real work rather than for the wait.
