#!/bin/bash
# status.sh --json [--sf DIR]
# Read-only status output for the factory's own files, following docs/STATUS-JSON.md.
# Reads only intake-policy.json, snapshot/manifest.json, claim state.json files and the tail of
# logs/factory.jsonl. It never creates a directory or file and never calls gh, glab, orca or git.
# --remote is refused in this implementation so a local-only answer is never mistaken for a remote one.
set -uo pipefail

SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
JSON=0

usage() { echo "usage: status.sh --json [--sf DIR]"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1; shift;;
    --remote) echo "status.sh: --remote is not implemented yet" >&2; exit 2;;
    --sf)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      SF="$2"; shift 2;;
    --sf=*)
      SF="${1#--sf=}"
      [ -n "$SF" ] || { usage >&2; exit 2; }
      shift;;
    -h|--help)
      usage
      echo "Prints version 1 status JSON from the factory's own files without changing anything."
      exit 0;;
    *) usage >&2; exit 2;;
  esac
done

[ "$JSON" = 1 ] || { usage >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "status.sh: jq is not installed" >&2; exit 1; }

NOW=$(date -u +%FT%TZ)
NOW_EPOCH=$(date -u +%s)
POLICY_FILE="$SF/intake-policy.json"
MANIFEST_FILE="$SF/snapshot/manifest.json"
LOG_FILE="$SF/logs/factory.jsonl"

policy_json="null"
if [ -f "$POLICY_FILE" ] && jq -e 'type == "object" and (.repositories | type) == "object"' "$POLICY_FILE" >/dev/null 2>&1; then
  policy_json=$(jq -c . "$POLICY_FILE" 2>/dev/null) || policy_json="null"
fi

template_commit=""
if [ -f "$MANIFEST_FILE" ]; then
  template_commit=$(jq -r 'if (.templateCommit | type) == "string" and .templateCommit != "unknown" and (.templateCommit | length) > 0 and (.templateCommit | test("^[A-Za-z0-9._-]+$")) then .templateCommit else "" end' "$MANIFEST_FILE" 2>/dev/null) || template_commit=""
fi

log_failed=0
log_tail=""
if [ -e "$LOG_FILE" ]; then
  if [ ! -f "$LOG_FILE" ] || [ ! -r "$LOG_FILE" ] || ! log_tail=$(tail -n 200 "$LOG_FILE" 2>/dev/null); then
    log_failed=1
    log_tail=""
  fi
fi

log_lines_json="[]"
if [ "$log_failed" = 0 ]; then
  if ! log_lines_json=$(printf '%s' "$log_tail" | jq -Rn '
    def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
    def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
    def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
    def MODEL_RE: "^[A-Za-z0-9][A-Za-z0-9._:-]*(/[A-Za-z0-9][A-Za-z0-9._:-]*)*$";
    def key_str: if (type == "string") and test(KEY_RE) then . else null end;
    def slug_str: if (type == "string") and length <= 64 and test(SLUG) then . else null end;
    def model_str: if (type == "string") and length <= 128 and (contains("..") | not) and (contains("/Users/") | not) and test(MODEL_RE) then . else null end;
    [inputs] | to_entries | map(
      .key as $i
      | (.value | fromjson? // empty)
      | select(type == "object")
      | select((.time | type) == "string" and (.time | test(TS)))
      | (if .event == "worker_start" then "worker_start" elif .event == "merged" then "merged" else "action" end) as $t
      | {
          time: .time,
          issue: (.issue | key_str),
          type: $t,
          stage: (.stage | slug_str),
          model: (if $t == "worker_start" then (.model | model_str) else null end),
          i: $i
        }
    )
  ' 2>/dev/null); then
    log_failed=1
    log_lines_json="[]"
  fi
fi

claims_failed=0
claims_ndjson=""
if [ "$policy_json" != "null" ]; then
  claims_root="$SF/state/claims"
  if [ -e "$claims_root" ]; then
    if [ ! -d "$claims_root" ] || [ ! -r "$claims_root" ] || [ ! -x "$claims_root" ]; then
      claims_failed=1
    else
      for d in "$claims_root"/*/; do
        [ -d "$d" ] || continue
        name=${d%/}
        name=${name##*/}
        [[ "$name" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || continue
        if [ ! -r "$d" ] || [ ! -x "$d" ]; then claims_failed=1; continue; fi
        f="$d/state.json"
        if [[ "$name" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] && [ -e "$f" ]; then continue; fi
        for kd in "$d"/*/; do
          [ -d "$kd" ] || continue
          k=${kd%/}
          k=${k##*/}
          [[ "$k" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || continue
          if [ ! -r "$kd" ] || [ ! -x "$kd" ]; then claims_failed=1; continue; fi
          f="$kd/state.json"
          [ -e "$f" ] || continue
          if [ ! -f "$f" ] || [ ! -r "$f" ]; then claims_failed=1; continue; fi
          rec=$(jq -ce --arg key "$k" --arg repo_slug "$name" --arg origin new '
            select(type == "object" and has("issue") and (.issue | type) == "string" and (.issue | length) > 0)
            | {key: $key, repo_slug: $repo_slug, origin: $origin, state: .}
          ' "$f" 2>/dev/null) || continue
          claims_ndjson="${claims_ndjson}${rec}"$'\n'
        done
      done
      for d in "$claims_root"/*/; do
        [ -d "$d" ] || continue
        name=${d%/}
        name=${name##*/}
        [[ "$name" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || continue
        has_new=0
        for nd in "$claims_root"/*/"$name"; do
          if [ -d "$nd" ]; then has_new=1; break; fi
        done
        [ "$has_new" = 0 ] || continue
        if [ ! -r "$d" ] || [ ! -x "$d" ]; then claims_failed=1; continue; fi
        f="$d/state.json"
        [ -e "$f" ] || continue
        if [ ! -f "$f" ] || [ ! -r "$f" ]; then claims_failed=1; continue; fi
        rec=$(jq -ce --arg key "$name" --arg origin old '
          select(type == "object" and has("issue") and (.issue | type) == "string" and (.issue | length) > 0)
          | {key: $key, origin: $origin, state: .}
        ' "$f" 2>/dev/null) || continue
        claims_ndjson="${claims_ndjson}${rec}"$'\n'
      done
    fi
  fi
fi
if [ "$claims_failed" = 1 ]; then
  claims_ndjson=""
fi

log_failed_json=false
[ "$log_failed" = 1 ] && log_failed_json=true
claims_failed_json=false
[ "$claims_failed" = 1 ] && claims_failed_json=true

jq -n \
  --arg now "$NOW" \
  --argjson now_epoch "$NOW_EPOCH" \
  --argjson policy "$policy_json" \
  --arg template_commit "$template_commit" \
  --slurpfile claims_in <(printf '%s' "$claims_ndjson") \
  --argjson log_lines "$log_lines_json" \
  --argjson log_failed "$log_failed_json" \
  --argjson claims_failed "$claims_failed_json" \
'
def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
def MODEL_RE: "^[A-Za-z0-9][A-Za-z0-9._:-]*(/[A-Za-z0-9][A-Za-z0-9._:-]*)*$";
def ts: if (type == "string") and test(TS) then . else null end;
def epoch_of: ts | if . == null then null else (try fromdateiso8601 catch null) end;
def int_or_null: if (type == "number") and . == floor then . else null end;
def epoch_int: if (type == "number") and . == floor and . >= 0 then . else null end;
def nonempty_str: if (type == "string") and length > 0 then . else null end;
def key_str: if (type == "string") and test(KEY_RE) then . else null end;
def slug_str: if (type == "string") and length <= 64 and test(SLUG) then . else null end;
def model_str: if (type == "string") and length <= 128 and (contains("..") | not) and (contains("/Users/") | not) and test(MODEL_RE) then . else null end;
def iso_of: if . == null then null else (try todateiso8601 catch null) end;

def repo_slug($v):
  ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
    | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
  | if (type == "string") and length > 0 and test(SLUG) then . else null end;

def repo_forge($v):
  ($v.forge // "github") | if (type == "string") and length > 0 then . else null end;

def repo_url($v; $forge):
  if $forge == "gitlab" then
    (($v.host // "gitlab.com") | if type == "string" then . else "" end) as $h
    | (($v.project // "") | if type == "string" then . else "" end) as $pr
    | if ($h | test("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$")) and ($pr | test("^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$"))
      then "https://" + $h + "/" + $pr else null end
  elif $forge == "github" then
    (($v.github // "") | if type == "string" then . else "" end) as $g
    | if $g | test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$") then "https://github.com/" + $g else null end
  else null end;

def approval_cmd($approval; $v; $forge):
  (if $forge == "gitlab" then "factory-approve" else "/merge" end) as $d
  | (if ($v.approval | type) == "object" then ($v.approval.command | if type == "string" then . else "" end) else "" end) as $c1
  | (if ($approval.commandByForge | type) == "object" and ($forge != null) then ($approval.commandByForge[$forge] | if type == "string" then . else "" end) else "" end) as $c2
  | (if ($approval | has("command")) and ($approval.command != null) then ($approval.command | if type == "string" then . else $d end) else $d end) as $c3
  | (if $c1 != "" then $c1 elif $c2 != "" then $c2 else $c3 end) as $cmd
  | if $forge == "gitlab" then (if ($cmd | startswith("/")) then $d else $cmd end) else $cmd end;

def worker_role($stage; $route):
  if $stage == "review" and $route == "bot" then null
  elif $stage == "claimed" or $stage == "triage" then "triage"
  elif $stage == "architect" or $stage == "idea-design" then "architect"
  elif $stage == "spec" or $stage == "idea-criteria" then "spec-validator"
  elif $stage == "dev" then "developer"
  elif $stage == "qa" then "qa-validator"
  elif $stage == "review" then "code-reviewer"
  elif $stage == "fix" or $stage == "pr-maintenance" then "pr-maintenance"
  else null end;

def log_model($lines; $issue):
  [$lines[] | select(.type == "worker_start" and .issue == $issue and .model != null)]
  | if length > 0 then (sort_by([.time, .i]) | last | .model) else null end;

def policy_model($models; $idea_models; $stage; $role):
  if $stage == "idea-design" then ($idea_models.design | if type == "array" then .[0] else null end | model_str)
  elif $stage == "idea-criteria" then ($idea_models.criteria | if type == "array" then .[0] else null end | model_str)
  elif $role == null then null
  else ($models[$role] | if type == "array" then .[0] else null end | model_str) end;

def find_repo_new($repos; $rec):
  (($repos // []) | map(select(.slug != null and .slug == ($rec.repo_slug // null))) | .[0])
  // (($repos // []) | map(select(.name == ($rec.repo_name // null))) | .[0]);

def find_repo_old($repos; $first_project; $s):
  ($s.repo | nonempty_str) as $rp
  | if $rp != null then
      (($repos // []) | map(select(if .forge == "gitlab" then ._gitlab_url == $rp else ._github == $rp end)) | .[0])
    else
      (($repos // []) | map(select($first_project != null and .name == $first_project)) | .[0])
    end;

def by_time_desc: sort_by(.lastProgressAt // "") | reverse;

def claim_out:
  {issue, title, issueUrl, kind, repository, stage, status, statusReason, needsOwner,
   ownerAction, attempts, skipped, startedAt, stageStartedAt, lastProgressAt, waitingSince,
   timeoutAt, blockedBy, review, pr, worker, workspace};

($policy != null) as $pok
| ($policy // {}) as $p
| ($p.limits | if type == "object" then . else {} end) as $l
| ($p.merge | if type == "object" then . else {} end) as $merge
| ($merge.approval | if type == "object" then . else {} end) as $approval
| ($p.models | if type == "object" then . else {} end) as $models
| ($p.ideas | if type == "object" then (.models | if type == "object" then . else {} end) else {} end) as $idea_models
| ($p.stageRouting | if type == "object" then . else {} end) as $routing
| (($p.linear | if type == "object" then . else {} end) | .projects) as $projects_raw
| (if ($projects_raw | type) == "array" then ($projects_raw[0] // null) else null end) as $first_project
| ($l.maxConcurrentImplementations | int_or_null) as $slots
| ($l.maxHeldClaims | int_or_null) as $maxheld
| (if ($l | has("stageTimeoutMinutes")) then ($l.stageTimeoutMinutes | int_or_null) else 45 end) as $stage_timeout
| (if ($l | has("ciWaitMaxMinutes")) then ($l.ciWaitMaxMinutes | int_or_null) else 60 end) as $ci_max
| (if ($l | has("maxRemediationAttempts")) then ($l.maxRemediationAttempts | int_or_null) else 3 end) as $max_attempts
| (($routing.botReplyTimeoutMinutes // 10) as $t
   | if ($t | type) == "number" and $t == ($t | floor) and $t >= 3 and $t <= 30 then $t else 10 end) as $bot_timeout
| (($approval.approvedLabel // "merge-approved") | if type == "string" and length > 0 then . else "merge-approved" end) as $approval_label
| (if $pok then
    [ $p.repositories | to_entries[] |
      (.key) as $name
      | (.value | if type == "object" then . else {} end) as $v
      | repo_forge($v) as $forge
      | (($merge.allowBotMerge == true) and ((($v | has("allowBotMerge")) | not) or ($v.allowBotMerge == true))) as $allowed
      | {
          name: (if ($name | type) == "string" then $name else "" end),
          slug: repo_slug($v),
          forge: $forge,
          url: repo_url($v; $forge),
          mergeMode: (if $allowed
            then (($v.mergeMode // $merge.mode // "auto") | if type == "string" and length > 0 then . else null end)
            else "never" end),
          _github: (($v.github // null) | if type == "string" and length > 0 then . else null end),
          _gitlab_url: repo_url($v; "gitlab"),
          _label: $approval_label,
          _cmd: approval_cmd($approval; $v; $forge)
        }
    ]
  else null end) as $repos
| (reduce $claims_in[] as $rec ({seen: {}, list: []};
    if .seen[$rec.key] then .
    else .seen[$rec.key] = true | .list += [$rec]
    end
  )) as $deduped
| ($deduped.list | map(
    . as $rec
    | ($rec.state // {}) as $s
    | $rec.key as $key
    | (if $rec.origin == "new" then find_repo_new($repos; $rec)
       else find_repo_old($repos; $first_project; $s) end) as $repo
    | ($repo // {}) as $r
    | ($s.stage | slug_str) as $stage
    | (if $s.reviewRoute == "bot" or $s.reviewRoute == "worker-fallback" then $s.reviewRoute else null end) as $route
    | (if ($s.skipped | type) == "array" and ($s.skipped | all(.[]; type == "string"))
       then [$s.skipped[] | slug_str | select(. != null)] else null end) as $skipped
    | ($s.startedAt | ts) as $started
    | ($s.stageStartedAt | ts) as $stage_started
    | ([$s.heartbeatAt, $s.stageStartedAt, $s.updatedAt, $s.startedAt] | map(ts) | map(select(. != null))) as $ts_list
    | (if ($ts_list | length) > 0 then ($ts_list | sort | last) else null end) as $lp
    | ($s.reviewWaitUntil | epoch_int) as $rw
    | ($rw | iso_of) as $rw_iso
    | ($rw != null and $rw > $now_epoch) as $rw_active
    | (($s.botReplyAt | nonempty_str) != null) as $has_bot_reply
    | ($s.botSentAt | ts) as $bot_sent
    | ($stage == "review" and $route == "bot" and ($has_bot_reply | not)) as $bot_wait
    | ($s.ciWaitStartedAt | ts) as $ci_start
    | (($s.overlapPr // null) != null) as $has_pr
    | (($s.overlapIssue // null) != null) as $has_issue
    | (($s.blockerIssue // null) != null) as $has_blocker
    | (($has_pr or $has_issue or $has_blocker) | not) as $no_blockers
    | ($s.onHold == true) as $on_hold
    | ($stage == "awaiting-approval" or $stage == "done" or $stage == "released" or $on_hold) as $exempt
    | (if $exempt then {kind: "none", timeout: null, start: null, limit: null}
       elif $rw_active then {kind: "review", timeout: $rw, start: null, limit: null}
       elif $bot_wait then
         ($bot_sent | epoch_of) as $bs
         | if $bs != null then {kind: "bot", timeout: ($bs + $bot_timeout * 60), start: $bs, limit: $bot_timeout}
           else {kind: "bot-unknown", timeout: null, start: null, limit: null} end
       elif $stage == "ci-wait" and $ci_start == null then
         {kind: "ci-unknown", timeout: null, start: null, limit: null}
       elif $ci_start != null then
         ($ci_start | epoch_of) as $cs
         | if $cs != null and $ci_max != null then {kind: "ci", timeout: ($cs + $ci_max * 60), start: $cs, limit: $ci_max}
           else {kind: "ci-unknown", timeout: null, start: null, limit: null} end
       elif ($lp != null and $stage_timeout != null) then
         ($lp | epoch_of) as $ls
         | if $ls != null then {kind: "stage", timeout: ($ls + $stage_timeout * 60), start: $ls, limit: $stage_timeout}
           else {kind: "none", timeout: null, start: null, limit: null} end
       else {kind: "none", timeout: null, start: null, limit: null} end) as $dl
    | ($dl.timeout) as $deadline
    | (if $dl.kind == "bot" then ($deadline != null and $now_epoch >= $deadline)
       else ($deadline != null and $now_epoch > $deadline) end) as $past
    | ($stage == "triage" or $stage == "architect" or $stage == "spec" or $stage == "dev" or
       $stage == "qa" or $stage == "fix" or $stage == "idea-design" or $stage == "idea-criteria" or
       ($stage == "review" and $route != "bot")) as $worker_stage
    | ($stage == "claimed" or $stage == "ci-wait" or $stage == "pr-maintenance" or
       $stage == "merge-queue" or $stage == "merging" or
       ($stage == "review" and $route == "bot" and $has_bot_reply)) as $nonworker_working
    | (if $stage == "done" then {status: "done", reason: "stage is done"}
       elif $stage == "released" then {status: null, reason: null}
       elif $stage == "awaiting-approval" then {status: "needs-you-approve-merge", reason: "stage is awaiting-approval"}
       elif $on_hold and $no_blockers then {status: "needs-you-decision", reason: "on hold, no overlap or blocker recorded"}
       elif $on_hold then {status: "waiting-other-work", reason: "on hold, overlap or blocker recorded"}
       elif $rw_active then {status: "waiting-reviews", reason: "review wait still running"}
       elif $bot_wait and $deadline != null and $now_epoch < $deadline
         then {status: "waiting-reviews", reason: "bot review requested, no reply yet"}
       elif ($stage == "merge-queue" or $stage == "merging") and ($past | not)
         then {status: "merging", reason: (if $stage == "merge-queue" then "stage is merge-queue" else "stage is merging" end)}
       elif $past then {status: "stuck", reason: "past the time limit"}
       elif $worker_stage and $dl.kind != "ci" then {status: null, reason: null}
       elif $bot_wait then {status: null, reason: null}
       elif ($dl.kind == "ci" or $dl.kind == "stage") and $dl.start != null and $dl.limit != null and
            (($now_epoch - $dl.start) * 10 > $dl.limit * 60 * 7)
         then {status: "at-risk",
               reason: (if $dl.kind == "ci" then "past 70 percent of the CI wait limit"
                        else "past 70 percent of the stage time limit" end)}
       elif $nonworker_working or ($worker_stage and $dl.kind == "ci")
         then {status: "working", reason: "active claim, no earlier rule matched"}
       else {status: null, reason: null} end) as $st
    | (if $st.status == null then null else ($st.status | startswith("needs-you-")) end) as $needs_owner
    | (if $st.status == "needs-you-approve-merge" then
         (if $r.mergeMode == "never" then "merge the pull request by hand"
          else "add " + ($r._label // "merge-approved") + " or comment " + ($r._cmd // "/merge") end)
       elif $st.status == "needs-you-decision" then "answer the open question on the ticket"
       elif $st.status == "needs-you-gave-up" then "review the needs-human label"
       else null end) as $owner_action
    | (if $stage == "released" then ($s.releasedAt | ts)
       elif $stage == "awaiting-approval" then (($s.awaitingSince | ts) // $stage_started)
       elif ($st.status != null and ($st.status == "waiting-reviews" or $st.status == "waiting-other-work" or
             $st.status == "needs-you-decision" or $st.status == "needs-you-approve-merge"))
         then $stage_started
       else null end) as $waiting_since
    | worker_role($stage; $route) as $role
    | (log_model($log_lines; $key) // policy_model($models; $idea_models; $stage; $role)) as $model
    | ($s.prNumber | int_or_null) as $pr_number
    | {
        issue: $key,
        title: null,
        issueUrl: null,
        kind: (if $s.kind == "idea" then "idea" else "impl" end),
        repository: ($r.slug // null),
        stage: $stage,
        status: $st.status,
        statusReason: $st.reason,
        needsOwner: $needs_owner,
        ownerAction: $owner_action,
        attempts: ($s.attempts | int_or_null),
        skipped: $skipped,
        startedAt: $started,
        stageStartedAt: $stage_started,
        lastProgressAt: $lp,
        waitingSince: $waiting_since,
        timeoutAt: ($deadline | iso_of),
        blockedBy: {
          pr: ($s.overlapPr | int_or_null),
          issue: (($s.overlapIssue | key_str) // ($s.blockerIssue | key_str) // null)
        },
        review: {
          route: $route,
          verdict: (if $route == "bot" then
                      (if $s.botVerdict == "APPROVED" then "approved"
                       elif $s.botVerdict == "CHANGES_REQUESTED" then "changes-requested" else null end)
                    else null end),
          approved: (if ($s.reviewApproved | type) == "boolean" then $s.reviewApproved else null end),
          waitUntil: $rw_iso
        },
        pr: {
          number: $pr_number,
          url: (if $pr_number != null and $r.forge == "github" and ($r.url // null) != null
                then $r.url + "/pull/" + ($pr_number | tostring) else null end),
          state: null,
          checks: null
        },
        worker: {
          role: $role,
          live: null,
          model: $model
        },
        workspace: {
          name: null,
          branch: (if $s.kind == "idea" or $stage == "idea-design" or $stage == "idea-criteria" then null else ("factory/" + $key) end)
        },
        _finished: ($stage == "done" or $stage == "released"),
        _onHold: $on_hold,
        _noBlockers: $no_blockers,
        _awaitingSince: ($s.awaitingSince | ts)
      }
  )) as $all_claims
| ([$all_claims[] | select(.kind != "idea" and .stage != null and .stage != "done" and .stage != "released")]) as $impl_live
| ($impl_live | map(select(._onHold | not)) | length) as $slots_used
| ($impl_live | map(select(._onHold)) | length) as $held_count
| ([$all_claims[] | select(._finished | not)]) as $active_claims
| ([$all_claims[] | select(._finished)]) as $finished_claims
| (($active_claims + ($finished_claims | by_time_desc | .[0:50])) | by_time_desc) as $shown
| ([$all_claims[] | select(._finished | not) |
    . as $c |
    (if $c.stage == "awaiting-approval" then
       {type: "approve-merge", issue: $c.issue, title: null,
        since: ($c._awaitingSince // $c.stageStartedAt), url: null}
     else empty end),
    (if $c._onHold and $c._noBlockers then
       {type: "decision", issue: $c.issue, title: null, since: $c.stageStartedAt, url: null}
     else empty end)
  ] | group_by(.issue)
  | map(sort_by(if .type == "decision" then 0 else 1 end) | .[0])) as $queue
| ($log_lines | sort_by([.time, .i]) | reverse | .[0:20]
   | map({time: .time, issue: .issue, type: .type, stage: .stage})) as $recent_list
| (($policy == null) or $log_failed or $claims_failed) as $sf_failed
| {
    schemaVersion: 1,
    generatedAt: $now,
    factory: {
      enabled: (if $pok and ($p.enabled | type) == "boolean" then $p.enabled else null end),
      templateCommit: (if $template_commit == "" then null else $template_commit end)
    },
    limits: (if $pok then
      {
        slots: $slots,
        slotsUsed: (if $claims_failed then null else $slots_used end),
        held: (if $claims_failed then null else $held_count end),
        maxHeld: $maxheld,
        stageTimeoutMinutes: $stage_timeout,
        ciWaitMaxMinutes: $ci_max,
        maxAttempts: $max_attempts
      }
    else
      {slots: null, slotsUsed: null, held: null, maxHeld: null,
       stageTimeoutMinutes: null, ciWaitMaxMinutes: null, maxAttempts: null}
    end),
    repositories: (if $pok then ($repos | map({name: .name, slug: .slug, forge: .forge, url: .url, mergeMode: .mergeMode})) else null end),
    claims: (if $pok and ($claims_failed | not) then ($shown | map(claim_out)) else null end),
    ownerQueue: (if $pok and ($claims_failed | not) then $queue else null end),
    sweeps: null,
    recent: (if $log_failed then null else $recent_list end),
    sources: [
      {name: "factory-files",
       state: (if $sf_failed then "failed" else "ok" end),
       readAt: $now,
       message: (if $sf_failed then "factory files read failed" else null end)},
      {name: "orca", state: "not-requested", readAt: null, message: null},
      {name: "linear", state: "not-requested", readAt: null, message: "remote not requested"},
      {name: "forge", state: "not-requested", readAt: null, message: "remote not requested"}
    ]
  }
'
