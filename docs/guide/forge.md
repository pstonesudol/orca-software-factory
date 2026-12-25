# Guide: forge

## Forge layer

`bin/forge.sh` defines one `cr_*` ("change request") function per operation the scripts need from a Git host: view, list,
create, set title and body, comment, read comments, diff, checks, labels, unresolved review threads, latest reviews per reviewer, update from base, squash merge, default
repo info, auth check, whoami.
Every function returns normalised JSON (the shape is documented at the top of
`bin/forge.sh`), so a caller never sees a forge-specific field name.
A repository's `forge` policy field picks the
implementation: `github` (the default, so an existing policy with no `forge` field is unchanged) or `gitlab`.
Only
`bin/forge-github.sh`, `shim/gh` and `bin/nodash.sh` run `gh`; only `bin/forge-gitlab.sh`, `shim/glab` and
`bin/nodash.sh` run `glab`; everything else calls `cr_*`.
`bin/forge.sh` also defines `cr_set_title_body`, which replaces an existing change request's title and body, and `bin/pr.sh` uses it when it recovers an existing pull request after a failed create.
`bin/score-pr.sh`, `setup/doctor.sh` and
`prechecks/precheck-health.sh` set `FORGE_READONLY=1`, which makes every write function refuse and return 99, so they
can never comment, label, merge or otherwise change a pull request or merge request.

A GitLab repository's policy entry sets `host` (the hostname, defaults to `gitlab.com`) and `project` (the path under
that host, nested groups allowed: `group/sub/project`, never a full URL).
The host travels with every call, so a
`gitlab.com` repository and a self-hosted one can be used side by side, and `setup/doctor.sh` checks `glab` sign-in once
per host rather than once for the whole install; it never asks for `gh` when no repository uses GitHub, and never asks
for `glab` when none uses GitLab.
Every GitLab write (`bin/forge-gitlab.sh`) goes through `glab api ENDPOINT -X METHOD
--input FILE --hostname HOST`, never a `glab mr`/`glab label` subcommand: `glab mr create` was confirmed live to
inspect the current directory's own git remotes even with `-R` given, and refuse with "none of the git remotes
configured for this repository point to a known GitLab host" when none of them do, which is exactly the folder the
Software Factory runs its scripts from (a GitHub checkout); `glab api ... --hostname` never reads local git state at
all, so nothing in this layer depends on the caller's current directory.
The merge endpoint (`PUT
.../merge_requests/:iid/merge`) is always sent `squash: true` and the exact reviewed `sha`, with no
`merge_when_pipeline_succeeds` field at all (there is no auto-merge any more, now that this is a plain API call
instead of glab's own CLI, which defaulted it on in 1.134.0), to pin the merge to the commit that was reviewed;
on GitHub `bin/merge.sh` passes the verified head to `gh pr merge --match-head-commit`, and both forges refuse
(exit 6) when the head moves after the `preMergeStatus` gate passed.
GitLab's `/merge` note is a
built-in quick action that
merges the request on its own, so `merge.approval.command` defaults to a plain word (`factory-approve`) on a GitLab
repository instead of GitHub's default `/merge`.
The command can also be set per repository
(`repositories[name].approval.command`) or per forge (`merge.approval.commandByForge.<forge>`), checked in that
order before the policy-wide `merge.approval.command`; whichever one wins, `bin/lib.sh`'s `approval_cmd()` itself
refuses to hand a GitLab repository a command starting with `/`, falling back to `factory-approve` instead, and
`setup/validate-policy.sh` also fails a policy whose effective GitLab command would be a quick action.
Every title,
description, comment body and squash message `bin/forge-gitlab.sh` posts also has every carriage return stripped
first, then a leading space added to any line that now starts with `/`: GitLab itself deletes carriage returns
before it looks for a quick action, so without stripping them first a line such as `"\r/merge"` would not look like
a quick action to this layer's own check while still being read as one by GitLab, letting quoted text from an
untrusted source (a CI log, an issue, another comment) merge the request on its own.
The same text also has every em
and en dash rewritten to a plain hyphen, the same cleaning `bin/nodash.sh` does for `gh` and `orca`: `bin/forge-gitlab.sh`
does this itself, since its own writes are now raw `glab api` calls that `bin/nodash.sh` (run through `shim/glab`)
never sees text inside at all.
See `setup/INSTALL.md`, "GitLab repositories", for the policy block.

GitLab's own default permissions let anyone with at least the Reporter role add a label to a merge request (GitLab's
permissions documentation lists "Merge requests: Add labels" starting at Reporter, below Developer and Maintainer),
and the `merge-approved` label alone is this bot's approval signal: on GitLab, anyone with Reporter access or above
on the project can trigger a real squash merge this way, not only someone who could push code or approve a merge
request themselves.
Restrict who holds Reporter access (or above) on a project using label-based approval, or set
`merge.approval.commandByForge.gitlab` (or a per-repository `approval.command`) to a comment-based signal instead if
that is a tighter fit for the project's access model.

The GitLab side was built against the real GitLab REST API and against `glab` 1.134.0's own output, is covered by
stub tests built from that real output, and was driven end to end against a real, disposable GitLab project: a merge
request opened, commented on, labeled, rebased from its base branch (including a real conflict and its resolution),
checked through a real pipeline, reviewed, approved and squash merged through `cr_squash_merge`, with `main` and an
unrelated merge request on that project never touched; see the Status table in the README.
Two choices worth knowing: "update from
base" always rebases (`PUT .../merge_requests/:iid/rebase`), because GitLab's API has no endpoint that merges the
target branch into the source branch the way GitHub's `update-branch` does, only the rebase endpoint.
Because `rebase_in_progress` only
reads back reliably with `include_rebase_in_progress=true`, and `detailed_merge_status`'s `need_rebase` value does
not cover every merge method, "updated" is only reported once the polled source branch's diff base is independently
confirmed to equal the target branch's current head commit; a rebase call that fails, a status that cannot be read,
a wait that times out, or a base that still does not match is an API error for `bin/merge.sh` to retry, never
"updated".
Checks come from the merge request's `head_pipeline` jobs (its merge request pipeline or its branch
pipeline, whichever GitLab attached, verified against the current head sha), matched by name against `checksRe`
exactly like GitHub check names.
Both forges report every run, including duplicate names, and the merge gate counts
distinct check names: for a name with several runs it uses the newest started run (ordered by when the run began,
not when it finished), while any pending run of that name keeps
the name pending, so an older failure followed by a newer pass is a pass and an older pass with a newer pending run is
not green; a failed job is a fail even when GitLab's own `allow_failure` would let the pipeline pass, since
a required check that failed must never count as passed.
One level of child (downstream) pipelines reached through
trigger jobs also counts, read from whichever project they actually live in (a child pipeline can be in another
project) with a fallback to the older bridges route on a 404 from an older GitLab; any other failure there is a real
error, never an empty "no child pipelines".
A trigger (bridge) job itself also counts as a check, by its own name and
status, next to whatever jobs its child pipeline has: a trigger job can fail, or still be waiting, before its child
pipeline even exists, and that must never be invisible just because the jobs it eventually creates would be green.
Child pipelines are only ever expanded one level deep, never recursively into a grandchild pipeline.

A project with merged-results pipelines or merge trains turned on breaks this entirely: the pipeline GitLab attaches
to a merge request there runs against a synthetic merge commit, not the branch's own head, so `head_pipeline.sha`
never equals the merge request's `sha` and `cr_checks` always returns an empty list for it, which the merge gate
reads the same way it would read a repository with no CI at all.
`setup/doctor.sh` warns when a GitLab repository's
project has either setting on (`cr_repo_info`'s `mergePipelines` field); there is no code fix for this today, only
the warning, so turn merged-results pipelines and merge trains off for a repository this layer merges into, or treat
`requiredCheckCount`/`FACTORY_ALLOW_NO_CHECKS` accordingly.

`glab api` has no `--jq` flag in 1.134.0, unlike `gh api`, so `bin/forge-gitlab.sh` always pipes its own output into a
separate `jq`, checking that `jq`'s own exit status too (an output `jq` cannot parse is an error, never an empty
result), and never relies on `glab api --paginate`'s own json output (which concatenates one array per page with no
separator) instead of its `ndjson` output.
`_gl_get`/`_gl_get_all`, the two functions every `glab api` call goes
through, also keep `glab`'s stdout and stderr apart on a successful call (a notice `glab` itself prints to stderr,
such as an update check, is discarded rather than risking corrupting the JSON on stdout) and combine the two only to
report a failure.

Nothing here was tried on, or is shaped for, a third forge.
Bitbucket, Gitea and others would need their own
`bin/forge-<name>.sh` implementing the same `cr_*` functions.

See also `docs/role-usage-notes.md` for what each role contributed in the first real runs.
