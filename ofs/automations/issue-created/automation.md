---
displayName: "Factory event: linear.issue_created"
enabled: true
triggers:
  - provider: linear
    event: issue_created
    filter:
      teams:
        - <TEAM>
x-orca:
  precheck: none
  runsIn: new
  resultsTo: thread
---
Event linear.issue_created. First run: export PATH="$HOME/.orca/software-factory/shim:$PATH" (posted text is then cleaned of em dashes). Never write em dashes. Read ~/.orca/software-factory/intake-policy.json and ~/.orca/software-factory/PLAYBOOK.md and ~/.orca/software-factory/playbook/events.md and ~/.orca/software-factory/playbook/repositories-and-claims.md and ~/.orca/software-factory/playbook/pipeline.md and follow them exactly. If enabled is not true, report only and stop. Run ~/.orca/software-factory/bin/event-guard.sh key <issue key from the event> first; if it exits 10 exit silently and touch nothing. Only if it exits 0 and the issue is eligible per the policy: run the Claim step for that issue only, then the pipeline. Idea tickets belong to the idea sweep, never claim them. Run results go to the factory log (~/.orca/software-factory/logs/factory.jsonl), never to memory: do not write sweep results, run history, or ticket or pull request status to MEMORY.md or to files under memory/. The factory scripts already write that log, so a quiet run needs no extra line. Write to memory only a lasting fact or an owner decision.
