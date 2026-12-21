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
Health sweep. Read ~/.orca/software-factory/intake-policy.json and ~/.orca/software-factory/PLAYBOOK.md and follow them exactly. If enabled is not true, report only and stop. For every active claim and every open PR on branch factory/*: detect stalls over 2 hours, failing CI, unresolved review comments, conflicts and orphaned claims. Resume or fix within the remediation limit, release dead claims, label needs-human when stuck. Run bin/remediate.sh after bin/watchdog.sh and bin/recover.sh: it starts one pr-maintenance fix worker under the pr-<N> lock for an open pull request whose only blocker is fixable, and leaves it with the owner only when a decision is needed. Write a one-paragraph summary to logs/factory.jsonl. First run: export PATH="$HOME/.orca/software-factory/shim:$PATH" so posted text is cleaned of em dashes, and never write em dashes.
