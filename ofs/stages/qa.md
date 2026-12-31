Independently verify the implementation. Run the same checks as the plan and give evidence for every acceptance criterion.
Every local check (test suites, lint, typecheck, shellcheck, actionlint, unit tests, builds used as a check and the policy test commands) runs as bin/with-check.sh -- <command> (with bash -c for a compound command), each suite or shard on its own and never several suites in parallel inside one wrapper, e2e only through bin/with-lock.sh e2e -- <command>, and a waiting for a free check slot line means the run is queued rather than hung so do not stop and restart it.

Reply PASS or FAIL. On FAIL, say which criterion failed and how you saw it. Do not fix code. The QA evidence is posted on the PR later, so write it verbatim-ready and without em dashes.
