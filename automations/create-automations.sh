#!/bin/bash
# Orca automations used by the Software Factory. Fill the placeholders, then run each command once.
# Verified: the scheduled sweeps (--trigger cron). NOT verified here: the exact --on scope syntax for event automations;
# create those in the Orca UI or with --on "<source>.<event>" scoped to your GitHub repo or Linear team.
SF="$HOME/.orca/software-factory"; BOT="Factory Lead"

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: github.ci_failed" --on "github.ci_failed" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-ci-failed.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: github.review_comment" --on "github.review_comment" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-review-comment.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: linear.issue_created" --on "linear.issue_created" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-issue-created.txt)"   # --on scope syntax not verified

# event automation, create in the Orca UI or try: orca automations create --name "Factory event: linear.issue_moved" --on "linear.issue_moved" --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-issue-moved.txt)"   # --on scope syntax not verified

# Merged pull request event automation. Results go to chat, not to thread, because threading would post on every
# merged pull request. The live automation is created by hand once after an install, once the owner agrees; export
# OWNER_REPO=<owner/repo> first so the command is scoped to your repository. If OWNER_REPO is unset or still the
# placeholder, the create is skipped and nothing is created. The intake and health sweeps stay the fallback for a
# lost event.
OWNER_REPO="${OWNER_REPO:-<owner/repo>}"
if [ -n "$OWNER_REPO" ] && [ "$OWNER_REPO" != '<owner/repo>' ]; then
  orca automations create --name "Factory event: github.pr_merged" --on "github.pr_merged in=$OWNER_REPO" \
    --bot "$BOT" --agent opencode --runs-in new --results-to chat \
    --prompt "$(cat prompts/event-pr-merged.txt)"
else
  echo "Skipping Factory event: github.pr_merged: export OWNER_REPO=<owner/repo> first." >&2
fi

# GitLab repositories only, event automation: Orca's generic webhook trigger is "webhook.call", confirmed live via
# "orca automations trigger-options --bot \"$BOT\"" (it is not a named "gitlab.*" source the way github.ci_failed is,
# and does not appear in trigger-options without --bot). Create it once, then have the owner copy its webhook URL
# from the automation's card in Orca ("Copy URL") and paste it into the GitLab project's Settings > Webhooks
# (Pipeline events, Comments, Merge request events). Never write, guess, or accept that URL yourself.
orca automations create --name "Factory event: gitlab webhook" --on 'webhook.call where="body.object_kind in pipeline,note,merge_request"' --bot "$BOT" --agent opencode --runs-in new --results-to thread --prompt "$(cat prompts/event-gitlab-webhook.txt)"   # verified: trigger-options --bot lists webhook.call with where=/pick=; the owner still copies the URL by hand into each GitLab project's webhook settings
# Until the owner has wired that webhook, or to catch a missed or out-of-order delivery, the health sweep below
# (every 30 minutes) is the fallback: it reaches the same claims and merge requests on its own schedule, just not
# within seconds of the event.

orca automations create --name "Factory health sweep" --trigger "*/30 * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/bin/sweep.sh health" --precheck-timeout 600 --prompt "$(cat prompts/health-sweep.txt)"

orca automations create --name "Factory idea sweep" --trigger "*/30 * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/bin/sweep.sh ideas" --precheck-timeout 600 --prompt "$(cat prompts/idea-sweep.txt)"

orca automations create --name "Factory intake sweep" --trigger "*/10 * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/bin/sweep.sh intake" --precheck-timeout 600 --prompt "$(cat prompts/intake-sweep.txt)"

# Approval sweep, every minute. The live automation is created by Factory Lead after the owner agrees; the
# every-minute cadence (* * * * *) is confirmed when it is created, and the live pickup time is not factory
# verified. No repository scope is needed: a cron automation has none, and project and exclusion filtering
# lives in the precheck and in the prompt.
orca automations create --name "Factory approval sweep" --trigger "* * * * *" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/bin/sweep.sh approvals" --precheck-timeout 600 --prompt "$(cat prompts/approval-sweep.txt)"

# Weekly score summary, read-only. Cron cadence is a placeholder (Monday 09:00) to be confirmed by the owner.
orca automations create --name "Factory score summary" --trigger "0 9 * * 1" --bot "$BOT" --agent opencode --runs-in new --results-to chat --precheck "$SF/bin/sweep.sh score-summary" --precheck-timeout 600 --prompt "$(cat prompts/score-summary-sweep.txt)"
