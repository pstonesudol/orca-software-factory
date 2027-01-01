#!/bin/bash
# forge.sh: the forge layer. One cr_* ("change request") function per operation the Software Factory scripts need from a
# Git host. Every function dispatches on the repository's forge (policy field "forge", "github" or "gitlab"; default
# "github"). Sourced by bin/lib.sh for the installed runtime, and directly (with bin/forge-github.sh and bin/forge-gitlab.sh)
# by setup and precheck scripts that run before or outside a single-project context and so never source lib.sh.
#
# No function reads FACTORY_* globals: every repository is an explicit argument, a REPO identifier string:
#   github: "owner/repo" (unchanged from phase A).
#   gitlab: a full URL "https://<host>/<group[/sub...]/project>" (host defaults to gitlab.com; self-hosted and
#     gitlab.com repositories can be used side by side because the host travels with every call, never a global).
#     This is exactly the string glab's own -R/--repo flag accepts, so bin/forge-gitlab.sh never needs its own
#     alternate repository syntax; it only needs to split the host out again for the handful of calls ("glab api")
#     that take the host as a separate flag.
# The dispatch target is the shell variable FORGE, read fresh on every call, defaulting to "github" when unset so
# existing policies (no "forge" field) are unchanged.
#
# Normalised JSON shapes. Callers only ever see these field names, never a forge-specific one:
#   cr_view REPO NUMBER FIELDS   -> one object holding only the FIELDS asked for (a comma list of):
#     number, url, state (open|closed|merged), title, body, headSha, headBranch, baseBranch,
#     labels (array of string), isFork (boolean: the change request comes from another repository; on GitLab a missing
#     source project id with a readable target is treated as a fork), canPush (boolean: the forge grants the factory
#     account push access to a fork's head branch; for a same-repository change request this may be false even though
#     the factory can push, so callers only read it when isFork is true; a missing or unreadable forge value is false,
#     so it cannot push), isDraft (boolean: the change request is a draft), mergeable (clean|conflict|behind|blocked|unstable|draft|has_hooks|unknown, or the raw
#     forge-reported value lowercased for any value not in that list; only "unknown" is a signal to retry and wait),
#     diffBaseSha (GitLab only, null on GitHub: the merge request diff_refs.base_sha its diff is currently based on),
#     mergedAt, createdAt, mergeCommitSha (null until merged), files (array of {path, previousPath, additions, deletions};
#     previousPath is the source path for a renamed file, null otherwise), additions and deletions (the change's total
#     lines added and removed, non-negative integers, null when unknown; on GitHub from the pull request's own totals, on
#     GitLab summed over the per-file diffs, null when any file is unknown or changes_count is missing or ends in "+"; cr_list returns
#     null for both on GitLab, with no per-merge-request call)
#   cr_list REPO FIELDS [--head BRANCH] [--state STATE] [--limit N] -> an array of objects shaped like cr_view, same FIELDS.
#     --limit caps the total result count; on GitLab, where per_page is capped at 100, a limit above 100 is read across
#     as many 100-item pages as needed (never silently cut off at one page).
#   cr_pr_commits REPO NUMBER -> array of {sha, parents, message, committedAt}, oldest first. parents is the array of parent
#     commit shas (a commit with two or more parents is a merge from the base branch). On GitLab prints nothing and exits
#     FG_UNSUPPORTED (5): GitLab updates a branch by rebasing and leaves no merge commit to count.
#   cr_ci_runs REPO NUMBER -> array of {id, name, createdAt, startedAt, completedAt, headSha, conclusion, jobs} for the
#     workflow runs on the change request's head branch. jobs is an array of {id, name, createdAt, startedAt, completedAt,
#     conclusion}: GitHub reads each run's jobs and their own created_at and started_at and conclusion (the runner queue
#     wait is job level: a run's run_started_at is set before a runner is assigned and on a re-run still has the original
#     run's creation gap). GitLab's jobs array is always empty there (GitLab does not report when a runner started).
#     GitHub maps run_started_at to the run's startedAt; GitLab reads the merge request's own pipelines and sets startedAt
#     to null and jobs to [] (GitLab does not report when a runner started). A fork pull request's runs are queried by
#     head sha on GitHub, never by a branch name that could match the base repository's own branch.
#     Forge_gitlab_ci_runs exits FG_CI_REFUSED (6) for GitLab's documented 403 on /pipelines when CI is switched off;
#     every other failed read exits 1 so the caller must not treat it as an empty or refused metric.
#   cr_label_events REPO NUMBER LABEL -> array of {label, action, at} for the label events on that change request that
#     name LABEL, oldest first. action uses one vocabulary on both forges: "labeled" when the label is added and
#     "unlabeled" when it is removed.
#   cr_checks REPO NUMBER       -> array of {name, state, at}, state one of pass, fail, pending, other (a terminal result
#     that is neither a pass nor one of the fail-fast conclusions; treated the same as pending by the merge gate), at the
#     ISO-8601 time the run began (the zero timestamp is treated as missing, so at is null when no real one is present),
#     used by the merge gate to pick the newest started run of a check name. On GitLab
#     these are the head pipeline's jobs (merge request pipeline or branch pipeline, whichever GitLab attached as the
#     head_pipeline), matched by name against checksRe exactly like GitHub check names.
#   cr_commit_status REPO SHA CONTEXT -> one of pass, fail, pending, none: the newest state of a commit status context
#     on that exact commit sha (not a check run). none means no status was ever posted for that context on that sha.
#     Used by bin/merge.sh's optional preMergeStatus gate. GitLab has no commit status contexts and returns 1.
#   cr_commit_status_url REPO SHA CONTEXT -> the newest status's target url for that context on that exact commit sha,
#     empty when there is none. Used by bin/lib.sh's cancel_pre_merge_run to identify the run a merge started. GitLab
#     has no commit status contexts and returns 1 with the same message shape as cr_commit_status.
#   cr_commit_status_detail REPO SHA CONTEXT -> two lines: the newest state of a commit status context on that exact
#     commit sha (pass, fail, pending or none, the same values as cr_commit_status) and the newest status's target url
#     (empty when none). Used by bin/merge.sh's request step to read the state and the run url from one status response.
#     GitLab has no commit status contexts and returns 1 with the same message shape as cr_commit_status.
#   cr_run_state REPO RUN_ID -> cancelled, completed or live from the GitHub Actions workflow run: cancelled when its
#     conclusion is cancelled, completed for any other completed run, live while it has not completed. Used by
#     bin/merge.sh to tell a pending status whose run this factory cancelled from a live run. GitLab exits
#     FG_UNSUPPORTED with a clear message.
#   cr_cancel_run REPO RUN_ID -> cancels that GitHub Actions workflow run. Used by bin/lib.sh's cancel_pre_merge_run
#     on the Linux failure path. GitLab exits FG_UNSUPPORTED with a clear message.
#   cr_commit_runs REPO SHA -> array of {id,name,attempt,status,conclusion,headSha,createdAt} for all workflow runs on
#     SHA (all pages). A failed read keeps its exit code and an unparseable answer fails. GitLab exits FG_UNSUPPORTED.
#   cr_run_detail REPO RUN_ID -> one object of the same shape for that run. GitLab exits FG_UNSUPPORTED.
#   cr_run_jobs REPO RUN_ID -> array of {id,name,status,conclusion} for the run's latest attempt (all pages).
#     GitLab exits FG_UNSUPPORTED.
#   cr_job_log REPO JOB_ID -> the raw log text of that job on stdout (GitHub's escape sequence refusal is handled
#     inside forge-github.sh). GitLab exits FG_UNSUPPORTED.
#   cr_rerun_failed REPO RUN_ID -> reruns the failed jobs and their dependents of that workflow run (a write guarded by
#     FORGE_READONLY). GitLab exits FG_UNSUPPORTED.
#   cr_list_comments REPO NUMBER -> array of {id, author, authorIsBot, body, createdAt}. On GitLab these are the merge
#     request's non-system notes (GitLab's own activity notes, such as "added 1 commit", are a different concept from a
#     GitHub issue comment and are never included).
#   cr_list_reviews REPO NUMBER -> array of {author, authorIsBot, state, commitId, submittedAt}. On GitLab returns [].
#   cr_head_pushed REPO NUMBER -> ISO-8601 timestamp when the PR's current head was pushed (GitHub repository activity;
#     callers fall back to first observation when it cannot be read). On GitLab prints nothing.
#   cr_unresolved_threads REPO NUMBER -> a plain integer (GitLab calls the equivalent "unresolved discussions")
#   cr_list_review_threads REPO NUMBER -> an array of {id, author, authorIsBot, isResolved, path, line, url, body,
#     createdAt, repliesOk, replies}, oldest first, where author, authorIsBot, path, line, url, body and createdAt come
#     from the thread's first comment; url is a link to that comment on the forge (null when the forge does not report
#     one), body is the untrusted comment text (null when absent), createdAt is ISO-8601 or null, and path
#     and line are null when the forge does not report them (an outdated or file-less thread). replies is every comment on
#     the thread after the first, each {author, authorIsBot, body}; repliesOk is false when they could not all be read
#     (a failed read, or more reply pages than were fetched), and a caller must never resolve a thread on that partial
#     data. On GitHub every reviewThreads page is read and a truncated or unparseable page fails the whole read; a
#     thread's own replies beyond the first page fetched are reported as repliesOk:false instead of a fatal error. On
#     GitLab authorIsBot (for the first comment and every reply) is read from the user's own bot field on the Users
#     API, never guessed from a username suffix, and an identity that cannot be confirmed is not a bot; GitLab's
#     discussions endpoint returns every note of a discussion already, so repliesOk is always true there.
#   cr_resolve_thread REPO NUMBER THREAD_ID -> resolves one review thread. Exit 0 on success, FG_RESOLVE_UNSUPPORTED
#     (4) when the forge or instance has no resolve route (GitLab 405 only; on GitHub every nonzero gh exit, including
#     gh's exit 4 for authentication required, is mapped to 1 so it is a real failure), any other nonzero for a real
#     failure.
#   cr_latest_reviews REPO NUMBER -> array of {login, state, at, id}, the latest submitted review per reviewer
#     (GitHub only; GitLab prints nothing and exits 0 because it has no per-reviewer review state)
#   cr_label_list REPO -> newline-separated label names
#   cr_repo_info REPO -> {defaultBranch, permission, mergePipelines, ciEnabled, latestPipelineStatus,
#     latestPipelineFailureReason} (permission: admin, maintain, write, read, none, or unknown; mergePipelines: true
#     when the project uses merged-results pipelines or merge trains, which breaks cr_checks's sha comparison on
#     GitLab, always false on GitHub; ciEnabled/latestPipelineStatus/latestPipelineFailureReason are GitLab-only,
#     always null on GitHub, read by setup/doctor.sh for its "CI is off" and "newest pipeline failed because the
#     account is not verified" warnings)
#   cr_diff REPO NUMBER -> the raw unified diff on stdout
#   cr_compare_diff REPO BASE HEAD -> the raw unified diff of BASE...HEAD on stdout (merge-base relative, the same
#     semantics as GitHub's own three-dot compare); BASE and HEAD are any refs (branch names or shas), not tied to one
#     change request. Used by bin/merge.sh to fingerprint a change request's own diff against the base branch directly.
#   cr_merge_base REPO BASE HEAD -> the merge-base commit sha of BASE and HEAD on stdout
#   cr_branch_tip REPO BRANCH -> the current head commit sha of BRANCH on stdout
#   cr_commit_checks REPO SHA -> array of {name,state,queued,at}, normalised like cr_checks, for all check runs and commit
#     statuses on SHA (all pages, newest status per status context); a failed read of either is a failed read
#   cr_commit_tree REPO SHA -> the git tree sha of the commit SHA
#   cr_base_strict REPO BRANCH -> strict, loose or unknown: whether the base branch still requires branches to be up
#     to date, read from both the rulesets endpoint and classic branch protection; strict on either wins, rules are loose
#     only for a readable array without strict, protection is loose only for a readable non-strict object or a 404 whose
#     message is "Branch not protected", and every other error including a plain 404 is unknown
#   cr_create_branch REPO BRANCH SHA -> creates refs/heads/BRANCH at SHA
#   cr_delete_branch REPO BRANCH -> deletes refs/heads/BRANCH
#   cr_merge_into REPO BRANCH HEAD_SHA MESSAGE -> prints merged, uptodate or conflict: merges HEAD_SHA into BRANCH
#   cr_compare_files REPO FROM TO -> newline-separated changed file paths between FROM and TO (merge-base relative)
#   cr_create REPO BASE HEAD TITLE BODYFILE [--draft] -> the change request URL on stdout. A draft flag asks GitHub
#     for a draft pull request; GitLab ignores it and creates a normal merge request.
#   cr_set_title_body REPO NUMBER TITLE BODYFILE -> replaces an existing change request's title and body
#   cr_mark_ready REPO NUMBER -> marks a draft change request ready for review (GitHub only; GitLab exits FG_UNSUPPORTED)
#   cr_comment REPO NUMBER --body TEXT | --body-file FILE -> posts a comment
#   cr_label_create REPO NAME COLOR DESCRIPTION / cr_label_add REPO NUMBER NAME / cr_label_remove REPO NUMBER NAME
#   cr_label_swap REPO NUMBER ADD REMOVE -> adds ADD and removes REMOVE in one forge call, so a reader of the change
#     request's labels never observes a moment where REMOVE is gone and ADD has not landed yet (or the reverse)
#   cr_update_from_base REPO NUMBER -> prints "updated" or "conflict" on stdout on exit 0; exits nonzero (retry later)
#     otherwise, for both forges
#   cr_squash_merge REPO NUMBER SUBJECT BODY EXPECTED_HEAD_SHA -> squash merges. EXPECTED_HEAD_SHA is required on both
#     forges and pins the merge to the verified commit (GitLab's merge endpoint "sha" field, GitHub's --match-head-commit),
#     so a push between the last check and the merge fails instead of merging an unverified commit.
#   cr_auth_check REPO -> exit 0 if signed in to that repository's forge and host, 1 otherwise
#   cr_whoami REPO -> the signed-in account's login on that host, on stdout (needed by bin/approval.sh; not part of the
#     set of operations named in the phase A brief, called out as a gap in that report)
#
# Approval quick actions differ per forge (GitHub has none; GitLab's "/merge" comment is a built-in quick action that merges
# on its own), so the approval command stays a policy setting (merge.approval.command) with a per-forge default, never a
# forge constant: bin/lib.sh's approval_cmd refuses a policy that sets "/merge" (or any command starting with "/") for a
# GitLab repository, and bin/forge-gitlab.sh neutralises a leading "/" in every line of every comment and description it
# posts, so quoted text can never be mistaken for a quick action either.
#
# Read only: cr_view, cr_list, cr_checks, cr_commit_status, cr_commit_status_url, cr_commit_status_detail, cr_run_state,
#   cr_commit_runs, cr_run_detail, cr_run_jobs, cr_job_log,
#   cr_diff, cr_compare_diff, cr_merge_base,
#   cr_branch_tip, cr_compare_files, cr_list_comments, cr_list_reviews, cr_head_pushed, cr_unresolved_threads,
#   cr_list_review_threads, cr_latest_reviews, cr_label_list, cr_repo_info, cr_auth_check, cr_whoami, cr_pr_commits,
#   cr_ci_runs, cr_label_events.
# Write: cr_create, cr_set_title_body, cr_mark_ready, cr_comment, cr_label_create, cr_label_add, cr_label_remove, cr_label_swap,
#   cr_update_from_base, cr_squash_merge, cr_resolve_thread, cr_create_branch, cr_delete_branch, cr_merge_into,
#   cr_cancel_run, cr_rerun_failed.
#   FORGE_READONLY=1 makes every write function print a message and return 99
#   instead of acting (bin/score-pr.sh, setup/doctor.sh and prechecks/precheck-health.sh set this).
FORGE="${FORGE:-github}"
# shellcheck disable=SC2034 # read by bin/forge-gitlab.sh and bin/resolve-threads.sh, sourced/run after this file
# cr_resolve_thread's own exit code when the forge or instance has no route to resolve a review thread (for example
# an older GitLab instance whose discussions endpoint answers 405 Method Not Allowed on the resolve call; a 404 is
# never treated as unsupported because it can equally be a deleted discussion or an access error). bin/resolve-threads.sh
# stops at once on it, leaving every remaining matched thread open, rather than reporting it as a per-thread failure.
FG_RESOLVE_UNSUPPORTED=4
# cr_pr_commits' own exit code when the forge has no equivalent read (GitLab updates a branch by rebasing and leaves no
# merge commit whose parents could be counted).
# shellcheck disable=SC2034 # read by bin/forge-gitlab.sh and caller tests, sourced/run after this file
FG_UNSUPPORTED=5
# cr_ci_runs' own exit code for GitLab's documented 403 on /pipelines when CI is switched off (the only refusal the
# merge speed report counts as missing rather than a failed read). Everything else is a real failure.
# shellcheck disable=SC2034 # read by bin/forge-gitlab.sh and bin/merge-metrics.sh, sourced/run after this file
FG_CI_REFUSED=6

# forge_check FORGE_VALUE: stop with a clear message for anything but a forge this layer implements. Called once when this
# file loads (so an installed script that never changes FORGE fails fast) and again by every cr_* call (so a script that
# loops over several repositories, each with its own forge, is checked on every call, not only the first).
forge_check() {
  case "$1" in
    github|gitlab) return 0;;
    *) echo "unknown forge: $1" >&2; exit 2;;
  esac
}
forge_check "$FORGE"

_fg_write_guard() { # OP
  [ "${FORGE_READONLY:-0}" = 1 ] || return 0
  echo "forge: blocked write ($1): this caller is read only" >&2
  return 99
}
_fg_dispatch() { # OP ARGS...
  forge_check "$FORGE"
  "forge_${FORGE}_$1" "${@:2}"
}
_fg_dispatch_w() { # OP ARGS...
  _fg_write_guard "$1" || return 99
  _fg_dispatch "$@"
}

. "$(dirname "${BASH_SOURCE[0]}")/forge-github.sh"
. "$(dirname "${BASH_SOURCE[0]}")/forge-gitlab.sh"

cr_view()                { _fg_dispatch view "$@"; }
cr_list()                { _fg_dispatch list "$@"; }
cr_checks()               { _fg_dispatch checks "$@"; }
cr_commit_status()        { _fg_dispatch commit_status "$@"; }
cr_commit_status_url()    { _fg_dispatch commit_status_url "$@"; }
cr_commit_status_detail() { _fg_dispatch commit_status_detail "$@"; }
cr_run_state()            { _fg_dispatch run_state "$@"; }
cr_commit_runs()          { _fg_dispatch commit_runs "$@"; }
cr_run_detail()           { _fg_dispatch run_detail "$@"; }
cr_run_jobs()             { _fg_dispatch run_jobs "$@"; }
cr_job_log()              { _fg_dispatch job_log "$@"; }
cr_diff()                { _fg_dispatch diff "$@"; }
cr_compare_diff()        { _fg_dispatch compare_diff "$@"; }
cr_merge_base()           { _fg_dispatch merge_base "$@"; }
cr_branch_tip()          { _fg_dispatch branch_tip "$@"; }
cr_compare_files()       { _fg_dispatch compare_files "$@"; }
cr_list_comments()       { _fg_dispatch list_comments "$@"; }
cr_list_reviews()        { _fg_dispatch list_reviews "$@"; }
cr_head_pushed()         { _fg_dispatch head_pushed "$@"; }
cr_unresolved_threads()  { _fg_dispatch unresolved_threads "$@"; }
cr_list_review_threads() { _fg_dispatch list_review_threads "$@"; }
cr_latest_reviews()       { _fg_dispatch latest_reviews "$@"; }
cr_label_list()           { _fg_dispatch label_list "$@"; }
cr_repo_info()            { _fg_dispatch repo_info "$@"; }
cr_auth_check()           { _fg_dispatch auth_check "$@"; }
cr_whoami()               { _fg_dispatch whoami "$@"; }
cr_pr_commits()           { _fg_dispatch pr_commits "$@"; }
cr_ci_runs()              { _fg_dispatch ci_runs "$@"; }
cr_label_events()         { _fg_dispatch label_events "$@"; }
cr_commit_checks()        { _fg_dispatch commit_checks "$@"; }
cr_commit_tree()          { _fg_dispatch commit_tree "$@"; }
cr_base_strict()          { _fg_dispatch base_strict "$@"; }
cr_create()               { _fg_dispatch_w create "$@"; }
cr_set_title_body()       { _fg_dispatch_w set_title_body "$@"; }
cr_mark_ready()           { _fg_dispatch_w mark_ready "$@"; }
cr_comment()              { _fg_dispatch_w comment "$@"; }
cr_label_create()        { _fg_dispatch_w label_create "$@"; }
cr_label_add()            { _fg_dispatch_w label_add "$@"; }
cr_label_remove()        { _fg_dispatch_w label_remove "$@"; }
cr_label_swap()           { _fg_dispatch_w label_swap "$@"; }
cr_update_from_base()    { _fg_dispatch_w update_from_base "$@"; }
cr_squash_merge()        { _fg_dispatch_w squash_merge "$@"; }
cr_resolve_thread()      { _fg_dispatch_w resolve_thread "$@"; }
cr_create_branch()       { _fg_dispatch_w create_branch "$@"; }
cr_delete_branch()       { _fg_dispatch_w delete_branch "$@"; }
cr_merge_into()          { _fg_dispatch_w merge_into "$@"; }
cr_cancel_run()          { _fg_dispatch_w cancel_run "$@"; }
cr_rerun_failed()        { _fg_dispatch_w rerun_failed "$@"; }
