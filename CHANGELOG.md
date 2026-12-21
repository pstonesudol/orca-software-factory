# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Open source essentials: CI and MIT badges, a contributing guide, a code of conduct, a security policy with a contact, a changelog and issue templates.
- A "Further improvements" list in the README covering the security policy, issue templates and changelog.
- `bin/clear-approval.sh` now voids the recorded code review as well as clearing a stale owner approval when a maintenance push changes the pull request's own code, at any claim stage and before the pull request goes back to code review.
- `bin/held-answer.sh` and policy `heldAnswers.ownerOnlyTopics` give a held triage ticket one Architect round before escalating to the owner, with `bin/claimctl.sh set-json` for list-valued claim fields.

[Unreleased]: https://github.com/pstonesudol/orca-software-factory/commits/main
