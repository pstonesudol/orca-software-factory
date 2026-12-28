# Factory plan: installs without a full pause (DEV-773)

Branch: `factory/DEV-773`
PR title: `feat: wait only for running factory scripts on install (DEV-773)`

## Scope of this ticket

DEV-773 builds step 1 of the owner approved plan only: an install waits for running factory scripts and locks, not for workers.
Side by side versions are out of scope and follow in DEV-775 to DEV-781.
This file is also the deliverable the ticket asks for, so the dev stage commits it with the design and the ticket list below.

## Design

### 1. Running script records (`bin/lib.sh`)

Every script that sources `bin/lib.sh` records itself in `state/running/<pid>.json` at source time, before it does anything else.
The record holds four fields: `pid`, `startedAt` (the process start time as `LC_ALL=C TZ=UTC0 ps -o lstart=` prints it), `script` (the basename of `$0`) and `at` (an ISO-8601 UTC timestamp for human messages). Both the writer and the scanner read the process start time with fixed `LC_ALL=C` and `TZ=UTC0`, so they agree whatever locale and timezone the caller inherited.
The file is written to a temp file in the same directory and renamed into place, so a reader sees it missing or complete, never half written.
The record is removed on normal exit through an `EXIT` trap that is installed only when the script has no `EXIT` trap of its own; 32 scripts set their own trap, so removal is best effort and correctness never depends on it.
The liveness rule is what makes that safe: a record is pruned only when `ps` succeeded and either clearly lists the pid with another start time (a reused pid) or has no row for the pid and `kill -0` clearly reports no such process. A pid missing from a partial `ps` reply, a failed or empty `ps`, a refused `kill -0` and any unclear answer count as alive, so a finished process and a reused pid stop counting without any cleanup while a live record is never deleted without proof.

Only two cases skip recording, but they still check the replacement marker:

* `FACTORY_READONLY=1`, as the ticket requires. This already covers `bin/merge-metrics.sh`, the `bash -c` child calls in `setup/doctor.sh`, and the sub-calls `bin/status.sh` makes.
* `$0` is not a readable file, which is how the suites and ad hoc shells source `lib.sh` (`bash -c '. lib.sh; ...'`). Recording there would write records for shells the installer can never wait on.

Every other script records itself, including `bin/cleanup.sh --dry` and `--pending`, which change no claim and no workspace. A script whose record cannot be written still runs, prints one warning and still checks the marker. When only the process start time is missing the record is written without `startedAt` so the scan blocks on it as an unreadable record. When a script starts and finds more than 200 records it lists them first and then removes those whose process is proven gone with one `ps` call.

`state/running` is added to the `mkdir -p` line `lib.sh` already runs, and to the folders a fresh install creates, so the folder exists before any read only command can change its mtime. Before an install starts, `setup/update.sh` and `setup/init.sh upgrade` write and remove a test record in `state/running`; if that fails they refuse and say why.

### 2. The replacement marker

`state/replacing.json` is the marker. It holds `owner` (a token naming the installer that owns the replacement, such as `orca-factory-update:<pid>` or `orca-factory-upgrade:<pid>`), `setAt` and the target it is replacing.
Whoever replaces files owns the marker from before the first replaced file until the files are complete or restored.
It is set only around the real replacement and restore, and it is ignored once `setAt` is older than 10 minutes so a leftover marker can never block forever. A script that hits a live leftover marker exits 75 with a clear message after 60 seconds or two restarts.

Installer order (`setup/init.sh upgrade`): test `state/running`, hold the install lock, scan, set the marker, scan again, and withdraw the marker and refuse (exit code 3) when the second scan finds anything running. Replace files while refreshing the marker. Remove the marker only on a normal finish. Before any file is replaced its safety copy is written to a temporary name outside the restore set, compared with the source and renamed into the restore set; a safety copy that fails stops before that file is touched. A standalone upgrade that is interrupted or fails partway through replacing restores only the files recorded as replaced (both live and snapshot copies, and removes added files) while keeping the marker live, then removes its own marker only after the restore succeeds. A normal finish with conflicts keeps the clean upgrades and removes the marker. If a restore fails, the marker stays, the message says scripts ignore it after 10 minutes, and the upgrade prints a persistent backup path and rollback command which removes the marker as its last step.

`setup/update.sh` tests `state/running`, sets its own marker before it starts the `setup/init.sh upgrade` child, passes its owner so the child refreshes the parent marker but never removes it, and keeps the marker until the child finishes or its backup is restored. On interruption or a failed upgrade, update restores its backup while the marker remains set, refreshing `setAt` as it copies files and comparing each restored copy with its backup source before renaming it into place; only after a successful restore does it remove the marker. If the restore fails it keeps the marker, says scripts ignore it after 10 minutes, and prints the rollback command which removes the marker as its last step. When init exits 3 because running work appeared before replacing, update restores nothing, removes its marker, releases the lock, waits and retries within its normal deadline.

Script order (`bin/lib.sh`): write the record, then read the marker. When a live marker is found the script removes its own record, polls for up to 60 seconds, and then either restarts itself from the beginning through a path with a slash, also when it was started by its bare name, or exits 75 with a clear message naming the install when a restart is not possible. The marker check also runs when the record could not be written. Only the read-only lock queries `bin/lock.sh show` and `show-dir` skip the marker; every other script checks it, including `bin/cleanup.sh --dry` and `--pending`, which write a record and change no claim and no workspace.

The two orders give mutual exclusion because each side writes its own file first and reads the other side's second: the installer cannot miss a record written before its marker, and a script cannot miss a marker set before its record.
At most one side proceeds in every interleaving, and when both withdraw the script simply restarts after the install.
This holds on a local filesystem; a shared state folder over NFS is out of scope, as it is today.

Restarts are capped at two through an exported counter, so a flapping marker ends in exit 75 instead of a loop.
Restarting is safe by default because the scripts that source `lib.sh` do so before any side effect and with their positional parameters untouched. `bin/owner-approve.sh` is the one exception: it parses and shifts arguments and redirects fds before sourcing, and it owes the caller the JSON contract in `docs/OWNER-APPROVE-JSON.md`. It records itself, checks the marker once, and if the marker is live it removes its record, changes nothing and answers the normal JSON error `update-running` asking to try again in a minute; it never restarts or exits 75. Its `FACTORY_RUNNING_RECORD=record-only` setting is kept unexported so children never inherit it and run their own normal marker check.

### 3. Second scan in `setup/lib-running.sh`

`scan_running_work TARGET [TEMPLATE_ROOT] [PRUNE]` gains a mode; PRUNE 0 is used by dry runs and never deletes a record.

* Scripts mode blocks on live records in `state/running` and on every lock it checks today: `merge-queue`, `merge-queue-<slug>`, `pr-<N>`, `e2e`, `settings`, `claim-*`, `start-*` and `capacity`, with the same ages and the same fail closed `lock.sh` handling. Active claims are no longer a blocking input; they are reported in a new `WORKER_NAMES` variable so the installer can say what it is not waiting for.
* Strict mode is exactly today's behaviour, including the claim rule.

The mode is chosen from two numbers declared near the top of `bin/lib.sh`, `FACTORY_COMPAT_CHAT=1` and `FACTORY_COMPAT_RECORDS=1`, read with `grep` and `sed` from both `$TARGET/bin/lib.sh` and `$TEMPLATE_ROOT/bin/lib.sh`, never by sourcing them, so a damaged installed file cannot run code in the installer.
Scripts mode needs both files readable and both numbers equal. A missing number, an unparseable one, a mismatch or no template root at all gives strict mode, and `RUNNING_MODE` plus `RUNNING_FALLBACK_REASON` carry the reason to the caller, which prints it.
Numbers live in `lib.sh` rather than a new installed file because that is where the record format is implemented and it adds nothing to the install listing. DEV-776 replaces them with the per family `release.json`.

An unreadable record or one without a start time blocks and is named with its path, the same fail closed rule the claim and lock scans already use. A scan lists the records first and then reads all processes with one `ps` call. An empty or failed `ps` is not proof of death: while `kill -0` still finds the pid the scan blocks and names the record path, and it removes nothing. A pid missing from a partial `ps` reply is not proof of death either: while `kill -0` still finds it, or refuses to answer, the scan blocks and names the record path and keeps the record. Records are pruned only when `ps` succeeded, they parse and either `ps` clearly lists the pid with another start time or `ps` has no row for the pid and `kill -0` clearly reports no such process, so an unreadable record is never silently removed; dry runs take PRUNE 0 and delete nothing. A scan of 300 dead records finishes in under a second without load.

### 4. Scripts that change shared records without loading `lib.sh`

Covered through a caller or a wrapper, nothing to do: `bin/with-lock.sh` (execs `lock.sh`, which records), `bin/merge-queue.sh`, `bin/merge-verify.sh` and `bin/forge-github.sh` (sourced libraries whose host scripts record), and the merges started with `nohup` by `lib.sh`, `recover.sh`, `remediate.sh` and `watchdog.sh` (the detached `merge.sh` and `finish.sh` source `lib.sh` themselves, which is what makes the detached scorer in `finish.sh` visible).

Justified as read only, no record wanted: `bin/status.sh`, `bin/score-summary.sh`, `bin/worker-report.sh`, `bin/blockers.sh`, `bin/idea-plan-check.sh`, `bin/docker-ok.sh`, `bin/nodash.sh`, the four `prechecks/precheck-*.sh` gates, `setup/doctor.sh` and `setup/report.sh`. Recording in these would add a write to the dashboard poll path and to commands the suites assert change nothing.

Out of scope by decision: `bin/install-fix.sh` keeps its strict refusal, which DEV-780 replaces.

### 5. `setup/update.sh`

It passes its own checkout as the template root, prints the mode and any fallback reason in both the dry run and the real run, keeps naming what it waits for, tests a record in `state/running` before starting, sets and owns the replacement marker across the upgrade and any restore, and retries within its deadline when init refuses before replacing anything because running work appeared. Dry runs delete no running record.

## Files to change

```text
bin/lib.sh
bin/lock.sh
bin/cleanup.sh
bin/owner-approve.sh
setup/lib-running.sh
setup/init.sh
setup/update.sh
setup/INSTALL.md
docs/OWNER-APPROVE-JSON.md
FACTORY_PLAN.md
changelog.d/DEV-773.md
tests/running-record-suite.sh
tests/upgrade-suite.sh
tests/update-suite.sh
tests/cleanup-suite.sh
tests/owner-approve-suite.sh
tests/orca-factory-suite.sh
```

## Tests

New suite `tests/running-record-suite.sh`, stubbed and offline like the rest:

* A record appears with pid, process start time and script name while a script runs, and is gone after a normal exit.
* `FACTORY_READONLY=1` and a `bash -c` source write no record; `FACTORY_RUNNING_RECORD=none` no longer opts out.
* A live record blocks the scan and is named; a dead pid does not; a record with the right pid and a different start time (a reused pid) does not; an unreadable record does and is named with its path.
* Marker order A: the marker is set first, the script then records, sees it, removes its record, and restarts when the marker clears inside 60 seconds or exits 75 when it does not. No step of the script body runs twice.
* Marker order B: the script records first, the installer sets the marker, its second scan sees the record, and it withdraws the marker and replaces no file.
* A flapping marker ends in exit 75 after the restart cap, not a loop.
* A record written under one timezone and locale is still live to a scan under another.
* A failed or empty `ps` blocks and names the path while `kill -0` finds the pid, without pruning records; one `ps` call serves five records; a scan of 300 dead records finishes under a generous limit and prunes them; a no-prune scan deletes nothing.
* A live pid missing from a partial `ps` reply keeps its record and blocks the scan, and keeps its record in the start-time prune, while a proven dead record is still pruned; a refused `kill -0` counts as alive; a record written between listing records and calling `ps` keeps its record in both places; a record whose pid is not plain digits is never used in a variable name, blocks and is never pruned.
* A script with no record file still waits on and restarts from a live marker, prints one warning and checks the marker even when its record cannot be written; a missing start time writes a record without `startedAt` that blocks the scan.
* Marker order A with a bare-name script restarts through a path with a slash, and a script that cannot restart exits 75, never 0.
* Script start with more than 200 records lists them before one `ps` call, prunes proven-dead ones and keeps live ones; a failed or empty `ps` at start removes nothing.
* Compat: both numbers equal gives scripts mode; a missing installed number, a missing installed `lib.sh`, a differing number and a missing template root each give strict mode with the reason printed.
* Scripts mode still blocks on each of `merge-queue`, `merge-queue-<slug>`, `pr-<N>`, `e2e`, `settings`, `claim-*`, `start-*` and `capacity`.
* `scan_running_work` leaves `nullglob` as it found it, the invariant the existing suite checks.

`tests/upgrade-suite.sh`: a claim with a live worker and nothing recorded lets `setup/init.sh upgrade` through while the claim `state.json` stays byte identical; a recorded live script refuses with exit code 3 and is named; the marker is gone after a successful upgrade and after a refusal; TERM during replacement and a failed replace partway through restore the already replaced files and remove the marker; a failed replace after an added file deletes the added live and snapshot files; a safety copy that writes part of a file and fails leaves the untouched live file and the earlier replaced file byte for byte unchanged; a failed restore keeps the marker, says scripts ignore it after 10 minutes and its rollback command restores the file and removes the marker as its last step; an unwritable `state/running` makes standalone upgrade refuse with the reason; a dry run deletes no dead running record.

`tests/update-suite.sh`: the dry run prints the mode and the fallback reason, deletes no dead running record and writes nothing; a recorded live script is waited for and named, and the wait ends when the record goes; a target without the compat numbers prints the strict fallback reason and still waits the old way; a script started during restore waits for the marker and sees only restored files; a failed safety backup leaves live and snapshot files unchanged and clears the pause without a marker or lock; a failed restore keeps the marker, says scripts ignore it after 10 minutes and its rollback command removes the marker as its last step; an unwritable `state/running` makes update refuse with the reason before pausing or changing anything; an init refusal before replacing makes update wait and retry.

`tests/owner-approve-suite.sh`: a live marker returns the `update-running` JSON error without changing anything, its record is removed, and a child does not inherit `record-only`. `tests/cleanup-suite.sh`: `--dry` and `--pending` write a running record like every other script, remove it on exit, and wait on and restart from the marker.

`tests/suite-weights.tsv` is not edited; the new suite takes the default weight of 60 seconds.

## Documentation

`setup/INSTALL.md` section 2b states what an install waits for: running factory scripts and the listed locks, not workers writing code in their own worktrees, plus the strict fallback and when it happens.
`changelog.d/DEV-773.md` gets one `### Changed` entry.

## Local checks

Run from the repository root, per `CONTRIBUTING.md`:

1. `for f in setup/*.sh tests/*.sh prechecks/*.sh bin/*.sh shim/* scripts/*.sh automations/*.sh docs/assets/*.sh; do bash -n "$f"; done`
2. `bash scripts/affected-suites.sh --base origin/main`, then run each printed path with `bash <path>`, one at a time, on the Mac. It must cover `tests/running-record-suite.sh`, `tests/upgrade-suite.sh`, `tests/update-suite.sh`, `tests/owner-approve-suite.sh`, `tests/cleanup-suite.sh`, `tests/install-fix-suite.sh`, `tests/doctor-suite.sh`, `tests/setup-suite.sh`, `tests/report-suite.sh`, `tests/status-suite.sh`, `tests/shard-suites-suite.sh` and `tests/suite-weights-suite.sh`; run any of those it does not print as well.
3. `docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:v0.11.0 -S warning automations/*.sh bin/*.sh docs/assets/*.sh prechecks/*.sh setup/*.sh scripts/*.sh shim/gh shim/glab shim/orca tests/*.sh tests/live/*.sh`
4. `docker run --rm -v "$PWD:/mnt:ro" -w /mnt rhysd/actionlint:1.7.12`
5. `bash scripts/changelog.sh check`

There are no e2e specs and no UI in this repository, so there are no screenshot targets for this change and QA should record that no screenshots were needed.

## Watch outs for the dev stage

* Several suites assert that a command changes nothing by hashing the state tree (`tests/doctor-suite.sh`, `tests/report-suite.sh`, `tests/status-suite.sh`, `tests/status-remote-suite.sh`, `tests/setup-suite.sh`, `tests/merge-metrics-suite.sh`, `tests/stub-suite.sh`). None of those entry points sources `bin/lib.sh` at top level today, which is why the read only rules above must stay exactly as written; check each of these suites still passes.
* Scripts and suites must work with macOS bash 3.2 and BSD tools and with GNU tools. Use `iso_to_epoch` from `bin/lib.sh` and the helpers in `tests/portable.sh`. `ps -eo pid=,lstart=` for scans and `ps -o lstart= -p <pid>` for a single script work on both.
* Exit 75 matches the existing `bin/lock.sh` wait timeout, so no new convention is introduced.
* The install that brings this change in still waits the old way, because the installed side has no compat numbers yet. The gain starts with the next install.

## Acceptance criteria

1. With a live worker in stage triage, architect, spec, dev, qa, review or fix and no factory script running, `setup/init.sh upgrade` and `orca-factory update` go through and the claim `state.json` is byte identical afterwards.
2. With a running merge, a detached scorer or a held `merge-queue`, `merge-queue-<slug>`, `pr-<N>`, `e2e`, `settings`, `claim-*`, `start-*` or `capacity` lock, the install waits and names what it is waiting for.
3. A script started during file replacement never runs against a mix of old and new files, proven by one test for each order of events.
4. A dead process and a reused process id do not block. An unreadable record blocks and is named.
5. An install whose target has no running record keeping, or different compat numbers, uses today's full wait and prints why.
6. An interrupted update restores the files and leaves no marker.
7. `setup/INSTALL.md` section 2b states what an install waits for.
8. `FACTORY_PLAN.md` holds this design and the ticket list below.
9. `bin/install-fix.sh` keeps its strict wait.
10. The local checks above pass.

## Ticket list for side by side versions

The owner released step 1 only on 28 December 2026. Steps 2 to 8 are filed as DEV-775 to DEV-781 and start only when the owner releases each one.

* Step 1, DEV-773, size M: an install waits only for running factory scripts. This ticket.
* Step 2, DEV-775, size L: separate code from shared data in the scripts. All code references go through `SF_CODE`, nothing changes with today's layout, a test fails on any new code reference through `SF`, and two shim folders on `PATH` do not loop.
* Step 3, DEV-776, size M: prepare and check a version in its own folder. One command builds `versions/<id>`, keeps local edits through the existing three way merge, runs the checks there and writes `release.json` with the per family read and write formats. A conflict or failed check leaves `current.json`, running jobs and shared records unchanged.
* Step 4, DEV-777, size L: launchers, switch and switch back through `versions/current.json` written to a temp file and renamed. Many scripts started during repeated switches each report one version only, a merge started before a switch finishes on its own files, old and new versions respect each other's claims and locks, one command goes back, and launchers work run and sourced.
* Step 5, DEV-778, size M: pin tickets and chats to a version with `version.sh begin <KEY> <STAGE>`. The claim shows the version of its stage, prompts and playbook come from the pinned folder, and a running sweep stays on its version.
* Step 6, DEV-779, size M: move an existing install once. Policy, state and logs are never moved or rewritten, the first version folder is an exact copy of the installed code including local edits, the move can be continued or undone after any step, and unknown files are left alone and listed.
* Step 7, DEV-780, size M: use the new way for installs, replace the strict route in `bin/install-fix.sh`, fall back to pause, upgrade and resume on a mismatch with a reason, keep the owner approval checks unchanged, and add `docs/guide/updating.md` in plain words.
* Step 8, DEV-781, size M: show and remove old versions. Status and doctor show the current version and each older one in use with its ticket. Current, previous, any version in use, any whose use cannot be determined and anything under 24 hours old are never removed.
* Optional step 9, size S, in the dashboard repository after step 8: show older versions still in use. No dashboard work is needed before that, because the plugin calls fixed `bin` paths and a launcher is a regular executable file.

Design the later steps build, from the owner approved answers:

* Layout under `~/.orca/software-factory`: `intake-policy.json`, `state/`, `logs/`, `tmp/` and `backups/` stay exactly where they are. `versions/<id>/` holds one complete read only copy of the code, where the id is version, commit and a short content hash, because `VERSION` alone stays `0.1.0` across many merges and local edits change the content. `versions/current.json` holds the current and the previous id.
* The switch is one rename of `current.json`, chosen over a symbolic link because renaming over a link to a folder behaves differently on macOS and Linux and one file can hold both ids.
* Today's paths stay as small launchers that read `current.json` once, record the use and then replace themselves with the real script from the version folder.
* Two traps the later steps must cover: the `gh`, `glab` and `orca` shims skip only their own folder when looking for the real program and hardcode the main folder's `nodash.sh`, so with two shim folders on `PATH` they could call each other forever; and the live install has a `precheck-conflicts.sh` that is not in this repository and loads `bin/projects.sh` with `source`, so launchers must work when sourced and the move must leave unknown files alone and list them.
