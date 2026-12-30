---
displayName: "Factory intake sweep"
enabled: true
stage: claim
triggers:
  - provider: schedule
    event: cron_fired
    schedule:
      name: every-10-minutes
      cron: "*/10 * * * *"
x-orca:
  precheck: precheck-intake.sh
  runsIn: new
  resultsTo: chat
---
Intake sweep. Read ~/.orca/software-factory/intake-policy.json and ~/.orca/software-factory/PLAYBOOK.md and ~/.orca/software-factory/playbook/pipeline.md and the topic files under `playbook/` it links to and follow them exactly. If enabled is not true, report only and stop. Run bin/release-holds.sh first, so a claim whose blocker already settled frees its implementation slot before intake counts them. Run the Claim step and the pipeline for eligible issues up to the concurrency limit. Skip issues that already have a claim. First run: export PATH="$HOME/.orca/software-factory/shim:$PATH" so posted text is cleaned of em dashes, and never write em dashes. Run results go to the factory log (~/.orca/software-factory/logs/factory.jsonl), never to memory: do not write sweep results, run history, or ticket or pull request status to MEMORY.md or to files under memory/. The factory scripts already write that log, so a quiet run needs no extra line. Write to memory only a lasting fact or an owner decision.
