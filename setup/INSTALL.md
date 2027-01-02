# Install guide

This installs the template into `~/.orca/software-factory/` for one project. Nothing here needs, stores or asks for a token: `gh` and `orca` keep their own sign-ins. Everything starts switched off.

## 1. Prerequisites

- macOS (the only platform it was used on), with `bash`, `jq`, `git`.
- [Orca](https://github.com/stablyai/orca) installed and signed in, with the `orca` CLI on your PATH and the OpenCode harness working (`opencode models` lists your OpenCode ids; check `claude/<model>` entries against the Claude Code models Orca offers). `bin/run.sh` decides per policy entry: an entry written as `claude/<model>` starts in Claude Code with `--agent claude --model <model>` (the `claude/` prefix stripped), and every other entry starts through OpenCode with `--agent opencode --model <id>`.
- `gh` signed in as an account with push and PR rights on your repository (`gh auth login`, done by you).
- Linear connected to Orca (`orca linear` works) and a Linear team and project for the tickets.
- A local checkout of your repository, added to Orca as a repo, with dependencies installed once.
- Your repository has CI with named checks, and ideally branch protection that requires them.

## 2. Run the installer

Dry run first. It prints the plan and writes nothing. `My App`, `acme/my-app`, `ENG`, `my-workspace` and `$HOME/Code/my-app` are example values; replace them with your own.

```bash
PROJECT_NAME="My App" GITHUB_REPO=acme/my-app TEAM=ENG \
CHECKOUT_PATH="$HOME/Code/my-app" LINEAR_WORKSPACE=my-workspace \
CHECKS_RE='^(build|test)' \
setup/init.sh --dry-run
```

Then run it without `--dry-run`. If you leave a value out and run in a terminal, it prompts for it. It refuses any value that looks like a secret.

The installer takes six required values (`PROJECT_NAME`, `GITHUB_REPO`, `TEAM`, `CHECKOUT_PATH`, `LINEAR_WORKSPACE`, `CHECKS_RE`) and four optional values: `PROJECT_SLUG` (lowercase name used in file names, defaults to the repo name), `FACTORY_LEAD_BOT_ID` (the Orca bot id of the Factory Lead, filled into the Architect template; see section 5), `PRE_MERGE_STATUS` (commit status of an optional extra test on a Mac or Windows before merging) and `PRE_MERGE_STATUS_LABEL` (the pull request label that starts that test, default `ci: macos`).

- `CHECKS_RE` is required. It is the regex of the CI check names the merge queue waits for, and every matching check must be SUCCESS before a merge, so do not match optional or skippable checks. List your check names with `gh pr checks <a recent PR number>`. Set `requiredCheckCount` in the repository block to how many matching checks must exist; it overrides the global `merge.requiredCheckCount`, and the fallback when neither is set is 2.
- The installer will not overwrite an existing `intake-policy.json`. Use `--force` to replace an install; old files are moved to `backups/init-<timestamp>/`.
- It never touches your Orca bot folders. Rendered SOUL.md files are in `~/.orca/software-factory/bots-rendered/`.

### Extra test on a Mac or Windows before merging

The installer also asks one optional question: does this project need an extra test on a Mac or Windows computer before merging?
The normal answer is no, and answering no or pressing Enter leaves the policy exactly as it is today.
The extra test makes every merge slower because the factory waits for that test run before it merges, and most websites do not need it.
Your project must already have such a test in its GitHub or GitLab project, and the factory never creates one.
When you answer yes, the installer writes `preMergeStatus` (the commit status name) and `preMergeStatusLabel` (the pull request label that starts the test, default `ci: macos`) into that project's block only, and it leaves any existing choice in place when you reinstall with `--force`.
See [the pre-merge test guide](../docs/guide/pre-merge-test.md) for the policy keys and small example workflows for macOS and Windows.

### The `orca-factory` command

`setup/orca-factory.sh` is one entry point for the setup scripts. It has nine subcommands:

- `install` runs `setup/init.sh`.
- `add-repo` runs `setup/init.sh add-repo`.
- `upgrade` runs `setup/init.sh upgrade`.
- `update` runs `setup/update.sh`: pauses intake, waits for running work, upgrades, runs doctor and turns intake back on.
- `doctor` runs `setup/doctor.sh`.
- `setup` runs `setup/setup.sh`: guided first-time setup for labels, bots, bot instructions, models, automations and the first dry run (see [section 2c](#2c-guided-setup)).
- `report` runs `setup/report.sh`: writes one local bug report file with allowlisted facts about this machine and install, and uploads nothing.
- `version` shows the version of the command and of the installed factory.
- `help` shows the usage text.

The options and exit codes are those of `setup/init.sh`, `setup/update.sh`, `setup/doctor.sh`, `setup/setup.sh` and `setup/report.sh`, passed through unchanged: `--dry-run` works with `install`, `add-repo`, `upgrade`, `update` and `setup`; `--force` only with `install` (`upgrade`, `add-repo` and `update` reject it with exit 2); `--offline` with `update`, `doctor` and `setup`; `--yes` with `update` and `setup`; `--sf DIR` with `doctor`, `setup` and `report`; and `--out FILE` and `--online` only with `report`. `orca-factory version` prints both versions and, when they differ, names `orca-factory upgrade` as the next step:

```text
orca-factory 0.1.0 (/opt/homebrew/Cellar/orca-factory/0.1.0/libexec/setup/orca-factory.sh)
installed factory 0.1.0 (/Users/me/.orca/software-factory)
This command and the installed factory are both 0.1.0.
```

If an older factory is installed without `snapshot/manifest.json`, `orca-factory version` reports the installed version as unknown and describes the recovery path: save `intake-policy.json`, then run `orca-factory install --force`, which moves old files into `backups/init-<timestamp>/` and writes a fresh snapshot.

Run the command as `setup/orca-factory.sh` from this clone, or make a symlink of your own:

```bash
ln -s "$PWD/setup/orca-factory.sh" /usr/local/bin/orca-factory
```

The Homebrew formula is not available yet: DEV-579 publishes the `pstonesudol/homebrew-tap` tap repository separately. Once that lands, install the `orca-factory` command with Homebrew in one command:

```bash
brew install pstonesudol/tap/orca-factory
```

The full tap name taps and trusts that one formula. Homebrew 6.0.0 and later require trust for third party taps, and a short name install such as `brew install orca-factory` does not grant it.

The formula installs `jq` and `gh` and links the `orca-factory` command only. `brew install` and `brew upgrade` never change `~/.orca/software-factory`; only `orca-factory install`, `orca-factory add-repo`, `orca-factory upgrade` and `orca-factory update` do.

`setup/init.sh` and `setup/doctor.sh` keep working exactly as before. `orca-factory` only wraps them.

## 2b. Upgrade an existing install

To refresh an existing install from the current template, run the upgrade subcommand from the root of this clone:

```bash
setup/init.sh upgrade --dry-run
setup/init.sh upgrade
```

`upgrade` reads the project values from your installed `intake-policy.json`, so it does not prompt or need the six environment variables. It renders each installable file from the current template and three-way merges it against your installed file using `snapshot/` as the base, so local edits are kept whenever they merge cleanly. Safety rules:

- Run `--dry-run` first. It lists every file that would change and writes nothing.
- The policy is never changed by `upgrade`. An install waits only for running factory scripts and the locks those scripts and merges hold: a script recorded in `state/running/` whose process is still alive (every script that loads `bin/lib.sh` records itself, including detached scorers and merges), and a held `merge-queue-<slug>` lock in any repository (including a legacy `merge-queue` lock), a per-PR lock, a per-ticket `claim-*` lock, a `start-*` or `capacity` lock, or a fresh `e2e` or `settings` lock. The recorded process start time is read with fixed `LC_ALL=C` and `TZ=UTC0` on both the writer and the scanner, so a different caller locale or timezone cannot make a live script look dead. It does not wait for workers that only write code in their own worktrees: a claim in any stage, including triage, architect, spec, dev, qa, review or fix, does not block an install and its `state.json` is left unchanged. A dead process or a reused process id does not block and is pruned only when `ps` succeeded and either clearly lists the pid with another start time or has no row for the pid and `kill -0` clearly reports no such process; a record written without a start time blocks while `kill -0` finds its pid and is pruned once `kill -0` clearly reports no such process; a record that exists but cannot be read or is malformed blocks and is named, while a record that is gone when it is read is skipped, and a `state/running` folder that cannot be listed or searched blocks and is named with its path. A scan lists the records first and then reads all processes with one `ps` call; a failed or empty `ps` removes no record and blocks a record while `kill -0` still finds its pid or refuses to answer, and a pid missing from a partial `ps` reply counts as alive and blocks while `kill -0` still finds it. When a script starts and finds more than 200 records, it lists them first and then removes those whose process is proven gone with one `ps` call, and a record without a start time whose pid `kill -0` reports gone is pruned by the same scan. A script whose record cannot be written still runs, prints one warning, and still checks the marker; when only the process start time is missing it writes the record without that time so the scan blocks on it while its pid is alive and prunes it once the pid is gone. Only `FACTORY_READONLY=1` and the read-only lock queries (`bin/lock.sh show` and `show-dir`) write no record; every other script records itself, including `bin/cleanup.sh --dry` and `--pending`, which change no claim and no workspace. A script started while the files are being replaced removes its record, waits for the short `state/replacing.json` marker to clear, and restarts from the beginning through a path with a slash (also when started by its bare name), or exits 75 with a message after 60 seconds, two restarts, or when a restart is not possible. Only the read-only lock queries skip the marker; every other script checks it. Before an install starts it writes and removes a test record in `state/running` and refuses with the reason if that fails. `bin/owner-approve.sh` records itself, checks the marker once and answers the normal JSON error `update-running` telling the owner to try again in a minute, and its children run normally instead of inheriting its record-only mode. `bin/settings.sh` records itself, checks the marker once and answers the normal JSON error `busy` with exit 3 and changes nothing, and its children run normally too. While replacing files the installer sets that marker with its owner, scans again, and withdraws the marker and refuses if anything is running. Each marker set and clear bumps `state/replacing-generation` before the marker changes, and a script captures that number before it starts its running record work, so a replacement that finishes before its record appears still makes it restart instead of running a mix of old and new files. The marker is refreshed during a long replacement or restore and is ignored after 10 minutes, and a script blocked by a leftover marker exits 75 with a clear message, so a leftover marker cannot block forever. `setup/update.sh` owns the marker across the whole upgrade and restore, so a script started during its restore waits for the restored files; a standalone `setup/init.sh upgrade` that is interrupted or fails partway through replacing restores only the files it had already replaced, using complete safety copies that are copied outside the restore set, compared with the source and renamed into it, and removes the marker only after the restore succeeds; a safety copy that fails stops before that file is touched. A normal finish with conflicts keeps the non-conflicting upgrades and removes the marker. If a restore fails the marker stays set, the message says scripts ignore it after 10 minutes, and the printed rollback command removes it as its last step. A dry run writes and deletes nothing. An install whose installed `bin/lib.sh` has no running record keeping, or whose `FACTORY_COMPAT_CHAT` or `FACTORY_COMPAT_RECORDS` numbers differ from or are missing in the template, uses the old full wait (active claims plus the listed locks) and says why. `bin/install-fix.sh` keeps its claim and lock checks and also refuses while a recorded script runs, even when its fix changes `bin/lib.sh` and the scan falls back to strict mode, at the first gate and again just before the upgrade. Use `orca-factory update` to pause intake, wait for running scripts and locks, upgrade and resume in one command.
- `orca-factory update --dry-run` shows what it would wait for and what the upgrade would change, and writes or deletes nothing. `orca-factory update` pauses intake with an owner, reason and expiry in `state/intake-pause.json` (never by changing `enabled`), waits for running work up to `--timeout-minutes` (120 by default), takes the `install` lock and checks for running work again, backs up every file the upgrade will change, sets its replacement marker, runs `setup/init.sh upgrade` as a child, runs `setup/doctor.sh`, and clears its own pause on exit, interruption or failure. An expired pause clears itself on the next read, and a pause owned by somebody else is never cleared or overwritten. If `setup/init.sh upgrade` refuses before replacing anything because running work appeared, `setup/update.sh` restores nothing, releases the lock, waits and retries within the deadline. A failed upgrade restores the backup while the update's marker stays set, then removes the marker only after the restore succeeds and prints the restore command; a failed restore keeps the marker and prints the rollback command; a doctor FAIL exits nonzero without rolling back. The command refuses without a terminal or `--yes`, and `--timeout-minutes`, `--reason`, `--poll-seconds` and `--offline` are available. On the first upgrade from an install that predates `bin/intake-pause.sh`, the old gates ignore the pause, so new claims can still start and extend the wait; the install lock is rechecked before the upgrade, so replacing files still waits for that running work.
- Every file that is replaced is backed up first to `backups/upgrade-<timestamp>/`. Files left unchanged or in conflict are not backed up as replaced.
- A file whose local edits cannot be merged cleanly is left unchanged and reported as `CONFLICT`; the upgrade exits nonzero and the other clean files still upgrade.
- The snapshot is updated only for files that were actually upgraded, and `snapshot/manifest.json` is rebuilt with the new checksums, template commit and template `version` next to `templateCommit`. A clean full upgrade advances that recorded `version` to the template's `VERSION` and clears any incomplete upgrade. An upgrade that leaves conflicts keeps the previously recorded `version` and also records the version it was installing as `incompleteVersion`; it reports that the version was not advanced. A later full upgrade that finishes without conflicts records the new `version` and clears `incompleteVersion`. A selected-subset apply through `bin/install-fix.sh` keeps the recorded version fields unchanged. If an installed file already matches the new template (for example the template adopted a local edit), the installed file is left untouched and only its snapshot copy advances so the next upgrade uses the right merge base.
- `setup/doctor.sh` prints the installed version and the version of this clone, and warns, without failing, when an older install has no recorded version. When an earlier upgrade did not finish, it prints both the installed version and the unfinished target, for example `0.1.0, upgrade to 0.2.0 not finished`, or `unknown` when there was no previous version.
- If the install has no snapshot (an older install, or `snapshot/` was deleted), nothing is overwritten. `upgrade` only reports which installed files differ from the new template and exits nonzero. To move to the new template from there, run a fresh `setup/init.sh --force` install, which replaces the policy and moves old files into `backups/init-<timestamp>/`, so save your policy first.
- After upgrading, it runs the same checks as an install: `bash -n` on the refreshed scripts and a scan for unreplaced placeholders.

## 2c. Guided setup

After `orca-factory install`, run `orca-factory setup` to walk through what is left in seven numbered steps: labels, bots, bot instructions, models, automations, the first dry run and the optional dashboard.
Each step shows `done`, `not done`, `unknown` or `skipped` from the real state, and the command can be stopped and run again at any time because its record lives in `state/setup.json` under the install folder.

- Labels: lists the exact missing names per Linear team and where to create them in Linear (Team settings, Labels); it never creates a label and never asks for a Linear token.
- Bots: lists the missing bots by name and purpose and the manual steps; it never calls `orca bot create`, reports a duplicate name and never fixes it, and checks the result with `orca bot list`.
- Prompts: labels and bots on a terminal offer "check again" or "skip for now" and never poll.
  Prompting needs a real terminal on stdin: a pipe or file on stdin without `--yes` changes nothing, prints what is left and exits 1.
  With `--yes` and no terminal setup does what is allowed, never waits, and exits 1 while steps remain.
- Bot instructions: compares each rendered `bots-rendered/<role>/SOUL.md` with the copy in the bot folder matched by the id in `bot.json`, not by the folder name.
  A missing or empty file is filled after a yes, and a changed file shows a unified diff from the current file to the rendered file and asks first; `--yes` never replaces changed instructions.
  The diff is cut at 40 lines, with the number of lines not shown and a command to see the full diff printed before the question.
  A replacement is backed up under `backups/setup-<timestamp>/<folder>/SOUL.md`, written to a temporary file in the same folder, moved into place, and keeps the file mode of an existing file.
  A previously missing file gets the normal new-file mode, 0666 with the umask applied, not the temporary file's 0600.
  A symlinked `SOUL.md` or bot folder, live or dangling, is reported and never written through, and an unreadable or invalid `bot.json` makes step 3 `unknown`.
  A folder under `~/.orca/bots/` with no `bot.json` is named in a short note and skipped; it never makes step 3 `unknown` by itself.
- Models: after a yes, each existing Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage and Complex Escalation bot gets its agent and model from the first entry of its `models.<role>` policy list with `orca bot set`, using `--agent claude --model <model>` for a `claude/<model>` entry and `--agent opencode --model <id>` for every other entry.
  A successful set is recorded in `state/setup.json` with the bot's id from `orca bot list` plus its agent and model; the step is done when the record's bot id matches the one bot of that name in `orca bot list` and the record's agent and model equal the current policy value.
  A record with another bot id, or with no bot id, counts as missing, so a bot that was deleted and made again under the same name is `unknown` and can be set again; the step is also `unknown` when a record is missing or a bot is missing or duplicated in `orca bot list`, and not done when a policy entry is unfilled or placeholder or a record is stale.
  The Installer has no policy entry, is skipped and listed as a manual choice; setup prints a per-bot line for each bot and names the exact agent and model in a dry run, and one failing `orca bot set` is reported with its exit code while the other bots are still set.
  When `--sf` points away from `~/.orca/software-factory`, the step is `unknown`, says why in plain words and calls no `orca bot set` even with `--yes`, a yes at a terminal or a dry run, because `orca bot set` changes the real bots in Orca.
- Automations: setup reads `orca automations list --json` and matches the five scheduled sweeps (Factory intake sweep, Factory health sweep, Factory idea sweep, Factory approval sweep and Factory score summary) by exact name.
  After a yes, it creates only the missing ones of the four general sweeps (Factory intake sweep, Factory health sweep, Factory idea sweep and Factory score summary) with `orca automations create` using the trigger, precheck and prompt from `automations/create-automations.sh`.
  The Factory approval sweep has its own separate question that says in plain words that it runs every minute and carries out merges the owner has approved.
  `--yes` never creates the Factory approval sweep and a run without a terminal does not create it either, and both print one line saying so.
  While the Factory approval sweep is missing, step 5 stays `not done` and the next step says to run setup at a terminal and answer that question, or to run setup again without `--yes` at a terminal when `--yes` was used; a dry run lists the approval sweep separately as needing its own yes, and an existing approval sweep counts as present and is never created again.
  An existing name is never created again, a deleted automation shows as missing again even with a state record, and each successful create is recorded in `state/setup.json`.
  Setup refuses to create when there is no single Factory Lead bot, says in plain words that the number of Factory Lead bots is unknown and reports `unknown` when the bot list cannot be read, skips a sweep whose prompt file is unreadable or whose precheck file is missing, and lists the event automations and the GitLab webhook as manual choices in the Orca UI; it never creates an event automation and never reads or writes a webhook URL.
  When `--sf` points away from `~/.orca/software-factory`, the step is `unknown`, says why in plain words and creates no live sweep even with `--yes`, a yes at a terminal or a dry run.
- State file: `state/setup.json` holds the records for models, automations and the first dry run.
  A missing file counts as empty and is created on the first successful action.
  An existing file that is unreadable, a symlink or not valid JSON is never rewritten; a symlinked or inaccessible `state/` folder, a `state/` path that exists but is not a directory, and a file whose `models`, `automations` or `dryRun` field is present and is not a JSON object are unusable too; setup names the path or field and the next step, shows steps 4 to 6 as `unknown` and runs no `orca bot set`, no `orca automations create` and no dry-run script, so no result is lost and nothing is changed without a record.
  Steps 4 to 6 print their numbered heading and `next:` line before their detail lines and print one `models are now <status>` or `automations are now <status>` line (step 6 prints `the first dry run is now <status>`) with the new next step when an action changes the status or the next step.
- First dry run: after a yes, setup runs `bin/watchdog.sh --dry`, `bin/recover.sh --dry` and `precheck-intake.sh` from the install folder with stdin from `/dev/null`, always all three in order.
  Exit 0 passes for the first two and exit 0 or 1 passes for the precheck; any other exit fails, the output of each command is printed unchanged above its result line, and a pass records `dryRun` with `"result": "pass"` and the three exit codes in `state/setup.json`.
  A failure records nothing and prints the next step; a missing or non-executable script is reported as a fail with its path, and `--sf` pointing away from `~/.orca/software-factory` makes the step unknown and runs nothing because the installed scripts resolve their own install folder.
  A dry run of setup prints the commands it would run only while step 6 is not done and runs none of them.
- `<factory-lead-bot-id>`: when exactly one Factory Lead exists and the Architect `SOUL.md` still holds the placeholder, step 3 is not done.
  If the file equals the rendered template apart from that placeholder, a terminal yes or `--yes` fills the id, with a backup.
  If it has other content as well, setup shows a diff and asks at a terminal before replacing only the placeholder, with a backup; `--yes` never changes that file and without a terminal it is left and listed as remaining.
  With zero or two Factory Lead bots the placeholder is left, listed as remaining with a clear next step, and a changed Architect file that holds a real bot id is never replaced.
  A changed Architect file with no real id gets the normal diff and question.
  When the id cannot be resolved, an Architect file that differs from the rendered one only by a real id in place of the placeholder counts as done.
- Dashboard (optional): step 7 checks `orca plugin list --json` for `pstonesudol.software-factory` and, when it is absent, asks whether to install the latest released dashboard plugin; the default is no.
  It runs exactly `orca plugin install pstonesudol/orca-software-factory-plugin`, with no version and never with `--approve`, and stdin from `/dev/null`.
  Exit 3 is the normal path: setup prints Orca's output unchanged, including its `--approve` command and fingerprint, then prints `Read what the dashboard is allowed to do. If you agree, run the command above yourself. Setup never approves it.` and never runs the approve command.
  Exit 0 prints Orca's output and makes the final step 7 line read `7. Dashboard (optional): installed`; any other exit prints Orca's error and one plain line, and setup continues.
  When `orca` is missing or `orca plugin list --json` cannot be read, setup prints one plain line, skips the question and continues.
  When the plugin is already installed, setup shows its version, asks nothing and names `orca plugin update pstonesudol.software-factory`; setup never updates it.
  Without a terminal and without `--yes` the question is skipped; `--yes` attempts the install with or without a terminal because it can never approve anything.
  `--dry-run` makes no `orca` plugin call at all, not even `orca plugin list --json`; step 7 always prints a status saying it was not checked because this is a dry run and the exact install command, with the same numbered steps as a real run so only the step 7 status text differs.
  No dashboard outcome is added to what is left or changes the exit code.
- `--dry-run` prints the steps and what it would do, prompts for nothing, writes nothing and prints the `setup/doctor.sh` command instead of running it.
  It uses the same exit rule as a real run: exit 1 while any step is not done or unknown, and doctor does not count because it is not run.
- `--yes` accepts the yes or no prompts, except replacing changed bot instructions (including an Architect `SOUL.md` with the placeholder and other content) and creating the Factory approval sweep, accepts filling the placeholder only when the Architect file is otherwise identical to the rendered template, and attempts the optional dashboard install.
- `--sf DIR` points at another install folder, and `--offline` is passed to `setup/doctor.sh`.
  When `--sf` is not `~/.orca/software-factory`, steps 4 to 6 are `unknown` with the reason and run none of their actions, even with `--yes`, a yes at a terminal or `--dry-run`.

Exit 0 means every step is done and `setup/doctor.sh` passes, 1 means anything is left (including an unknown status or a `setup/doctor.sh` FAIL), and 2 means a usage error or an unreadable install.
A failed read inside a step is shown as `unknown` and never as missing.
The command never sets `enabled` to true, never turns on merging, never changes `intake-policy.json`, and writes nothing outside `~/.orca/bots/<folder>/SOUL.md` (never through a symlink), `backups/setup-<timestamp>/` and `state/setup.json`.

## 3. Edit the policy

Open `~/.orca/software-factory/intake-policy.json` and fill the rest by hand:

- `approvedByUser`: the date you approved this policy.
- `linear.excludedProjects`: projects the factory must never touch.
- `forbiddenProviders`: providers or harnesses the factory must never use. It does not restrict which provider or harness a stage worker uses; `bin/score-pr.sh` refuses a judge from a listed provider, and `setup/validate-policy.sh` warns while it is a placeholder. Removing or narrowing a provider's entry is what allows standalone Claude Code for a role in the policy (see [guide/models.md](../docs/guide/models.md#model-roster)).
- `models.<role>`, `ideas.models.design` and `ideas.models.criteria`: exact model ids, first choice then failover. Check each OpenCode id against `opencode models`; for a `claude/<model>` entry, which runs in Claude Code with the prefix stripped, check the model id in Claude Code instead. Use full ids, never aliases. Only list providers you are willing to use and pay for.
- `scoring` (optional, only for `bin/score-pr.sh`): `enabled` (off by default) and `repositories` (each matching a key under `repositories`) are validated now but not yet enforced by any scorer; enforcement is a separate, later change. Map each model family to id substrings in `scoring.families`, and each family to a judge model from another family in `scoring.judgeFor`. Optionally list the allowed judge model ids in `scoring.judgeModels`; when that list is absent, the values in `scoring.judgeFor` are the allowed judges (or the script defaults when neither `scoring.families` nor `scoring.judgeFor` is set). A judge must be from a different known family than the builder and never from a provider in `forbiddenProviders`; it does not need to be listed in `models.spec-validator`. Until you fill it in, the script refuses to run.
- `merge.approvedByUser`: the date you approved bot merges, only when you set `merge.allowBotMerge` to true.
- Keep `"enabled": false`, `merge.mode` `onApproval` and `merge.allowBotMerge` false for now.

## 3b. GitLab repositories

The installer's wizard only fills in a GitHub repository. For a GitLab one, add or edit its block in `intake-policy.json` by hand:

```json
"My GitLab App": {
  "path": "~/Code/my-gitlab-app",
  "forge": "gitlab",
  "host": "gitlab.example.com",
  "project": "group/sub/my-gitlab-app",
  "baseBranch": "main",
  "slug": "my-gitlab-app",
  "team": "ENG",
  "checksRe": "^(build|test)",
  "requiredCheckCount": 2
}
```

`forge` defaults to `github`, so every existing policy is unchanged; set it to `gitlab` only for a GitLab repository. `host` defaults to `gitlab.com`; set it for a self-hosted instance. `project` is the path under that host, nested groups allowed (`group/sub/project`), never the full URL. `glab` must be signed in to that host (`glab auth login --hostname gitlab.example.com`), and `glab auth status` is checked per host, never once for the whole install. `checksRe` and `requiredCheckCount` mean the same as on GitHub: they match job names in the merge request's head pipeline. The GitLab labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use, the same as on GitHub. Set `merge.approval.command` only to a word that is not a GitLab quick action; the install refuses a policy that sets it to `/merge` for a GitLab repository, because that quick action would merge the request by itself.

## 4. Linear labels and GitHub labels

Create in your Linear team: `agent-ready`, `needs-human`, `plan-approval-required`, `aspirational`, `security`, `idea`, `spec-ready`, `needs-revision`, `approve-split`, `approve-project`, `merge-approval-required`, `auto-merge-ok`, `install-approved`, `install-approval-required`. `docs-only`, `short-plan` and `normal-plan` are optional labels the owner may add: `docs-only` skips `triage` and `spec` on a documentation-only ticket, `short-plan` opts a qualifying ticket into shorter planning, and `normal-plan` always forces normal planning; none of them is required by `setup/doctor.sh`. The GitHub PR labels `awaiting-merge-approval`, `merge-approved` and `factory-watch` are created on first use. See [Labels](../README.md#labels) in the README for what each label means and who adds it.

For a quicker route, run `orca-factory setup` (see [section 2c](#2c-guided-setup)): it lists the exact missing labels per team and checks the bots and bot instructions in the same pass.

For project mode, authorize the Linear MCP connector for Factory Lead in the owner's workspace. Check that it provides `save_project`, `save_milestone`, `save_issue`, `get_issue`, `list_projects`, `list_issues` and `list_milestones`. It acts as the owner. Projects can only be canceled through this connector, not archived or deleted. Without it, project requests stop with `needs-human`.

Enable `ideas.enabled` for the idea sweep. On `spec-ready` choose `approve-split` for child tickets or `approve-project` for a new project with milestones and groomed tickets. Verification registers the project automatically under the same repository. Remove `plan-approval-required` and add `agent-ready` separately for each ticket. Intake waits for blockers to be Done or Canceled.

## 5. Bots

Create ten Orca bots: Factory Lead, Architect, Spec Validator, Developer, QA Validator, PR Maintenance, Code Reviewer, Lightweight Triage, Complex Escalation and Installer. `bin/run.sh` decides per policy entry: an entry written as `claude/<model>` starts in Claude Code with `--agent claude --model <model>` (the `claude/` prefix stripped), and every other entry starts through OpenCode with `--agent opencode --model <id>`. See [guide/bot-setup.md](../docs/guide/bot-setup.md#bot-setup-one-time-manual) for which agent and model to set on each bot, the mixed-list rule, the commands, and the pitfalls found in practice. Copy each rendered `SOUL.md` from `~/.orca/software-factory/bots-rendered/` into its bot folder under `~/.orca/bots/`, and set each bot's agent and model with the commands in that guide. Set the Code Reviewer bot to review by itself instead of starting worker agents with `orca bot set --bot "Code Reviewer" --code-work self`. Put the Factory Lead's bot id into the Architect SOUL.md where it says `<factory-lead-bot-id>`. Set `FACTORY_LEAD_BOT_ID` at install time only when the id is already known; otherwise, after creating the bots, replace `<factory-lead-bot-id>` by hand in the Architect SOUL.md under `~/.orca/bots/`.

For a quicker route, run `orca-factory setup` (see [section 2c](#2c-guided-setup)): it lists the missing bots by name and purpose, checks and fills each rendered `SOUL.md` in the bot folder matched by the id in `bot.json`, and can set each bot's agent and model from the policy after a yes.

The default is that bots never merge, which needs nothing from you. If your global agent instructions also say agents must never merge a pull request, that stays true. Only add a narrow carve-out (see `docs/guide/merge.md`, "Merge mode choices") if you decide to let the factory merge.

### Installer bot and install approval

The Installer is a maintenance bot, not a pipeline stage. Create its Orca bot from `~/.orca/software-factory/bots-rendered/installer/SOUL.md` like the others and set its agent and model as in [guide/bot-setup.md](../docs/guide/bot-setup.md#bot-setup-one-time-manual). It installs one merged fix at a time into the live factory from the template checkout at that merged commit with:

```bash
bin/install-fix.sh <PR or commit> [TICKET]
```

Each install needs the owner's approval on its Linear ticket: the owner adds the label `install-approved` and removes `install-approval-required` if it is present. The Installer only reads those labels and never adds `install-approved` itself. Pass the ticket as the second argument or set `INSTALL_TICKET`; for a PR only the branch name may supply it, and the PR URL must appear in the ticket's Linear attachments. The approved head SHA is recorded in `state/install-approvals/<TICKET>.json` and a different head is refused. The command takes the atomic `install` lock for the whole run and refuses while any implementation or idea claim is active or while any repository's merge-queue-<slug> lock (or a legacy `merge-queue` lock), a fresh `settings` lock, e2e or any per-PR lock is held; `claimctl.sh claim`, the intake sweep and new pr-<N>, merge-queue, merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock acquisitions also refuse while that lock is held. It also refuses while any recorded factory script is running, naming the script, before it changes any file and without a rollback, including when the fix changes `bin/lib.sh` and the scan falls back to strict mode, at the first gate and again just before the upgrade. It backs up every changed live and snapshot file plus `snapshot/manifest.json` into `backups/install-<UTC-stamp>/`, applies only the installer-owned files of that fix through the `setup/init.sh upgrade` path, runs the template tests, dry-runs the sweeps and prechecks, and restores the backup on any failure. It prints the backup path and a one-line rollback command on success and after a failure that changed files; a refusal before any change prints neither. It never touches `intake-policy.json`, `logs/` or your `~/.orca/bots/` folders. See `docs/playbook/installer.md`, "Installer role", for the full checklist.

## 6. Automations

Review `~/.orca/software-factory/prompts/create-automations.sh`, then run its commands from `~/.orca/software-factory/`. The scheduled sweeps (intake, health, idea, approval and the weekly score summary) can be created from the CLI. The four event automations (CI failed, review comment, issue created, issue moved) were scoped in the Orca UI, and the exact CLI scope syntax is not verified, so create those in the UI.

For a quicker route, run `orca-factory setup` (see [section 2c](#2c-guided-setup)): it creates the missing general scheduled sweeps by exact name after a yes, gives the Factory approval sweep its own question at a terminal that `--yes` never answers, lists the event automations as manual, and ends with `setup/doctor.sh` and a plain list of what is left.
The scheduled sweeps are created with `--precheck "$HOME/.orca/software-factory/bin/sweep.sh <kind>" --precheck-timeout 600` and a prompt that reads the report and acknowledges it once.
A live automation already created with an old precheck is moved after the repository change merges by one `orca automations edit` that changes precheck, timeout and prompt together; the exact edit and rollback commands per automation are in `automations/README.md`, and `setup/doctor.sh` warns about any scheduled sweep still on an old precheck.
The approval sweep still needs its own owner yes before it is edited.

## 7. Dry runs, then one ticket

1. From `~/.orca/software-factory/`: `bin/watchdog.sh --dry`, `bin/recover.sh --dry`, `bin/approvals.sh --dry`, `bin/release-holds.sh --dry`, `bin/remediate.sh --dry`.
2. Run each `precheck-*.sh` and read its exit code (0 work exists, 1 nothing to do, 2 broken). Test with a minimal PATH: `env -i HOME=$HOME PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin ./precheck-intake.sh`.
3. Make a throwaway ticket whose title starts with `[FACTORY E2E TEST]` and list that prefix in `linear.excludedTitlePrefixes`.
4. Pick one small, self-contained ticket, set `linear.onlyIssues` to it, set `enabled` to true, and watch it through. With `merge.allowBotMerge` false the factory reports the pull request as ready and you merge it by hand; the `merge-approved` label or `/merge` comment works only once bot merging is switched on (see [guide/merge.md](../docs/guide/merge.md#merge-mode-choices)).
5. Clear `onlyIssues` only after that works. Consider `auto` merge mode much later, if ever; `auto` also needs `merge.allowBotMerge` true.

For a quicker route, run `orca-factory setup` (see [section 2c](#2c-guided-setup)): it runs `bin/watchdog.sh --dry`, `bin/recover.sh --dry` and `precheck-intake.sh` after a yes and records a pass in `state/setup.json`.

## 8. If something goes wrong

Read [docs/guide/troubleshooting.md](../docs/guide/troubleshooting.md#troubleshooting) for what you see, how to confirm the cause with a read-only command and the safe fix.

Set `"enabled": false` in the policy: every sweep then only reports. Claims live in `state/claims/<KEY>/`; `bin/claimctl.sh` lists and releases them. Logs are in `logs/factory.jsonl`.
