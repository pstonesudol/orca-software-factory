# Contributing

Thanks for taking a look at Orca Software Factory. This repository is a template and a worked example, and contributions are welcome.

Start with [setup/INSTALL.md](setup/INSTALL.md) as the single starting guide. It takes you from a fresh clone to your first reviewed pull request.

## Reporting issues

Open a GitHub issue using the [issue templates](.github/ISSUE_TEMPLATE/). Describe what you expected, what happened, and the steps to reproduce it. For a bug in the factory itself, run `orca-factory report` and attach the file it writes, after reading the file yourself. Include your macOS version and any relevant command output, but never paste tokens, keys or other secrets.

## Reporting security problems

Do not open a public issue with technical details. Follow [SECURITY.md](SECURITY.md) to report a vulnerability or an unsafe default privately, either through GitHub private vulnerability reporting or by contacting `@pstonesudol`.

## Development setup

The prerequisites are copied from [docs/INIT.md](docs/INIT.md) section 1:

- macOS. Nothing else was tested.
- [Orca](https://github.com/stablyai/orca) installed and signed in, with the `orca` command on your PATH (`orca --version`).
- `gh` logged in as an account that can push and open PRs on your repository (`gh auth login`, then `gh auth status`).
- `jq` and `git` (`brew install jq`).
- OpenCode working with at least two models you are happy to pay for (`opencode models`).

There are no build steps and no package installs for this repository. It is shell scripts plus markdown.

Write one sentence per line in `docs/PLAYBOOK.md`, `docs/GUIDE.md`, `docs/playbook/` and `docs/guide/` so two pull requests editing different sentences of the same paragraph do not conflict. `bash scripts/one-sentence-per-line.sh --check <files>` reports a line that breaks the rule and `--write` fixes it.

## Local checks

Run these from the repository root. They mirror the `.github/workflows/ci.yml` jobs.

CI tests every push to a pull request and every push to `main` on Linux, with the eight suite shard jobs and the required `tests` check. The full macOS suite run happens before a merge instead: `ci-macos.yml` starts only when a pull request gets the `ci: macos` label, which `bin/merge.sh` adds inside the merge queue lock after updating the branch, and it posts the result as the commit status `tests macOS` on the pull request head. A push to an unapproved pull request therefore starts no full macOS suite run; with `testWhileWaiting` on, an early trial branch can start the macOS suites before owner approval, while a push to an unapproved pull request still does not. Each suite shard job in both workflows runs the script syntax check as its first step. The `formula` job is the one job that still uses a macOS runner on a pull request push, because Homebrew is macOS only: it runs on `macos-latest` for pull requests too. It builds the release archive locally, generates the formula with `scripts/brew-formula.sh`, taps a temporary local tap to install it and runs `brew test`; `tests/brew-formula-suite.sh` covers the generator and the job shape. Scripts and suites must therefore work with macOS bash 3.2 and BSD tools and with the Linux tools: `date` and `stat` take different options, so use `iso_to_epoch` from `bin/lib.sh` in scripts and the helpers in `tests/portable.sh` in suites. Run the suites you change on a Mac before you open the pull request, because Linux CI cannot find a macOS-only problem.

```bash
# 1. Syntax-check every script (first step of the ci.yml and ci-macos.yml "suites" jobs)
for f in setup/*.sh tests/*.sh prechecks/*.sh bin/*.sh shim/* scripts/*.sh automations/*.sh docs/assets/*.sh; do bash -n "$f"; done

# 2. Run every test suite (ci.yml "suites" jobs, full serial loop; ci-macos.yml runs the same shards on macOS)
# Wrappers are skipped here because each part also matches tests/*-suite.sh and is run directly.
shopt -s nullglob
for s in tests/*-suite.sh; do
  grep -q '^# suite-parts:' "$s" && continue
  bash "$s"
done

# 3. shellcheck changed shell files only (normal local run; reports a difference from lint)
bash bin/shellcheck-changed.sh --base origin/main --severity warning --want-version 0.11.0

# 4. shellcheck every script (mirror of the ci.yml "lint" job, which stays the full check on the pull request)
docker run --rm -v "$PWD:/mnt:ro" -w /mnt \
  koalaman/shellcheck:v0.11.0 -S warning \
  automations/*.sh bin/*.sh docs/assets/*.sh prechecks/*.sh setup/*.sh \
  scripts/*.sh shim/gh shim/glab shim/orca tests/*.sh tests/live/*.sh

# 5. actionlint (ci.yml "lint" job)
docker run --rm -v "$PWD:/mnt:ro" -w /mnt rhysd/actionlint:1.7.12
```

When docker is not usable, checks 4 and 5 can be run from local `shellcheck` and `actionlint` binaries with the same arguments, and the docker-based checks should be noted as not run. Check 3 prints SKIPPED when no shell file changed against the base branch.

To run only the suites affected by your change, one at a time, on the Mac:

```bash
bash scripts/affected-suites.sh --base origin/main
```

`bash scripts/affected-suites.sh --base origin/main` prints one suite path per line on stdout and a summary on stderr, and runs nothing itself; run each printed path with `bash <path>` one after another. While working on one case, run only the suite part that covers it. When the work is finished, run every suite that `scripts/affected-suites.sh` prints once, before the push or hand-off, not after each edit. The full suite set is left to the pull request checks. If the script fails (for example the base ref cannot be read), run the suites named in the plan instead. The full serial loop in step 2 and the shard command below stay available for anyone who wants them.

The large suites are thin wrappers around smaller topic suites. `tests/remediate-suite.sh`, `tests/merge-suite.sh` and `tests/cleanup-suite.sh` each carry one `# suite-parts: <part> ...` marker line and exec `tests/run-parts.sh`, which runs the named parts in order, keeps going after a failure and prints a summed `RESULT` line. A part is a normal `tests/<name>-suite.sh` file that sets `D`, sources its shared `<topic>-lib.sh` and ends with its own `RESULT` line. To add a part, create the suite file and add its name to the matching wrapper's marker line; never rely on a glob, and do not edit a wrapper's part list by hand in more than one place. Wrappers are never selected by `scripts/affected-suites.sh`, never planned by `scripts/shard-suites.sh` and never run by `bin/install-fix.sh`; their parts are.

To run one Linux CI group locally, for example group 2 of 8:

```bash
bash scripts/run-suites.sh --shards 8 --jobs 2 --timeout 1020 2
```

Linux CI runs two suites at a time in each group through `scripts/run-suites.sh`, with a 17 minute limit per suite, using `tests/suite-weights.tsv`. `bash scripts/shard-suites.sh --plan` prints the shard split with its total weights, and `bash scripts/shard-suites.sh --shards 8 --verify` checks that the shards cover every `tests/*-suite.sh` exactly once. A suite that is not yet listed in `tests/suite-weights.tsv` gets the default weight of 60 seconds and is still assigned to a shard. A pull request must not edit `tests/suite-weights.tsv`; a suite with no row gets the default weight of 60 seconds, and the file is refreshed separately from a finished CI run on `main` with `scripts/refresh-suite-weights.sh --run <run-id>`. A refresh from an older run with a different group count needs `--shards N`.

The macOS workflow runs five groups, each running two suites at a time through `scripts/run-suites.sh`, with its own 35 minute limit per suite and macOS specific timing file. To run one macOS group locally, for example shard 4 of 5:

```bash
bash scripts/run-suites.sh --shards 5 --jobs 2 --timeout 2100 --weights tests/suite-weights-macos.tsv 4
```

`scripts/refresh-suite-weights.sh --workflow macos --run <run-id> --branch <branch>` refreshes `tests/suite-weights-macos.tsv` separately from a finished `CI macOS` run; name the branch explicitly because macOS runs happen on labeled pull requests and `factory/batch` pushes rather than on `main`. A pull request must not edit `tests/suite-weights-macos.tsv`.

The test suites under `tests/` use stubs and temporary directories; they do not call GitHub, GitLab, Linear or Orca live.

## Commits and pull requests

- Use Conventional Commits for commit messages and pull request titles, for example `feat: add a dry run to merge.sh (ENG-12)` or `docs: fix the install steps (ENG-34)`. Valid types include `feat`, `fix`, `docs`, `chore`, `refactor` and `test`.
- Fill in every section of [.github/pull_request_template.md](.github/pull_request_template.md): Summary, Related issues, Verification, and Risks / rollout. Replace every visible placeholder with real content.
- Keep prose free of em dashes and en dashes, matching the repository rule.
- Run the local checks above and record the exact commands and results in the Verification section.

## Changelog entries

Do not edit `CHANGELOG.md` directly in a pull request. When you change what users see, add one small file per ticket at `changelog.d/<TICKET>.md`, for example `changelog.d/DEV-123.md`:

```markdown
### Added

- A short description of the user-visible change.
```

Use only the Keep a Changelog headings `### Added`, `### Changed`, `### Deprecated`, `### Removed`, `### Fixed` or `### Security`. The first non-blank line must be a section heading, and every heading needs at least one `- ` bullet. Indented continuation lines and blank lines are allowed; other content is rejected. The file name must be `<TICKET>.md` with a ticket key such as `DEV-123`; `changelog.d/README.md` is skipped and non-`.md` files are ignored. At release time, run `scripts/changelog.sh build --version X.Y.Z` to combine the entry files into `CHANGELOG.md` in section order and remove the files it used; bump `VERSION` to the same `X.Y.Z` in that same change so the two stay in step; `scripts/changelog.sh check` validates the entries and `scripts/changelog.sh build --dry-run` previews the change without writing anything.

## Releases

Releases are tag-driven and are published only by the workflow at `.github/workflows/release.yml`. Follow these steps:

1. On a branch, run `bash scripts/changelog.sh build --version X.Y.Z` to fold the entry files into a `## [X.Y.Z] - <date>` section of `CHANGELOG.md`, and bump `VERSION` to the same `X.Y.Z` in the same change. Merge that pull request to `main`.
2. Check the release locally without publishing anything:
   - `bash scripts/release-check.sh check --tag vX.Y.Z`
   - `bash scripts/release-archive.sh --version X.Y.Z --commit "$(git rev-parse HEAD)" --out /tmp/rel`
   - `cd /tmp/rel && shasum -a 256 -c orca-factory-X.Y.Z.tar.gz.sha256`
3. **Only the owner pushes tags**, by hand, on a commit that is already on `main`: `git tag vX.Y.Z && git push origin vX.Y.Z`. No factory script, worker or workflow creates or pushes a tag; a test enforces that rule.
4. Pushing the tag starts the workflow. It stops without publishing when the tag does not match `VERSION`, when `CHANGELOG.md` has no section for that version, when the tagged commit is not on `main`, or when the syntax check or any test suite fails. When every gate passes, it publishes one GitHub release with that version's changelog section as its notes and two assets: `orca-factory-X.Y.Z.tar.gz` and `orca-factory-X.Y.Z.tar.gz.sha256`.
5. After the release is published, prepare the Homebrew formula for the separate `pstonesudol/homebrew-tap` repository: download `orca-factory-X.Y.Z.tar.gz` and its checksum from the release, verify the asset with `shasum -a 256 -c orca-factory-X.Y.Z.tar.gz.sha256`, then run `bash scripts/brew-formula.sh --version X.Y.Z --sha256 <hash> --force --out <path in the tap clone>/Formula/orca-factory.rb`. Use `--force` because from the second release on the formula file already exists in the tap clone. Publishing the tap repository is DEV-579.

The archive carries a generated `SOURCE_COMMIT` file at its root next to `VERSION`. That file is never committed (`.gitignore` excludes it), and it is what makes an install from a release archive record the real source commit instead of `unknown`.
