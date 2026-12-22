# Changelog entries

Each pull request that changes what users see adds one small file here, named `<TICKET>.md` for its Linear ticket, for example `changelog.d/DEV-123.md`. Do not edit `CHANGELOG.md` directly in a pull request: several open pull requests editing the same lines of `CHANGELOG.md` conflict with each other, while separate files under `changelog.d/` merge cleanly.

The file name ticket part must match `[A-Za-z][A-Za-z0-9]*-[0-9]+`. Only files ending in `.md` are read; `README.md` this file is skipped, and other files in this directory are ignored.

Use Keep a Changelog section headings, one of `### Added`, `### Changed`, `### Deprecated`, `### Removed`, `### Fixed` or `### Security`. The first non-blank line must be a section heading, every heading needs at least one `- ` bullet, indented continuation lines and blank lines are allowed, and any other content is rejected. For example:

```markdown
### Added

- A short description of the user-visible change.
```

At release time, from the repository root, run:

```sh
scripts/changelog.sh check
scripts/changelog.sh build --dry-run
scripts/changelog.sh build --version X.Y.Z
```

`check` validates the entry files and writes nothing. `build --dry-run` prints the unified diff against `CHANGELOG.md` and the entry files it would remove, without changing anything. `build` merges the entries into the right sections in canonical Keep a Changelog order with a stable ticket order, appends to existing sections, and removes the entry files it used. Without `--version` the entries go into `## [Unreleased]`; with `--version X.Y.Z` they go into a new `## [X.Y.Z] - <UTC date>` section. The script leaves link reference lines at the bottom of `CHANGELOG.md` (such as `[X.Y.Z]: ...`) for the releaser to add. Commit the `CHANGELOG.md` change and the removed entry files after running it.
