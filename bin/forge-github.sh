#!/bin/bash
# forge-github.sh: the GitHub implementation of the cr_* functions in forge.sh. Uses exactly the gh commands and flags the
# scripts used before the forge layer existed (same subcommands, same --json fields, same graphql query), so the only
# difference a GitHub user sees is the field names in the JSON a function returns. Sourced by forge.sh; call cr_* instead
# of these forge_github_* functions directly, so a FORGE_READONLY write guard and the forge dispatch stay in one place.
# After this file, only this file, shim/gh and bin/nodash.sh (which the shim runs gh through) may run the gh command.

# ---- field mapping shared by view and list: normalised name -> gh --json field name(s), and the jq expression that reads it ----
_fg_gh_names() { case "$1" in
  number) echo number;; url) echo url;; state) echo state;; title) echo title;; body) echo body;;
  headSha) echo headRefOid;; headBranch) echo headRefName;; baseBranch) echo baseRefName;;
  labels) echo labels;; mergedAt) echo mergedAt;; createdAt) echo createdAt;; mergeCommitSha) echo mergeCommit;;
  files) echo files;; mergeable) echo "mergeStateStatus mergeable";;
  additions) echo additions;; deletions) echo deletions;;
  isFork) echo isCrossRepository;; canPush) echo maintainerCanModify;; isDraft) echo isDraft;;
  *) echo "";;
esac; }
_fg_gh_jq() { case "$1" in
  number) echo ".number";; url) echo ".url";; state) echo "(.state|ascii_downcase)";;
  title) echo ".title";; body) echo ".body";; headSha) echo ".headRefOid";; headBranch) echo ".headRefName";;
  baseBranch) echo ".baseRefName";; labels) echo "[.labels[].name]";; mergedAt) echo ".mergedAt";; createdAt) echo ".createdAt";;
  # "// empty" inside an object value is the empty generator: when mergeCommit is null (every open, unmerged PR) the whole
  # {...} object this expression sits in produces no output at all, not a null field. Use "// null" so the field is always
  # present, just null when there is no merge commit yet.
  mergeCommitSha) echo "(.mergeCommit.oid // null)";; files) echo "[.files[]? | {path,additions,deletions}]";;
  additions) echo ".additions";; deletions) echo ".deletions";;
  # mergeStateStatus/mergeable: every documented GraphQL MergeStateStatus value gets its own normalised bucket so that only
  # a genuine UNKNOWN (GitHub still computing mergeability) is reported as "unknown" (the only value merge.sh retries on).
  # The else branch is the raw value lowercased, never a generic "unknown", so an unanticipated future value still shows
  # up as itself in a "not clean: <value>" message instead of being hidden.
  mergeable) echo '(if .mergeStateStatus=="UNKNOWN" or .mergeable=="UNKNOWN" then "unknown" elif .mergeStateStatus=="DIRTY" then "conflict" elif .mergeStateStatus=="BEHIND" then "behind" elif .mergeStateStatus=="BLOCKED" then "blocked" elif .mergeStateStatus=="CLEAN" and .mergeable=="MERGEABLE" then "clean" elif .mergeStateStatus=="UNSTABLE" then "unstable" elif .mergeStateStatus=="DRAFT" then "draft" elif .mergeStateStatus=="HAS_HOOKS" then "has_hooks" else (.mergeStateStatus|ascii_downcase) end)';;
  isFork) echo '(.isCrossRepository == true)';;
  canPush) echo '(.maintainerCanModify == true)';;
  isDraft) echo '(.isDraft == true)';;
  *) echo "null";;
esac; }
# _fg_build FIELDS: sets FG_GHJSON (gh --json value) and FG_JQOBJ (the jq object-construction expression) for a comma list
# of normalised field names.
_fg_build() {
  local f n names="" obj=""
  IFS=',' read -ra parts <<< "$1"
  for f in "${parts[@]}"; do
    for n in $(_fg_gh_names "$f"); do case ",$names," in *",$n,"*) ;; *) names="${names:+$names,}$n";; esac; done
    obj="${obj:+$obj,}\"$f\":$(_fg_gh_jq "$f")"
  done
  FG_GHJSON="$names"; FG_JQOBJ="{$obj}"
}

# GitHub's GraphQL file list has no previous filename; only the REST pull files endpoint reports previous_filename for
# renames. Fetch and normalise there so callers that match paths (the overlap gate) see both the source and destination.
_fg_files() { # REPO NUM
  local out rc
  out=$(gh api "repos/$1/pulls/$2/files?per_page=100" --paginate --jq \
    '.[] | {path: .filename, previousPath: (if (.previous_filename // "") != "" and .previous_filename != .filename then .previous_filename else null end), additions, deletions}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s '.'
}

forge_github_view() { # REPO NUM FIELDS
  _fg_build "$3"
  local out rc files
  out=$(gh pr view "$2" -R "$1" --json "$FG_GHJSON" --jq "$FG_JQOBJ"); rc=$?
  [ $rc -eq 0 ] || return $rc
  case ",$3," in *",files,"*)
    files=$(_fg_files "$1" "$2") || return $?
    out=$(printf '%s\n' "$out" | jq -c --argjson f "$files" '.files=$f') || return 1
    ;;
  esac
  printf '%s\n' "$out"
}

forge_github_list() { # REPO FIELDS [--head B] [--state S] [--limit N]
  local repo=$1 fields=$2; shift 2
  local want_number=0 out rc total i n files
  case ",$fields," in *",files,"*) ;; *)
    _fg_build "$fields"
    gh pr list --repo "$repo" --json "$FG_GHJSON" --jq "[.[] | $FG_JQOBJ]" "$@"
    return;;
  esac
  case ",$fields," in *",number,"*) want_number=1;; esac
  if [ "$want_number" = 1 ]; then _fg_build "$fields"; else _fg_build "${fields},number"; fi
  out=$(gh pr list --repo "$repo" --json "$FG_GHJSON" --jq "[.[] | $FG_JQOBJ]" "$@"); rc=$?
  [ $rc -eq 0 ] || return $rc
  total=$(printf '%s\n' "$out" | jq 'length') || return 1
  i=0
  while [ "$i" -lt "$total" ]; do
    n=$(printf '%s\n' "$out" | jq -r ".[$i].number // empty") || return 1
    [[ "$n" =~ ^[0-9]+$ ]] || { echo "forge-github: pull request list entry has no number" >&2; return 1; }
    files=$(_fg_files "$repo" "$n") || return $?
    out=$(printf '%s\n' "$out" | jq -c --argjson i "$i" --argjson f "$files" '.[$i].files=$f') || return 1
    i=$((i+1))
  done
  if [ "$want_number" = 0 ]; then
    out=$(printf '%s\n' "$out" | jq -c '[.[] | del(.number)]') || return 1
  fi
  printf '%s\n' "$out"
}

forge_github_checks() { # REPO NUM -> [{name,state: pass|fail|pending|other,queued: boolean,at: ISO-8601|null}]
  # This is the merge gate (bin/merge.sh), so it uses exactly the call and the result list merge.sh used before this layer
  # existed: gh pr view --json statusCheckRollup (not "gh pr checks", which removes older duplicate check runs for the
  # same name that statusCheckRollup still lists, and buckets ACTION_REQUIRED as a failure instead of leaving it for
  # wait_ci to wait out). pass: conclusion SUCCESS. fail: the terminal results that already made wait_ci fail fast
  # (FAILURE, CANCELLED, TIMED_OUT, and ERROR from a commit status). pending: no conclusion yet (still running or
  # queued), an in progress check run whose conclusion is an empty string, or a pending commit status. other: every
  # other terminal conclusion (ACTION_REQUIRED, NEUTRAL, SKIPPED, STALE, ...), which checks_ok treats the same as
  # pending (not a pass, not a fail-fast), exactly like the old code's "loop until timeout" fallback for anything that
  # was not literally SUCCESS. A StatusContext entry (a commit status, not a check run) has no conclusion or status:
  # its result is in .state, so read the first non-null, non-empty of conclusion, status and state.
  # queued is true only when the run is waiting for a machine (status QUEUED or REQUESTED): IN_PROGRESS, WAITING,
  # PENDING, EXPECTED and a null status stay queued false, because WAITING is a deployment or environment gate and a
  # commit status's PENDING cannot be told apart from running, so neither counts as a machine wait. gh reports
  # conclusion as an empty string for an unfinished check run, so the status is read after skipping null and empty.
  # at is when the run began (startedAt, falling back to createdAt), never completedAt: ordering runs by finish time lets
  # an older run that finished late override a newer one and turn a real failure into a false green. GitHub reports the
  # zero timestamp "0001-01-01T00:00:00Z" for fields it has not set (completedAt on an unfinished check run), so the
  # zero value is treated as missing, never as a real time.
  gh pr view "$2" -R "$1" --json statusCheckRollup --jq \
    '[.statusCheckRollup[] | {name: (.name // .context // "?"), state: (([.conclusion, .status, .state] | map(select(. != null and . != "")) | .[0]) as $v |
      if $v=="SUCCESS" then "pass"
      elif ($v=="FAILURE" or $v=="CANCELLED" or $v=="TIMED_OUT" or $v=="ERROR") then "fail"
      elif ($v==null or $v=="IN_PROGRESS" or $v=="QUEUED" or $v=="PENDING" or $v=="WAITING" or $v=="REQUESTED" or $v=="EXPECTED") then "pending"
      else "other" end), queued: (([.conclusion, .status] | map(select(. != null and . != "")) | .[0]) as $v | $v=="QUEUED" or $v=="REQUESTED"), at: ([.startedAt, .createdAt] | map(select(. != null and . != "" and . != "0001-01-01T00:00:00Z")) | first // null)}]'
}

forge_github_commit_status() { # REPO SHA CONTEXT -> pass|fail|pending|none
  local raw rc out
  raw=$(gh api "repos/$1/commits/$2/status"); rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s' "$raw" | jq -r --arg c "$3" '
    ([.statuses[]? | select(.context == $c) | .state] | last) as $s |
    if $s == null then "none"
    elif $s == "success" then "pass"
    elif ($s == "failure" or $s == "error") then "fail"
    else "pending" end') || return 1
  printf '%s\n' "$out"
}

forge_github_diff() { gh pr diff "$2" -R "$1"; }

forge_github_commit_status_url() { # REPO SHA CONTEXT -> newest status target url for context, empty when none
  local raw rc out
  raw=$(gh api "repos/$1/commits/$2/status"); rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s' "$raw" | jq -r --arg c "$3" '([.statuses[]? | select(.context == $c) | .target_url] | last) // empty') || return 1
  printf '%s\n' "$out"
}

forge_github_commit_status_detail() { # REPO SHA CONTEXT -> state on line 1, target url on line 2
  local raw rc out
  raw=$(gh api "repos/$1/commits/$2/status"); rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s' "$raw" | jq -r --arg c "$3" '
    ([.statuses[]? | select(.context == $c)] | last) as $s |
    (if $s == null then "none"
     elif $s.state == "success" then "pass"
     elif ($s.state == "failure" or $s.state == "error") then "fail"
     else "pending" end),
    (($s.target_url // "") | tostring)') || return 1
  printf '%s\n' "$out"
}

forge_github_run_state() { # REPO RUN_ID -> cancelled|completed|live
  local raw rc out
  raw=$(gh api "repos/$1/actions/runs/$2"); rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s' "$raw" | jq -r '
    if (.conclusion // "") == "cancelled" then "cancelled"
    elif (.status // "") == "completed" then "completed"
    else "live" end') || return 1
  printf '%s\n' "$out"
}

forge_github_commit_runs() { # REPO SHA -> [{id,name,attempt,status,conclusion,headSha,createdAt}]
  local out rc
  out=$(gh api "repos/$1/actions/runs?head_sha=$2&per_page=100" --paginate --jq \
    '.workflow_runs[] | {id, name, attempt: .run_attempt, status, conclusion, headSha: .head_sha, createdAt: .created_at}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s '
    if type == "array" and all(.[]; type == "object" and ((.attempt | type) == "number") and .attempt > 0) then .
    else error("unreadable") end' || return 1
}

forge_github_run_detail() { # REPO RUN_ID -> {id,name,attempt,status,conclusion,headSha,createdAt}
  local raw rc out
  raw=$(gh api "repos/$1/actions/runs/$2"); rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s' "$raw" | jq -c '
    if type != "object" or (.id // null) == null then error("unreadable")
    elif ((.run_attempt | type) != "number") or (.run_attempt <= 0) then error("unreadable")
    else {id, name, attempt: .run_attempt, status, conclusion, headSha: .head_sha, createdAt: .created_at} end') || return 1
  printf '%s\n' "$out"
}

forge_github_run_jobs() { # REPO RUN_ID -> [{id,name,status,conclusion}] latest attempt, all pages
  local out rc
  out=$(gh api "repos/$1/actions/runs/$2/jobs?per_page=100" --paginate --jq \
    '.jobs[] | {id, name, status, conclusion: (.conclusion // null)}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s 'if type == "array" then . else error("unreadable") end' || return 1
}

forge_github_job_log() { # REPO JOB_ID -> raw log text on stdout
  local out rc errf err
  errf=$(mktemp "${TMPDIR:-/tmp}/forge-github-log.XXXXXX") || return 1
  out=$(gh api --allow-escape-sequences "repos/$1/actions/jobs/$2/logs" 2>"$errf"); rc=$?
  if [ $rc -ne 0 ]; then
    err=$(cat "$errf" 2>/dev/null)
    if printf '%s' "$err" | grep -Eqi 'unknown flag|flag provided but not defined|unknown shorthand flag|unrecognized flag'; then
      out=$(gh api "repos/$1/actions/jobs/$2/logs" 2>"$errf"); rc=$?
    fi
  fi
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then
    [ -n "$err" ] && printf '%s\n' "$err" >&2
    return $rc
  fi
  printf '%s' "$out"
}

forge_github_compare_diff() { # REPO BASE HEAD -> raw unified diff of BASE...HEAD, merge-base relative (three-dot compare)
  # PR 19 discussion r4941172543 asked whether this has the same permanent-vs-transient ambiguity as
  # forge_gitlab_compare_diff (bin/forge-gitlab.sh). It does not: this endpoint, requested with the diff media type,
  # returns the complete unified diff as plain text with no per-file JSON (no collapsed/too_large/compare_timeout
  # flags to distinguish a permanent forge refusal from a real failure); GitHub's own docs say only that "larger
  # diffs may time out and return a 5xx status code", the exact same transport-level failure gh already returns for
  # a real outage, so there is no extra signal here to key a distinct exit code off. Any failure stays a plain
  # nonzero exit, retried the same as today.
  gh api -H "Accept: application/vnd.github.v3.diff" "repos/$1/compare/$2...$3"
}

forge_github_merge_base() { # REPO BASE HEAD -> the merge-base commit sha of BASE and HEAD
  gh api "repos/$1/compare/$2...$3" --jq .merge_base_commit.sha
}

forge_github_branch_tip() { # REPO BRANCH -> the current head commit sha of BRANCH
  gh api "repos/$1/branches/$2" --jq .commit.sha
}

forge_github_compare_files() { # REPO FROM TO -> newline-separated changed file paths, merge-base relative (three-dot compare)
  gh api "repos/$1/compare/$2...$3" --jq '.files[].filename'
}

forge_github_list_comments() { # REPO NUM -> [{id,author,authorIsBot,body,createdAt}]
  local out rc
  out=$(gh api "repos/$1/issues/$2/comments" --paginate --jq '.[] | {id, author: .user.login, authorIsBot: (.user.type=="Bot"), body, createdAt: .created_at}')
  rc=$?
  # Do not let a failed gh call disappear into a successful, empty jq -s: a caller that only checks this function's own
  # exit code (bin/merge.sh's gh_try) must see the same failure gh saw, not an empty array with exit 0.
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s '.'
}

forge_github_list_reviews() { # REPO NUM -> [{author,authorIsBot,state,commitId,submittedAt}]
  local out rc
  out=$(gh api "repos/$1/pulls/$2/reviews" --paginate --jq '.[] | {author: .user.login, authorIsBot: (.user.type=="Bot"), state: .state, commitId: .commit_id, submittedAt: .submitted_at}')
  rc=$?
  # Same guard as forge_github_list_comments: a failed gh call must keep its own exit code, never turn into an empty array.
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s '.'
}

forge_github_head_pushed() { # REPO NUM -> ISO-8601 time GitHub received the push of the PR's current head
  local view rc sha out
  view=$(cr_view "$1" "$2" headSha); rc=$?
  [ $rc -eq 0 ] || return $rc
  sha=$(printf '%s' "$view" | jq -r '.headSha // empty')
  [[ "$sha" =~ ^[0-9a-f]+$ ]] || return 1
  # The repository activity feed records when GitHub actually received the push (push, force_push or branch_creation).
  # The commit's own committer date is not a push time: a commit created offline or long before it is pushed would already
  # be older than the whole review window. If no matching activity is readable, fail so the caller uses first observation.
  out=$(gh api "repos/$1/activity?per_page=100" --paginate --jq \
    ".[] | select((.activity_type==\"push\" or .activity_type==\"force_push\" or .activity_type==\"branch_creation\") and .after==\"$sha\") | .timestamp") || return $?
  out=$(printf '%s\n' "$out" | sed '/^$/d' | sort | tail -n1)
  [ -n "$out" ] || { echo "no push activity found for head $sha" >&2; return 1; }
  printf '%s\n' "$out"
}

forge_github_unresolved_threads() { # REPO NUM -> integer
  local repo=$1 num=$2
  gh api graphql -f query='query{repository(owner:"'${repo%%/*}'",name:"'${repo##*/}'"){pullRequest(number:'$num'){reviewThreads(first:100){nodes{isResolved}}}}}' \
    --jq '[.data.repository.pullRequest.reviewThreads.nodes[]|select(.isResolved|not)]|length'
}

forge_github_list_review_threads() { # REPO NUM -> [{id,author,authorIsBot,isResolved,path,line,repliesOk,replies}], oldest first
  local owner=${1%%/*} name=${1##*/} num=$2
  local owner_json name_json query_base query after_clause out rc page after="" after_json endcursor hasnext accfile pagefile
  [[ "$num" =~ ^[0-9]{1,18}$ ]] || { echo "forge-github: invalid pull request number for the review threads of $1" >&2; return 1; }
  owner_json=$(printf '%s' "$owner" | jq -Rs .) || return 1
  name_json=$(printf '%s' "$name" | jq -Rs .) || return 1
  # Build the query once from JSON-escaped values and add only the optional after argument, so the two pages
  # cannot drift apart in their selected fields and no repository text can break out of a GraphQL string.
  query_base='query{repository(owner:'"$owner_json"',name:'"$name_json"'){pullRequest(number:'"$num"'){reviewThreads(first:100'
  # Review text (comment bodies) can be large; each page is combined into the running total through a temp file and
  # jq's --slurpfile, never as a command-line argument (a single argument that large risks "argument list too long"
  # on exec, most forcefully on Linux). Both files are removed when this function returns, on any exit path.
  accfile=$(mktemp "${TMPDIR:-/tmp}/forge-github-threads.XXXXXX") || { echo "forge-github: could not create a temporary file for the review threads of pull request $num" >&2; return 1; }
  pagefile=$(mktemp "${TMPDIR:-/tmp}/forge-github-threads.XXXXXX") || { rm -f "$accfile"; echo "forge-github: could not create a temporary file for the review threads of pull request $num" >&2; return 1; }
  trap 'rm -f "${accfile:-}" "${pagefile:-}"' RETURN
  printf '[]' > "$accfile"
  while :; do
    after_clause=""
    if [ -n "$after" ]; then
      after_json=$(printf '%s' "$after" | jq -Rs .) || return 1
      after_clause=',after:'"$after_json"
    fi
    query="${query_base}${after_clause}){pageInfo{hasNextPage endCursor} nodes{id isResolved path line originalLine comments(first:100){pageInfo{hasNextPage} nodes{url body createdAt author{login __typename}}}}}}}}"
    out=$(gh api graphql -f query="$query" --jq '.data.repository.pullRequest.reviewThreads'); rc=$?
    [ $rc -eq 0 ] || return $rc
    printf '%s' "$out" | jq -e '(.nodes|type)=="array"' >/dev/null 2>&1 || { echo "forge-github: could not parse the review threads of pull request $num" >&2; return 1; }
    # comments(first:100) reads every reply on the overwhelming majority of threads in the thread list's own page; a
    # thread with more than 100 comments (first one plus replies) is read as repliesOk:false instead of spending
    # further per-thread queries chasing an edge case this thin client has never hit in practice.
    page=$(printf '%s' "$out" | jq -c '[.nodes[] | {
      id,
      author: (.comments.nodes[0].author.login // null),
      url: (.comments.nodes[0].url // null),
      body: (.comments.nodes[0].body // null),
      createdAt: (.comments.nodes[0].createdAt // null),
      authorIsBot: ((.comments.nodes[0].author.__typename=="Bot") or ((.comments.nodes[0].author.login // "")|test("\\[bot\\]$"))),
      isResolved,
      path,
      line: (.line // .originalLine),
      repliesOk: (.comments.pageInfo.hasNextPage|not),
      replies: [.comments.nodes[1:][] | {
        author: (.author.login // null),
        authorIsBot: ((.author.__typename=="Bot") or ((.author.login // "")|test("\\[bot\\]$"))),
        body: (.body // "")
      }]
    }]') || { echo "forge-github: could not parse the review threads of pull request $num" >&2; return 1; }
    printf '%s' "$page" > "$pagefile" || { echo "forge-github: could not write the review threads of pull request $num" >&2; return 1; }
    jq -c -n --slurpfile a "$accfile" --slurpfile p "$pagefile" '$a[0] + $p[0]' > "$accfile.next" && mv "$accfile.next" "$accfile" || { echo "forge-github: could not combine the review threads of pull request $num" >&2; return 1; }
    hasnext=$(printf '%s' "$out" | jq -r '.pageInfo.hasNextPage // false') || return 1
    [ "$hasnext" = true ] || break
    endcursor=$(printf '%s' "$out" | jq -r '.pageInfo.endCursor // empty') || return 1
    [ -n "$endcursor" ] || { echo "forge-github: pull request $num has more review threads but no endCursor; refusing a truncated thread list" >&2; return 1; }
    [ "$endcursor" != "$after" ] || { echo "forge-github: pull request $num review thread cursor did not advance; refusing a truncated thread list" >&2; return 1; }
    after=$endcursor
  done
  cat "$accfile"
}

forge_github_resolve_thread() { # REPO NUM THREAD_ID
  local out rc
  out=$(gh api graphql -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}' -f id="$3"); rc=$?
  if [ $rc -ne 0 ]; then
    echo "forge-github: could not resolve review thread $3: $out" >&2
    return 1
  fi
  [ "$(printf '%s' "$out" | jq -r '.data.resolveReviewThread.thread.isResolved // false')" = true ] || { echo "forge-github: resolving review thread $3 did not confirm isResolved" >&2; return 1; }
}

forge_github_latest_reviews() { # REPO NUM -> [{login,state,at,id}], the latest submitted review per reviewer, oldest reviewer first
  local out rc
  # Stream one object per submitted review so --paginate emits every page's reviews, then slurp and reduce once with
  # jq -s below: a group_by/last inside the --jq filter would only run per page, letting an older CHANGES_REQUESTED
  # on an earlier page survive a later APPROVED on another page.
  out=$(gh api "repos/$1/pulls/$2/reviews" --paginate --jq '.[] | select(.submitted_at != null) | {id: (.id // null), login: .user.login, state: .state, at: .submitted_at}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  # Only decision states replace an earlier decision; COMMENTED and any other non-decision state does not withdraw a
  # standing CHANGES_REQUESTED on GitHub, so exclude them before picking each reviewer's latest decision.
  printf '%s\n' "$out" | jq -s 'map(select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")) | sort_by(.at) | group_by(.login) | map(last | {login, state, at, id})'
}

forge_github_label_list() { gh label list -R "$1" --limit 200 --json name --jq '.[].name'; }

forge_github_repo_info() { # REPO -> {defaultBranch, permission, mergePipelines, ciEnabled, latestPipelineStatus, latestPipelineFailureReason}
  # mergePipelines is always false here: GitHub's checks are matched by name against the latest commit's own status
  # checks (forge_github_checks), never by comparing a pipeline's own sha to the head sha the way GitLab's head_pipeline
  # does, so GitLab's "the pipeline's commit is a synthetic merge commit, not the branch head" failure mode does not
  # apply to this forge. ciEnabled/latestPipelineStatus/latestPipelineFailureReason are always null: setup/doctor.sh's
  # "CI switched off" and "newest pipeline failed because the account is not verified" warnings are GitLab-specific
  # (that exact failure shape, a pipeline ended with zero jobs, is how GitLab signals it); GitHub behaviour here is
  # unchanged.
  gh repo view "$1" --json defaultBranchRef,viewerPermission --jq '{defaultBranch: .defaultBranchRef.name, permission: (.viewerPermission|ascii_downcase), mergePipelines: false, ciEnabled: null, latestPipelineStatus: null, latestPipelineFailureReason: null}'
}

forge_github_auth_check() { gh auth status >/dev/null 2>&1; }
forge_github_whoami() { gh api user --jq .login; }

forge_github_pr_commits() { # REPO NUM -> [{sha,parents,message,committedAt}]
  local out rc
  # The pull commits endpoint is the only one that reports each commit's parents; --paginate --jq emits one object per
  # line across every page, which jq -s reassembles into one array after gh's own exit code has been checked.
  out=$(gh api "repos/$1/pulls/$2/commits" --paginate --jq \
    '.[] | {sha, parents: [.parents[].sha], message: .commit.message, committedAt: (.commit.committer.date // .commit.author.date // null)}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s '.'
}

forge_github_ci_runs() { # REPO NUM -> [{id,name,createdAt,startedAt,completedAt,headSha,conclusion,jobs:[{id,name,createdAt,startedAt,completedAt,conclusion}]}]
  local repo=$1 num=$2 view rc branch sha isfork query runid jobs out n i
  view=$(cr_view "$repo" "$num" "headBranch,headSha,isFork"); rc=$?
  [ $rc -eq 0 ] || return $rc
  branch=$(printf '%s\n' "$view" | jq -r '.headBranch // empty'); rc=$?
  [ $rc -eq 0 ] || return $rc
  [ -n "$branch" ] || { echo "forge-github: pull request $num has no head branch" >&2; return 1; }
  sha=$(printf '%s\n' "$view" | jq -r '.headSha // empty'); rc=$?
  [ $rc -eq 0 ] || return $rc
  isfork=$(printf '%s\n' "$view" | jq -r '.isFork // false'); rc=$?
  [ $rc -eq 0 ] || return $rc
  # A fork pull request's head branch lives in the fork, not this repository: querying this repository by a branch name
  # like "main" would return the base repository's own runs. Use the pull request's head sha for a fork instead, and
  # keep only runs on that sha. URL-encode a branch name so a slash or other reserved character cannot change the query.
  if [ "$isfork" = true ]; then
    [ -n "$sha" ] || { echo "forge-github: pull request $num has no head sha" >&2; return 1; }
    query="head_sha=$sha&per_page=100"
  else
    query="branch=$(printf '%s' "$branch" | jq -Rsr @uri)&per_page=100"
  fi
  out=$(gh api "repos/$repo/actions/runs?$query" --paginate --jq \
    '.workflow_runs[] | {id, name, createdAt: .created_at, startedAt: .run_started_at, completedAt: (.completed_at // .updated_at // null), headSha: .head_sha, conclusion: .conclusion}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  out=$(printf '%s\n' "$out" | jq -s '.') || return 1
  if [ "$isfork" = true ]; then
    out=$(printf '%s' "$out" | jq -c --arg sha "$sha" '[.[] | select(.headSha == $sha)]') || return 1
  fi
  n=$(printf '%s' "$out" | jq 'length') || return 1
  # Runner queue wait comes from each job's own started_at minus created_at: a run's run_started_at is recorded when
  # the run begins, before a runner is assigned, and on a re-run it still carries the original run's creation gap.
  i=0
  while [ "$i" -lt "$n" ]; do
    runid=$(printf '%s' "$out" | jq -r ".[$i].id // empty") || return 1
    [ -n "$runid" ] || { echo "forge-github: a workflow run of pull request $num has no id" >&2; return 1; }
    jobs=$(gh api "repos/$repo/actions/runs/$runid/jobs?per_page=100" --paginate --jq \
      '.jobs[] | {id, name, createdAt: .created_at, startedAt: (.started_at // null), completedAt: (.completed_at // null), conclusion: (.conclusion // null)}')
    rc=$?
    [ $rc -eq 0 ] || return $rc
    jobs=$(printf '%s\n' "$jobs" | jq -s '.') || return 1
    out=$(printf '%s' "$out" | jq -c --argjson i "$i" --argjson j "$jobs" '.[$i].jobs=$j') || return 1
    i=$((i+1))
  done
  printf '%s\n' "$out"
}

forge_github_label_events() { # REPO NUM LABEL -> [{label,action,at}]
  local out rc
  # Filter the label after slurping, with --arg, so a label name can never become part of the jq program text.
  out=$(gh api "repos/$1/issues/$2/events" --paginate --jq \
    '.[] | select(.event == "labeled" or .event == "unlabeled") | {label: (.label.name // null), action: .event, at: .created_at}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s\n' "$out" | jq -s --arg label "$3" '[.[] | select(.label == $label)]'
}

# ---- writes ----
forge_github_create() { # REPO BASE HEAD TITLE BODYFILE [--draft]
  local repo=$1 base=$2 head=$3 title=$4 body=$5 flag=${6:-}
  case "$flag" in
    "") gh pr create -R "$repo" --base "$base" --head "$head" --title "$title" --body-file "$body";;
    --draft) gh pr create -R "$repo" --base "$base" --head "$head" --title "$title" --body-file "$body" --draft;;
    *) echo "forge-github: unsupported cr_create flag: $flag" >&2; return 2;;
  esac
}
forge_github_set_title_body() { gh pr edit "$2" -R "$1" --title "$3" --body-file "$4"; }
forge_github_mark_ready() { gh pr ready "$2" -R "$1"; }

forge_github_comment() { # REPO NUM FLAG VALUE
  local repo=$1 num=$2; shift 2
  gh pr comment "$num" -R "$repo" "$@"
}

forge_github_label_create() { gh label create "$2" -R "$1" --color "$3" --description "$4"; }
forge_github_label_add()    { gh pr edit "$2" -R "$1" --add-label "$3"; }
forge_github_label_remove() { gh pr edit "$2" -R "$1" --remove-label "$3"; }
forge_github_label_swap()   { gh pr edit "$2" -R "$1" --add-label "$3" --remove-label "$4"; }

forge_github_update_from_base() { # REPO NUM -> prints updated or conflict on exit 0; exits nonzero (retry later) otherwise
  local out rc errf err msg
  errf=$(mktemp "${TMPDIR:-/tmp}/forge-github-update.XXXXXX") || { echo "forge-github: could not create a temporary file for the update of $2" >&2; return 1; }
  out=$(gh pr update-branch "$2" -R "$1" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -eq 0 ]; then
    # On success read only stdout: a hint or warning on stderr containing the word conflict must not turn a successful
    # update into a false conflict.
    if printf '%s' "$out" | grep -qi conflict; then echo conflict; return 0; fi
    echo updated; return 0
  fi
  # A real conflict is reported by gh as a failed call with the API 422 text on stderr, so on failure read both streams.
  if printf '%s\n%s' "$out" "$err" | grep -qi conflict; then echo conflict; return 0; fi
  msg=$out
  if [ -n "$err" ]; then msg="${msg:+$msg; }$err"; fi
  echo "forge-github: update of $2 from the base branch failed: $msg" >&2
  return 1
}

# EXPECTED_HEAD_SHA is required, not optional: it is the exact commit bin/merge.sh already verified clean, reviewed and
# preMergeStatus-gated, never read fresh here, and gh's own --match-head-commit refuses the merge if the head has moved
# since. Keep gh's exit code: piping straight into tail would report tail's own 0 and hide a refused merge from bin/merge.sh.
forge_github_squash_merge() { # REPO NUM SUBJECT BODY EXPECTED_HEAD_SHA
  local sha="${5:-}" out rc
  if ! [[ "$sha" =~ ^[0-9a-f]+$ ]]; then
    echo "forge-github: refusing to squash merge $2: the expected head sha is missing or not a hex sha: '$sha'" >&2
    return 2
  fi
  out=$(gh pr merge "$2" -R "$1" --squash --subject "$3" --body "$4" --match-head-commit "$sha" 2>&1); rc=$?
  if [ -n "$out" ]; then printf '%s\n' "$out" | tail -2; fi
  return $rc
}

# ---- batch merge support ----
forge_github_create_branch() { # REPO BRANCH SHA
  if [ -z "${2:-}" ]; then
    echo "forge-github: refusing to create a branch with an empty branch name" >&2
    return 2
  fi
  gh api -X POST "repos/$1/git/refs" -f ref="refs/heads/$2" -f sha="$3" >/dev/null
}

# Deleting a branch that is already gone counts as success, so a failed create or a delete whose reply was lost can
# be cleaned up without a false error. Only GitHub's explicit missing ref answers (404 or Reference does not exist)
# are treated that way; a protected or otherwise refused delete still fails.
forge_github_delete_branch() { # REPO BRANCH
  local out rc
  out=$(gh api -X DELETE "repos/$1/git/refs/heads/$2" 2>&1); rc=$?
  [ $rc -eq 0 ] && return 0
  if printf '%s' "$out" | grep -qE 'Reference does not exist|HTTP 404|Not Found'; then
    return 0
  fi
  echo "forge-github: could not delete branch $2: $out" >&2
  return $rc
}

forge_github_cancel_run() { # REPO RUN_ID
  gh api -X POST "repos/$1/actions/runs/$2/cancel" >/dev/null
}

forge_github_rerun_failed() { # REPO RUN_ID -> reruns failed jobs and their dependents
  gh api -X POST "repos/$1/actions/runs/$2/rerun-failed-jobs" >/dev/null
}

forge_github_merge_into() { # REPO BRANCH HEAD_SHA MESSAGE -> merged|uptodate|conflict
  local out rc
  out=$(gh api -X POST "repos/$1/merges" -f base="$2" -f head="$3" -f commit_message="$4" 2>&1); rc=$?
  if [ $rc -eq 0 ]; then
    if [ -n "$out" ]; then echo merged; else echo uptodate; fi
    return 0
  fi
  if printf '%s' "$out" | grep -qE 'HTTP 409|Merge conflict'; then echo conflict; return 0; fi
  echo "forge-github: could not merge $3 into $2: $out" >&2
  return 1
}

forge_github_commit_checks() { # REPO SHA -> [{name,state,queued,at}] for check runs and commit statuses combined
  local runs_raw runs_json statuses_raw statuses_json rc
  runs_raw=$(gh api "repos/$1/commits/$2/check-runs?per_page=100" --paginate --jq \
    '.check_runs[] | {name: (.name // "?"), state: (([.conclusion, .status] | map(select(. != null and . != "")) | .[0] | if . == null then "" else ascii_upcase end) as $v |
      if $v=="SUCCESS" then "pass"
      elif ($v=="FAILURE" or $v=="CANCELLED" or $v=="TIMED_OUT" or $v=="ERROR") then "fail"
      elif ($v=="" or $v=="IN_PROGRESS" or $v=="QUEUED" or $v=="PENDING" or $v=="WAITING" or $v=="REQUESTED" or $v=="EXPECTED") then "pending"
      else "other" end), queued: (([.conclusion, .status] | map(select(. != null and . != "")) | .[0] | if . == null then "" else ascii_upcase end) as $v | $v=="QUEUED" or $v=="REQUESTED"), at: ([.started_at, .created_at] | map(select(. != null and . != "" and . != "0001-01-01T00:00:00Z")) | first // null)}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  runs_json=$(printf '%s\n' "$runs_raw" | jq -s '.') || return 1
  # A commit status is a separate GitHub mechanism from a check run (cr_checks reads both through statusCheckRollup), so
  # the batch check wait must read the statuses of the same sha too. Read every page, keep the newest status per context
  # (the list endpoint is reverse chronological, but sort by time as well and break ties by that order), and normalise
  # each status like a check entry. A failed read on either endpoint fails the whole call instead of returning only the
  # other list or an empty one.
  statuses_raw=$(gh api "repos/$1/commits/$2/statuses?per_page=100" --paginate --jq \
    '.[] | {name: (.context // "?"), state: (.state // ""), at: ([.created_at, .updated_at] | map(select(. != null and . != "" and . != "0001-01-01T00:00:00Z")) | first // null)}')
  rc=$?
  [ $rc -eq 0 ] || return $rc
  statuses_json=$(printf '%s\n' "$statuses_raw" | jq -s '
    [reverse[] | {name, state: (.state|ascii_downcase), at}]
    | sort_by([.name, (.at // "")])
    | group_by(.name)
    | map(last | {name, state: (if .state=="success" then "pass"
        elif (.state=="failure" or .state=="error") then "fail"
        elif .state=="pending" then "pending"
        else "other" end), queued: false, at})') || return 1
  jq -n --argjson r "$runs_json" --argjson s "$statuses_json" '$r + $s'
}

forge_github_commit_tree() { # REPO SHA
  gh api "repos/$1/commits/$2" --jq '.commit.tree.sha'
}

forge_github_base_strict() { # REPO BRANCH -> strict|loose|unknown
  local repo=$1 branch=$2 rules_out rules_rc prot_out prot_rc rules_state prot_state
  rules_out=$(gh api "repos/$repo/rules/branches/$branch" 2>&1); rules_rc=$?
  if [ $rules_rc -eq 0 ]; then
    if printf '%s' "$rules_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
      if printf '%s' "$rules_out" | jq -e 'any(.[]; .type=="required_status_checks" and ((.parameters.strict_required_status_checks_policy // .parameters.strict // false) == true))' >/dev/null 2>&1; then
        rules_state=strict
      else
        rules_state=loose
      fi
    else
      rules_state=unknown
    fi
  else
    # The rules endpoint has no "no rules here" 404: every error, including a 404, leaves the rule unreadable.
    rules_state=unknown
  fi
  prot_out=$(gh api "repos/$repo/branches/$branch/protection" 2>&1); prot_rc=$?
  if [ $prot_rc -eq 0 ]; then
    if printf '%s' "$prot_out" | jq -e '.required_status_checks.strict == true' >/dev/null 2>&1; then
      prot_state=strict
    elif printf '%s' "$prot_out" | jq -e 'type=="object"' >/dev/null 2>&1; then
      prot_state=loose
    else
      prot_state=unknown
    fi
  elif printf '%s' "$prot_out" | grep -q 'Branch not protected' && printf '%s' "$prot_out" | grep -q '404'; then
    # Classic protection is loose only for GitHub's explicit "Branch not protected" 404. A plain 404 "Not Found"
    # can also mean the token cannot read protection (for example a write-only account on a strict branch), so it
    # stays unknown and keeps batching off.
    prot_state=loose
  else
    prot_state=unknown
  fi
  if [ "$rules_state" = strict ] || [ "$prot_state" = strict ]; then
    echo strict
  elif [ "$rules_state" = unknown ] || [ "$prot_state" = unknown ]; then
    echo unknown
  else
    echo loose
  fi
}
