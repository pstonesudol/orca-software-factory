---
displayName: "Factory event: github.ci_failed"
enabled: true
triggers:
  - provider: github
    event: ci_failed
    filter:
      repos:
        - <github-owner>/<repo>
x-orca:
  precheck: none
  runsIn: new
  resultsTo: thread
---
Event github.ci_failed on <repo>. First run: export PATH="$HOME/.orca/software-factory/shim:$PATH" (posted text is then cleaned of em dashes). Never write em dashes. Read ~/.orca/software-factory/intake-policy.json and ~/.orca/software-factory/PLAYBOOK.md and ~/.orca/software-factory/playbook/events.md and follow them exactly. If enabled is not true, report only and stop. Run ~/.orca/software-factory/bin/event-guard.sh pr <PR number from the event> first; if it exits 10 (busy: lock, active claim, idea lane, test title or a pull request that is neither on a factory branch nor carrying the watch label) exit silently: no comment, label, push or status change on that PR or ticket. Only if it exits 0: take the pr lock, run the pr-maintenance stage within the remediation limit, release the lock. Ignore events authored by AI. Run results go to the factory log (~/.orca/software-factory/logs/factory.jsonl), never to memory: do not write sweep results, run history, or ticket or pull request status to MEMORY.md or to files under memory/. The factory scripts already write that log, so a quiet run needs no extra line. Write to memory only a lasting fact or an owner decision.
