# Guide: an extra test on a Mac or Windows before merging

## What the extra test does

An optional pre-merge test is a commit status that must pass on the exact commit being merged before `bin/merge.sh` merges it.
When a repository sets `preMergeStatus`, the factory waits for that status and adds the pull request label in `preMergeStatusLabel` so the test workflow starts on the current head.
The factory removes that label first when it is already there, then adds it again, and it waits for the status to pass.
Most websites do not need this extra test, and enabling it makes every merge slower because the merge waits for the extra run.
Your project must already have such a test in its GitHub or GitLab project, and the factory never creates one.
The factory itself runs only on macOS, as `CONTRIBUTING.md` and section 1 of `setup/INSTALL.md` say, so Windows here means a Windows test job in your project's own CI, not a Windows factory.
GitLab repositories skip the gate because their merge requests do not use these commit statuses.
With batch merging on, `bin/merge-batch.sh` pushes a `factory/batch/**` branch without a pull request and waits for the status on that commit, so the example workflows below also run on a push to those branches.

## The three policy keys

All three keys live in the project's block under `repositories.<project>` in `intake-policy.json`.
`setup/init.sh` writes the first two when you answer yes to its optional question, and it does not write the third.
The default wait is 180 minutes, and you can change it in the policy after setup.

| Key | Default | Meaning |
|---|---|---|
| `preMergeStatus` | empty (no gate) | Commit status context that must pass on the exact commit being merged. |
| `preMergeStatusLabel` | `ci: macos` | Pull request label that starts the workflow posting that status. |
| `preMergeStatusWaitMinutes` | `180` | Total wait in minutes for the status to pass before the merge gives up. |

## Example macOS workflow

Save this as `.github/workflows/pre-merge-macos.yml` and set `preMergeStatus` to `tests macOS`.
The `test` job runs pull request code with read only permissions, and the separate `pending` and `report` jobs are the only ones allowed to post the commit status.
The `actions/checkout` step is pinned by commit SHA, and you should replace the placeholder with a real 40 character commit SHA and pin every other action the same way.

```yaml
name: Extra macOS test before merge
on:
  pull_request:
    types: [labeled]
  push:
    branches: ['factory/batch/**']
permissions:
  contents: read
jobs:
  pending:
    if: "!cancelled() && (github.event.label.name == 'ci: macos' || github.event_name == 'push')"
    runs-on: ubuntu-latest
    permissions:
      statuses: write
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}
    steps:
      - run: gh api "repos/$REPO/statuses/$HEAD_SHA" -f state=pending -f context="tests macOS"
  test:
    needs: [pending]
    if: "github.event.label.name == 'ci: macos' || github.event_name == 'push'"
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@<40-character-commit-sha>
        with:
          ref: ${{ github.event.pull_request.head.sha || github.sha }}
          persist-credentials: false
      - run: ./scripts/test-macos.sh
  report:
    needs: [test]
    if: "!cancelled() && needs.test.result != 'cancelled' && (github.event.label.name == 'ci: macos' || github.event_name == 'push')"
    runs-on: ubuntu-latest
    permissions:
      statuses: write
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}
      RESULT: ${{ needs.test.result }}
    steps:
      - run: |
          if [ "$RESULT" = "success" ]; then state=success; else state=failure; fi
          gh api "repos/$REPO/statuses/$HEAD_SHA" -f state="$state" -f context="tests macOS"
```

## Example Windows workflow

Save this as `.github/workflows/pre-merge-windows.yml` and set `preMergeStatus` to `tests Windows` and `preMergeStatusLabel` to `ci: windows`.
This example sets `defaults.run.shell: bash`, so every step runs in bash on the Windows runner.
The `test` job runs pull request code with read only permissions, and the separate `pending` and `report` jobs post the commit status.
The `actions/checkout` step is pinned by commit SHA here too, and replace the placeholder with a real 40 character commit SHA and pin every other action the same way.

```yaml
name: Extra Windows test before merge
on:
  pull_request:
    types: [labeled]
  push:
    branches: ['factory/batch/**']
permissions:
  contents: read
defaults:
  run:
    shell: bash
jobs:
  pending:
    if: "!cancelled() && (github.event.label.name == 'ci: windows' || github.event_name == 'push')"
    runs-on: ubuntu-latest
    permissions:
      statuses: write
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}
    steps:
      - run: gh api "repos/$REPO/statuses/$HEAD_SHA" -f state=pending -f context="tests Windows"
  test:
    needs: [pending]
    if: "github.event.label.name == 'ci: windows' || github.event_name == 'push'"
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@<40-character-commit-sha>
        with:
          ref: ${{ github.event.pull_request.head.sha || github.sha }}
          persist-credentials: false
      - run: ./scripts/test-windows.sh
  report:
    needs: [test]
    if: "!cancelled() && needs.test.result != 'cancelled' && (github.event.label.name == 'ci: windows' || github.event_name == 'push')"
    runs-on: ubuntu-latest
    permissions:
      statuses: write
    env:
      GH_TOKEN: ${{ github.token }}
      REPO: ${{ github.repository }}
      HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}
      RESULT: ${{ needs.test.result }}
    steps:
      - run: |
          if [ "$RESULT" = "success" ]; then state=success; else state=failure; fi
          gh api "repos/$REPO/statuses/$HEAD_SHA" -f state="$state" -f context="tests Windows"
```

## Labels and bot merging

With bot merging off, `bin/merge.sh` never adds the label, so the owner adds `preMergeStatusLabel` to the pull request by hand when the extra test is needed before a manual merge.
With bot merging on, `bin/merge.sh` adds the label inside the merge queue lock after updating the branch, so the extra test runs on the exact commit being merged.
This is an owner action and the example policy ships with the gate empty; see [POLICY.md](../POLICY.md) for the full key reference and [merge.md](merge.md) for merge modes.

## One rerun of a failed test group

When a required Mac or Linux test group fails or times out, the factory reruns the failed jobs of that workflow run once on the same commit.
The preMergeStatus context counts as a test group, so a failed or timed out macOS run is rerun once through the same GitHub failed jobs request.
Lint, PR title, PR description and any unidentified check are never rerun.
The rerun gets no extra time beyond the existing wait limits, and a second failure, an unreadable result or a moved commit follows the normal failure path.
A pass on the second try is logged once with the suite and test names where they can be read, and appears in the weekly report printed by `bin/worker-report.sh`.
A rerun does not count a repair round and keeps the owner's approval.
