---
displayName: "Factory health sweep"
enabled: true
triggers:
  - provider: schedule
    event: cron_fired
    schedule:
      name: every-30-minutes
      cron: "*/30 * * * *"
x-orca:
  precheck: precheck-health.sh
  runsIn: new
  resultsTo: chat
---
Health sweep. Read ~/.orca/software-factory/intake-policy.json and ~/.orca/software-factory/PLAYBOOK.md and the topic files under `playbook/` it links to and follow them exactly. If enabled is not true, report only and stop. Visit every eligible project in repositories per the playbook, selecting FACTORY_PROJECT for project-specific commands. Run bin/approvals.sh, then bin/release-holds.sh right after it, then bin/watchdog.sh and bin/recover.sh. For every active claim and every open PR on branch factory/*: detect stalls over 2 hours, failing CI, unresolved review comments, conflicts and orphaned claims. Resume or fix within the remediation limit, release dead claims, label needs-human when stuck. Run bin/remediate.sh after bin/watchdog.sh and bin/recover.sh: it starts one pr-maintenance fix worker under the pr-<N> lock for an open pull request whose only blocker is fixable, and leaves it with the owner only when a decision is needed. Run bin/score-failures.sh and name every merged pull request whose scoring failed, with its reason, in the summary paragraph. Run bin/memory-size.sh: exit 1 means the Factory Lead MEMORY.md is over 20 KB, so name the size in the summary paragraph and in your report; exit 2 means it could not be checked, so say why. Never edit or shrink the memory yourself in a sweep. Write a one-paragraph summary to logs/factory.jsonl that names the blocker for each held claim. First run: export PATH="$HOME/.orca/software-factory/shim:$PATH" so posted text is cleaned of em dashes, and never write em dashes. Run results go to the factory log (~/.orca/software-factory/logs/factory.jsonl), never to memory: do not write sweep results, run history, or ticket or pull request status to MEMORY.md or to files under memory/. The factory scripts already write that log, so a quiet run needs no extra line. Write to memory only a lasting fact or an owner decision.
