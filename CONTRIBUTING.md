# Contributing

Thanks for taking a look at Orca Software Factory. This repository is a template and a worked example, and contributions are welcome.

Start with [setup/INSTALL.md](setup/INSTALL.md) as the single starting guide. It takes you from a fresh clone to your first reviewed pull request.

## Reporting issues

Open a GitHub issue using the [issue templates](.github/ISSUE_TEMPLATE/). Describe what you expected, what happened, and the steps to reproduce it. Include your macOS version and any relevant command output, but never paste tokens, keys or other secrets.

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

## Local checks

Run these from the repository root. They mirror the `.github/workflows/ci.yml` jobs.

```bash
# 1. Syntax-check every script (ci.yml "scripts syntax" job)
for f in setup/*.sh tests/*.sh prechecks/*.sh bin/*.sh shim/* scripts/*.sh automations/*.sh docs/assets/*.sh; do bash -n "$f"; done

# 2. Run every test suite (ci.yml "suites" jobs, full serial loop)
shopt -s nullglob
for s in tests/*-suite.sh; do bash "$s"; done

# 3. shellcheck (ci.yml "lint" job)
docker run --rm -v "$PWD:/mnt:ro" -w /mnt \
  koalaman/shellcheck:v0.11.0 -S warning \
  automations/*.sh bin/*.sh docs/assets/*.sh prechecks/*.sh setup/*.sh \
  scripts/*.sh shim/gh shim/glab shim/orca tests/*.sh tests/live/*.sh

# 4. actionlint (ci.yml "lint" job)
docker run --rm -v "$PWD:/mnt:ro" -w /mnt rhysd/actionlint:1.7.12
```

When docker is not usable, checks 3 and 4 can be run from local `shellcheck` and `actionlint` binaries with the same arguments, and the docker-based checks should be noted as not run.

To run one CI shard locally, for example shard 2 of 4:

```bash
plan="$(bash scripts/shard-suites.sh --shards 4 2)" && [ -n "$plan" ] && failed=0 && while IFS= read -r s; do [ -n "$s" ] || continue; bash "$s" || failed=1; done <<< "$plan"; [ "$failed" = 0 ]
```

`bash scripts/shard-suites.sh --plan` prints the shard split with its total weights, and `bash scripts/shard-suites.sh --shards 4 --verify` checks that the shards cover every `tests/*-suite.sh` exactly once. A suite that is not yet listed in `tests/suite-weights.tsv` gets the default weight of 60 seconds and is still assigned to a shard. A pull request must not edit `tests/suite-weights.tsv`; a suite with no row gets the default weight of 60 seconds, and the file is refreshed separately from a finished CI run on `main` with `scripts/refresh-suite-weights.sh --run <run-id>`.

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
