#!/bin/bash
# Orca automations used by the Software Factory. Fill the placeholders, then run each command once.
# Verified: the scheduled sweeps (--trigger cron). NOT verified here: the exact --on scope syntax for event automations;
# create those in the Orca UI or with --on "<source>.<event>" scoped to your GitHub repo or Linear team.
SF="$HOME/.orca/software-factory"; BOT="Factory Lead"

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: github.ci_failed" --on "github.ci_failed" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-ci-failed.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: github.review_comment" --on "github.review_comment" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-review-comment.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: linear.issue_created" --on "linear.issue_created" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-issue-created.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: linear.issue_moved" --on "linear.issue_moved" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-issue-moved.txt)"   # --on scope syntax not verified

orca automations create --name "Factory health sweep" --trigger "FREQ=HOURLY;BYMINUTE=0" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/precheck-health.sh" --prompt "$(cat prompts/health-sweep.txt)"

orca automations create --name "Factory idea sweep" --trigger "*/30 * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/precheck-ideas.sh" --prompt "$(cat prompts/idea-sweep.txt)"

orca automations create --name "Factory intake sweep" --trigger "*/15 * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/precheck-intake.sh" --prompt "$(cat prompts/intake-sweep.txt)"
