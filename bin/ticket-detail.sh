#!/bin/bash
# ticket-detail.sh KEY --json [--remote] [--repo SLUG] [--sf DIR]
# Read-only detail output for one factory claim, following docs/TICKET-DETAIL-JSON.md.
# Reads the policy, one claim state.json, logs/factory.jsonl and read-only local Orca worker
# listings. With --remote it also reads the change request, checks and review threads through the
# read-only forge layer. It never writes factory files, never calls git, and removes its scratch
# directory on exit.
set -uo pipefail
if [ "${FACTORY_TICKET_DETAIL_EXTRA_PATH+set}" = "set" ]; then
  [ -z "$FACTORY_TICKET_DETAIL_EXTRA_PATH" ] || export PATH="$PATH:$FACTORY_TICKET_DETAIL_EXTRA_PATH"
else
  export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin"
fi

SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
JSON=0
REMOTE=0
KEY=""
REPO_FILTER=""

usage() { echo "usage: ticket-detail.sh KEY --json [--remote] [--repo SLUG] [--sf DIR]"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1; shift;;
    --repo)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      REPO_FILTER="$2"; shift 2;;
    --repo=*)
      REPO_FILTER="${1#--repo=}"
      [ -n "$REPO_FILTER" ] || { usage >&2; exit 2; }
      shift;;
    --sf)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      SF="$2"; shift 2;;
    --sf=*)
      SF="${1#--sf=}"
      [ -n "$SF" ] || { usage >&2; exit 2; }
      shift;;
    --remote)
      REMOTE=1; shift;;
    -h|--help)
      usage
      echo "Prints version 1 ticket detail JSON for one factory claim without changing anything."
      echo "Requires --json. Optional --repo SLUG selects one repository when a key exists in more than one."
      echo "With --remote, also reads the change request, checks and unresolved review threads from the forge."
      exit 0;;
    -*)
      usage >&2
      exit 2;;
    *)
      [ -z "$KEY" ] || { usage >&2; exit 2; }
      KEY="$1"
      shift;;
  esac
done

[ "$JSON" = 1 ] || { usage >&2; exit 2; }
[[ "$KEY" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || { usage >&2; exit 2; }
if [ -n "$REPO_FILTER" ]; then
  [[ "$REPO_FILTER" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || { usage >&2; exit 2; }
fi
command -v jq >/dev/null 2>&1 || { echo "ticket-detail.sh: jq is not installed" >&2; exit 1; }

NOW=$(date -u +%FT%TZ)
POLICY_FILE="$SF/intake-policy.json"
LOG_FILE="$SF/logs/factory.jsonl"
CLAIMS_ROOT="$SF/state/claims"
SCRIPT_DIR=$(dirname "$0")
# shellcheck disable=SC2034 # read by sourced bin/projects.sh helpers
POL="$POLICY_FILE"
# shellcheck source=bin/projects.sh
. "$SCRIPT_DIR/projects.sh" 2>/dev/null || true
checks_helper_failed=0
if [ -r "$SCRIPT_DIR/checks.sh" ]; then
  # shellcheck source=bin/checks.sh
  . "$SCRIPT_DIR/checks.sh" 2>/dev/null || checks_helper_failed=1
else
  checks_helper_failed=1
fi

REMOTE_JSON=false
[ "$REMOTE" = 1 ] && REMOTE_JSON=true
forge_load_failed=0
if [ "$REMOTE" = 1 ]; then
  export FORGE_READONLY=1
  if [ -r "$SCRIPT_DIR/forge.sh" ]; then
    . "$SCRIPT_DIR/forge.sh" 2>/dev/null || forge_load_failed=1
  else
    forge_load_failed=1
  fi
fi

emit_failure() { # CODE MESSAGE REPOSITORIES_JSON
  jq -n --arg now "$NOW" --arg code "$1" --arg msg "$2" --argjson repos "$3" '
    {schemaVersion: 1, generatedAt: $now,
     error: {code: $code, message: $msg, repositories: $repos}}
  '
  echo "$2" >&2
}

fail_unreadable() {
  local msg="factory files could not be read"
  emit_failure "factory-unreadable" "$msg" "null"
  exit 1
}

TMPBASE="${TMPDIR:-/tmp}"
TMPBASE="${TMPBASE%/}"
WORK_TMP=$(mktemp -d "$TMPBASE/ofs-ticket-detail.XXXXXX" 2>/dev/null) || WORK_TMP=""
if [ -n "$WORK_TMP" ]; then
  trap 'rm -rf "${WORK_TMP:-}"' EXIT
fi
if [ -z "$WORK_TMP" ]; then
  fail_unreadable
fi

JOB_PIDS=()
# kill_job_groups ends only a job's own process group (pgid equal to its own pid, which only a job this
# command started under set -m, such as one of the five forge reads, ever has), never a group it did not start.
kill_job_groups() {
  local i pid pgid
  for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
    pid=${JOB_PIDS[$i]}
    [ -n "$pid" ] || continue
    pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d '[:space:]')
    if [ -n "$pgid" ] && [ "$pgid" = "$pid" ]; then
      kill -TERM -- "-$pid" 2>/dev/null || true
    fi
  done
}
# A consumer that times out signals this whole process group; without this trap a hung gh or glab call
# under a forge job's own group would outlive this script. Each handler ends every job group this command
# started, removes the scratch directory and exits nonzero with the conventional 128+signal code.
on_terminating_signal() { # EXIT_CODE
  kill_job_groups
  rm -rf "${WORK_TMP:-}"
  trap - EXIT INT TERM HUP
  exit "$1"
}
trap 'on_terminating_signal 130' INT
trap 'on_terminating_signal 143' TERM
trap 'on_terminating_signal 129' HUP

if [ ! -f "$POLICY_FILE" ] || [ ! -r "$POLICY_FILE" ] || ! policy_json=$(jq -ce 'select(type == "object" and (.repositories | type) == "object")' "$POLICY_FILE" 2>/dev/null) || [ -z "$policy_json" ]; then
  fail_unreadable
fi

repos_json=$(printf '%s' "$policy_json" | jq -c '
  . as $policy
  | def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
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
  [ .repositories | to_entries[] |
    (.key) as $name
    | (.value | if type == "object" then . else {} end) as $v
    | repo_forge($v) as $forge
    | {name: $name,
       slug: repo_slug($v),
       forge: $forge,
       github: (($v.github // null) | if type == "string" and length > 0 then . else null end),
       gitlab_url: (if $forge == "gitlab" then repo_url($v; "gitlab") else null end),
       checks_re: (($v.checksRe // "") | if type == "string" then . else "" end),
       required_check_count: ($v.requiredCheckCount // $policy.merge.requiredCheckCount // 2)}
  ]
') || fail_unreadable
[ -n "$repos_json" ] || fail_unreadable

first_project=$(printf '%s' "$policy_json" | jq -r '
  ((.linear // {}) | if type == "object" then . else {} end) as $lin
  | ($lin.projects // null)
  | if type == "array" and length > 0 and (.[0] | type) == "string" then .[0] else "" end
' 2>/dev/null) || first_project=""

# Claim lookup in both layouts.
if [ -e "$SF/state" ] && { [ ! -d "$SF/state" ] || [ ! -r "$SF/state" ] || [ ! -x "$SF/state" ]; }; then
  fail_unreadable
fi
if [ -e "$CLAIMS_ROOT" ] && { [ ! -d "$CLAIMS_ROOT" ] || [ ! -r "$CLAIMS_ROOT" ] || [ ! -x "$CLAIMS_ROOT" ]; }; then
  fail_unreadable
fi

claims_ndjson=""
if [ -d "$CLAIMS_ROOT" ]; then
  shopt -s nullglob
  for d in "$CLAIMS_ROOT"/*/; do
    [ -d "$d" ] || continue
    name=${d%/}
    name=${name##*/}
    [[ "$name" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || continue
    repo_name=$(printf '%s' "$repos_json" | jq -r --arg slug "$name" '
      [ .[] | select(.slug != null and .slug == $slug) ] | .[0].name // empty
    ' 2>/dev/null) || repo_name=""
    [ -n "$repo_name" ] || continue
    if [ ! -r "$d" ] || [ ! -x "$d" ]; then
      fail_unreadable
    fi
    kd="$d$KEY"
    [ -d "$kd" ] || continue
    if [ ! -r "$kd" ] || [ ! -x "$kd" ]; then
      fail_unreadable
    fi
    f="$kd/state.json"
    [ -e "$f" ] || continue
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then
      fail_unreadable
    fi
    state_json=$(jq -ce 'select(type == "object")' "$f" 2>/dev/null) || fail_unreadable
    printf '%s\n' "$state_json" > "$WORK_TMP/state.json"
    rec=$(jq -nc --arg key "$KEY" --arg repo_key "$repo_name" --arg repo_slug "$name" --arg origin new --slurpfile state "$WORK_TMP/state.json" '
      {key: $key, repo_key: $repo_key, repo_slug: $repo_slug, origin: $origin, state: $state[0]}
    ' 2>/dev/null) || fail_unreadable
    claims_ndjson="${claims_ndjson}${rec}"$'\n'
  done

  old="$CLAIMS_ROOT/$KEY"
  if [ -e "$old" ]; then
    if [ ! -d "$old" ] || [ ! -r "$old" ] || [ ! -x "$old" ]; then
      fail_unreadable
    fi
    f="$old/state.json"
    if [ -e "$f" ]; then
      if [ ! -f "$f" ] || [ ! -r "$f" ]; then
        fail_unreadable
      fi
      state_json=$(jq -ce 'select(type == "object")' "$f" 2>/dev/null) || fail_unreadable
      repo_val=$(printf '%s' "$state_json" | jq -r 'if (.repo | type) == "string" then .repo else "" end' 2>/dev/null) || repo_val=""
      old_repo=$(printf '%s' "$repos_json" | jq -c --arg repo "$repo_val" --arg first "$first_project" '
        . as $repos
        | if ($repo | length) > 0 then
            ($repos | map(select(if .forge == "gitlab" then .gitlab_url == $repo else .github == $repo end)) | .[0] // null)
          else
            ($repos | map(select(($first | length) > 0 and .name == $first)) | .[0] // null)
          end
      ' 2>/dev/null) || old_repo="null"
      if [ -n "$old_repo" ] && [ "$old_repo" != "null" ]; then
        repo_name=$(printf '%s' "$old_repo" | jq -r '.name // empty' 2>/dev/null) || repo_name=""
        repo_slug=$(printf '%s' "$old_repo" | jq -r '.slug // empty' 2>/dev/null) || repo_slug=""
        printf '%s\n' "$state_json" > "$WORK_TMP/state.json"
        rec=$(jq -nc --arg key "$KEY" --arg repo_key "$repo_name" --arg repo_slug "$repo_slug" --arg origin old --slurpfile state "$WORK_TMP/state.json" '
          {key: $key, repo_key: $repo_key, repo_slug: $repo_slug, origin: $origin, state: $state[0]}
        ' 2>/dev/null) || fail_unreadable
        claims_ndjson="${claims_ndjson}${rec}"$'\n'
      fi
    fi
  fi
  shopt -u nullglob
fi

matches_json=$(printf '%s' "$claims_ndjson" | jq -sc --arg repo_filter "$REPO_FILTER" '
  . as $all
  | ($all | map(select(.origin == "new"))) as $new
  | ($new | map(.repo_key)) as $new_keys
  | ($new + ($all | map(select(.origin == "old" and ((.repo_key as $k | $new_keys | index($k)) == null))))) as $merged
  | (if $repo_filter != "" then ($merged | map(select(.repo_slug == $repo_filter))) else $merged end)
' 2>/dev/null) || fail_unreadable
[ -n "$matches_json" ] || matches_json="[]"

match_count=$(printf '%s' "$matches_json" | jq -r 'length' 2>/dev/null) || match_count=0
if [ "$match_count" = "0" ]; then
  msg="no factory claim for $KEY"
  emit_failure "not-found" "$msg" "null"
  exit 3
fi
if [ "$match_count" != "1" ]; then
  msg="multiple factory claims for $KEY"
  slugs=$(printf '%s' "$matches_json" | jq -c '[.[].repo_slug | select(. != null)] | unique' 2>/dev/null) || slugs="[]"
  emit_failure "ambiguous" "$msg" "$slugs"
  exit 4
fi

claim_json=$(printf '%s' "$matches_json" | jq -c '.[0].state' 2>/dev/null) || fail_unreadable
claim_repo_key=$(printf '%s' "$matches_json" | jq -r '.[0].repo_key // empty' 2>/dev/null) || claim_repo_key=""
claim_repo_slug=$(printf '%s' "$matches_json" | jq -r '.[0].repo_slug // empty' 2>/dev/null) || claim_repo_slug=""

REMOTE_TIMEOUT="${FACTORY_TICKET_DETAIL_REMOTE_TIMEOUT:-25}"
case "$REMOTE_TIMEOUT" in ''|*[!0-9]*) REMOTE_TIMEOUT=25;; esac
[ "$REMOTE_TIMEOUT" -gt 0 ] 2>/dev/null || REMOTE_TIMEOUT=25

APPROVAL_LABEL=$(printf '%s' "$policy_json" | jq -r '
  ((.merge // {}) | if type == "object" then . else {} end) as $m
  | (($m.approval // {}) | if type == "object" then . else {} end) as $a
  | (($a.approvedLabel // "merge-approved") | if type == "string" and length > 0 then . else "merge-approved" end)
' 2>/dev/null) || APPROVAL_LABEL="merge-approved"
[ -n "$APPROVAL_LABEL" ] || APPROVAL_LABEL="merge-approved"

CHECKS_RE=""
REQUIRED_COUNT=""
checks_config_ok=0
if [ "$REMOTE" = 1 ]; then
  repo_check_cfg=$(printf '%s' "$repos_json" | jq -r --arg name "$claim_repo_key" '
    ((map(select(.name == $name)) | .[0]) // null) as $r
    | if $r == null then ""
      else ((($r.checks_re // "") | if type == "string" then . else "" end) + "\t" +
            (($r.required_check_count // "") | if type == "number" then tostring elif type == "string" then . else "" end))
      end
  ' 2>/dev/null) || repo_check_cfg=""
  repo_checks_re="${repo_check_cfg%%$'\t'*}"
  if [ "$repo_check_cfg" = "$repo_checks_re" ]; then repo_required_count=""; else repo_required_count="${repo_check_cfg#*$'\t'}"; fi
  # Same precedence as bin/lib.sh's sf_load_project: FACTORY_CHECKS_RE overrides the repository regex,
  # and merge.sh requires both a non-empty checksRe and a positive whole requiredCheckCount.
  CHECKS_RE="${FACTORY_CHECKS_RE:-$repo_checks_re}"
  REQUIRED_COUNT="$repo_required_count"
  if [ -n "$CHECKS_RE" ] && [[ "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]]; then
    checks_config_ok=1
  fi
fi

remote_num=""
remote_forge=""
remote_repo_id=""
remote_target_ok=0
remote_no_pr=0
if [ "$REMOTE" = 1 ]; then
  remote_num=$(printf '%s' "$claim_json" | jq -r '.prNumber | if type == "number" and . == floor and . > 0 then . else empty end' 2>/dev/null) || remote_num=""
  if [ -z "$remote_num" ]; then
    remote_no_pr=1
  else
    remote_target=$(printf '%s' "$repos_json" | jq -r --arg name "$claim_repo_key" '
      (map(select(.name == $name)) | .[0] // null) as $r
      | if $r == null then "" else
          (($r.forge // "") + "\t" + (if $r.forge == "gitlab" then ($r.gitlab_url // "") else ($r.github // "") end))
        end
    ' 2>/dev/null) || remote_target=""
    remote_forge=${remote_target%%$'\t'*}
    if [ "$remote_target" = "$remote_forge" ]; then remote_repo_id=""; else remote_repo_id=${remote_target#*$'\t'}; fi
    case "$remote_forge" in
      github)
        [[ "$remote_repo_id" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || remote_repo_id="";;
      gitlab)
        [[ "$remote_repo_id" =~ ^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]] || remote_repo_id="";;
      *) remote_repo_id="";;
    esac
    if [[ "$remote_num" =~ ^[0-9]{1,18}$ ]] && [ -n "$remote_repo_id" ]; then
      remote_target_ok=1
    fi
  fi
fi

# Map Linear project names on log lines to policy repository keys, as repository_key does.
verified_json=$({ verified_projects 2>/dev/null || true; } | jq -sc '.' 2>/dev/null) || verified_json="[]"
[ -n "$verified_json" ] || verified_json="[]"
project_map=$(jq -cn --argjson policy "$policy_json" --argjson verified "$verified_json" '
  ($policy.linear // {}) as $lin
  | ($lin.excludedProjects // [] | if type == "array" then . else [] end) as $excl
  | ($policy.repositories | to_entries
      | map(select((.value | type) == "object")
        | .key as $k | select(($excl | index($k)) == null)
        | {key: .key, value: .key})
      | from_entries) as $pmap
  | ($verified
      | if type == "array" then . else [] end
      | map(select(type == "object"
          and (.name | type) == "string" and (.name | length) > 0
          and ((.name | test("[[:cntrl:]]")) | not)
          and (.repository | type) == "string" and (.repository | length) > 0
          and (.repository as $r | ($policy.repositories | has($r)))))
      | group_by(.name)
      | map(select(length == 1) | {key: .[0].name, value: .[0].repository})
      | from_entries) as $vmap
  | ($vmap + $pmap)
') || project_map="{}"
[ -n "$project_map" ] || project_map="{}"

# Read the whole log, not a tail.
log_unreadable=0
log_missing=0
log_empty=0
log_parsed="{}"
if [ -e "$SF/logs" ] && { [ ! -d "$SF/logs" ] || [ ! -r "$SF/logs" ] || [ ! -x "$SF/logs" ]; }; then
  log_unreadable=1
elif [ ! -e "$LOG_FILE" ]; then
  log_missing=1
elif [ ! -f "$LOG_FILE" ] || [ ! -r "$LOG_FILE" ]; then
  log_unreadable=1
else
  if [ ! -s "$LOG_FILE" ] || ! LC_ALL=C grep -q '[^[:space:]]' "$LOG_FILE" 2>/dev/null; then
    log_empty=1
  fi
  if ! log_parsed=$(jq -Rn --arg key "$KEY" --argjson pmap "$project_map" '
    def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
    [inputs] as $raws
    | [ $raws[] | {raw: ., parsed: (try fromjson catch null)} ] as $all
    | [ $all[] | .parsed | select(type == "object")
        | select((.time | type) == "string") | select(.time | test(TS)) | .time ] as $times
    | {
        bad_key: ([ $all[] | select((.parsed | type) != "object")
                    | select(.raw | test("(^|[^A-Za-z0-9_-])" + $key + "([^A-Za-z0-9_-]|$)")) ] | length > 0),
        oldest: (if ($times | length) > 0 then ($times | min) else null end),
        key_lines: [
          $all | to_entries[] | .key as $i | .value.parsed
          | select(type == "object")
          | select(.issue == $key)
          | .project as $p
          | (if ($p | type) == "string" and ($p | length) > 0
                 and (($p | test("[[:cntrl:]]")) | not)
                 and ($pmap | has($p))
             then $p else null end) as $proj
          | {
              i: $i,
              time: (if (.time | type) == "string" and (.time | test(TS)) then .time else null end),
              event: (if (.event | type) == "string" then .event else null end),
              stage: (if (.stage | type) == "string" then .stage else null end),
              model: (if (.model | type) == "string" then .model else null end),
              dispatch: (if (.dispatch | type) == "string" then .dispatch else null end),
              project: $proj,
              resolved: (if $proj != null then $pmap[$proj] else null end)
            }
        ]
      }
  ' < "$LOG_FILE" 2>/dev/null); then
    log_unreadable=1
    log_parsed="{}"
  fi
fi

printf '%s\n' "$claim_json" > "$WORK_TMP/claim.json"
printf '%s\n' "$log_parsed" > "$WORK_TMP/log.json"
prep_json=$(jq -cn --slurpfile claim "$WORK_TMP/claim.json" --slurpfile log "$WORK_TMP/log.json" --arg repo_key "$claim_repo_key" '
  def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
  def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
  def id_str: if (type == "string") and length >= 1 and length <= 64 and test("^[A-Za-z0-9_.:-]+$") then . else null end;
  def stage_str: if (type == "string") and length <= 64 and test(SLUG) then . else null end;
  def model_str: if (type == "string") and length <= 128 and (contains("..") | not) and (contains("/Users/") | not) and test("^[A-Za-z0-9][A-Za-z0-9._:-]*(/[A-Za-z0-9][A-Za-z0-9._:-]*)*$") then . else null end;
  def ts_str: if (type == "string") and test(TS) then . else null end;
  def role_of($stage):
    if $stage == "claimed" or $stage == "triage" then "triage"
    elif $stage == "architect" or $stage == "idea-design" then "architect"
    elif $stage == "spec" or $stage == "idea-criteria" then "spec-validator"
    elif $stage == "dev" then "developer"
    elif $stage == "qa" then "qa-validator"
    elif $stage == "review" then "code-reviewer"
    elif $stage == "fix" or $stage == "pr-maintenance" then "pr-maintenance"
    elif $stage == "score" then "judge"
    else null end;
  ($claim[0] // {}) as $c
  | ($log[0] // {}) as $lg
  | ($c.stage | stage_str) as $claim_stage
  | [ ($lg.key_lines // [])[]
      | select(.event == "worker_start")
      | select(.resolved == $repo_key)
      | {
          dispatchId: (.dispatch | id_str),
          stage: (.stage | stage_str),
          model: (.model | model_str),
          startedAt: (.time | ts_str),
          source: "log",
          _i: .i
        }
      | .role = role_of(.stage)
      | .running = null
    ] as $log_raw
  | ($log_raw
      | map(. + {_g: (if .dispatchId != null then .dispatchId else "~" + (._i | tostring) end)})
      | sort_by([(.startedAt // ""), ._i])
      | reduce .[] as $s ({}; .[$s._g] = $s)
      | [ .[] ]
    ) as $log_rows
  | ([ $log_rows[] | .dispatchId | select(. != null) ]) as $log_ids
  | ($c.dispatchId | if type == "string" and length > 0 then . else null end) as $current_raw
  | ([ ($c.dispatchId), ($c.stoppedDispatchId),
       (if ($c.staleDispatchIds | type) == "array" then $c.staleDispatchIds[] else empty end),
       ($c.staleDispatchId) ]
      | map(select(type == "string" and length > 0))
      | reduce .[] as $id ({seen: {}, list: []};
          if .seen[$id] then . else .seen[$id] = true | .list += [$id] end)
      | .list
    ) as $claim_raw_ids
  | ([ $claim_raw_ids[] | select(. != $current_raw) ]) as $other_raw_ids
  | (if ($c.dispatchStage | type) == "string" then ($c.dispatchStage | stage_str) else null end) as $disp_stage
  | (if $current_raw != null then ($current_raw | id_str) else null end) as $current_id
  | (if $current_id != null and (($log_ids | index($current_id)) == null) then
      [{dispatchId: $current_id, role: role_of($disp_stage), stage: $disp_stage,
        model: null, startedAt: null, running: null, source: "claim", _i: -1, _current: true}]
     else [] end) as $current_claims
  | ($other_raw_ids
      | map(. as $r | {raw: $r, id: ($r | id_str)})
      | map(. as $x | select($x.id != null and (($log_ids | index($x.id)) == null)))
      | reduce .[] as $x ({seen: {}, list: []};
          if .seen[$x.id] then . else .seen[$x.id] = true | .list += [$x.id] end)
      | .list
      | map({dispatchId: ., role: null, stage: null, model: null,
             startedAt: null, running: null, source: "claim", _i: -1, _current: false})
    ) as $other_claims
  | ($log_rows | sort_by([(.startedAt // ""), ._i]) | reverse) as $sorted_log
  | ($current_claims + $sorted_log + $other_claims) as $ordered
  | ($ordered | length) as $total
  | ($ordered[0:100]) as $shown
  | ([ $shown[] | .dispatchId | select(. != null) ]
      | reduce .[] as $id ({seen: {}, list: []};
          if .seen[$id] then . else .seen[$id] = true | .list += [$id] end)
      | .list
    ) as $lookup_ids
  | {
      sessions: ($shown | map(del(._i, ._g, ._current))),
      sessionsOmitted: ($total - ($shown | length)),
      lookup_ids: $lookup_ids,
      claim_raw_ids: $claim_raw_ids,
      log_dispatch_ids: ($log_ids | unique),
      log_session_count: ($log_rows | length),
      log_unresolved: (($lg.key_lines // []) | any(.[]; .resolved == null)),
      claim_started_at: ($c.startedAt | ts_str),
      claim_stage: $claim_stage
    }
' 2>/dev/null) || prep_json=""
[ -n "$prep_json" ] || prep_json='{"sessions":[],"sessionsOmitted":0,"lookup_ids":[],"claim_raw_ids":[],"log_dispatch_ids":[],"log_session_count":0,"log_unresolved":false,"claim_started_at":null,"claim_stage":null}'
printf '%s\n' "$prep_json" > "$WORK_TMP/prep.json"

ORCA_TIMEOUT="${FACTORY_TICKET_DETAIL_ORCA_TIMEOUT:-8}"
case "$ORCA_TIMEOUT" in ''|*[!0-9]*) ORCA_TIMEOUT=8;; esac
[ "$ORCA_TIMEOUT" -gt 0 ] 2>/dev/null || ORCA_TIMEOUT=8
MAX_WORKER_LOOKUPS="${FACTORY_TICKET_DETAIL_MAX_WORKER_LOOKUPS:-40}"
case "$MAX_WORKER_LOOKUPS" in ''|*[!0-9]*) MAX_WORKER_LOOKUPS=40;; esac

JOB_PIDS=()
JOB_IDS=()
JOB_FILES=()
JOB_STATUS=()

wait_round() { # TIMEOUT_SECONDS
  local timeout=$1 i pid alive deadline
  JOB_STATUS=()
  for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do JOB_STATUS[i]=-1; done
  deadline=$((SECONDS + timeout))
  while :; do
    alive=0
    for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
      [ "${JOB_STATUS[i]}" = "-1" ] || continue
      pid=${JOB_PIDS[$i]}
      if kill -0 "$pid" 2>/dev/null; then
        alive=1
      else
        if wait "$pid" 2>/dev/null; then JOB_STATUS[i]=0; else JOB_STATUS[i]=$?; fi
      fi
    done
    [ "$alive" = 0 ] && break
    if [ "$SECONDS" -ge "$deadline" ]; then
      for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
        [ "${JOB_STATUS[i]}" = "-1" ] || continue
        pid=${JOB_PIDS[$i]}
        # A job launched under job control (set -m) is the leader of its own process group, so its own pgid equals
        # its own pid; killing that negative pid ends the whole tree it started (the subshell and any gh/glab it ran),
        # never a process outside it. A job sharing this script's own process group (pgid != pid) still gets a plain
        # kill of just that pid, exactly as before.
        pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d '[:space:]')
        if [ -n "$pgid" ] && [ "$pgid" = "$pid" ]; then
          { kill -TERM -- "-$pid"; wait "$pid"; } 2>/dev/null || true
        else
          { kill "$pid"; wait "$pid"; } 2>/dev/null || true
        fi
        JOB_STATUS[i]=124
      done
      break
    fi
    sleep 0.05
  done
}

session_count=$(printf '%s' "$prep_json" | jq -r '.sessions | length' 2>/dev/null) || session_count=0
orca_failed=0
if [ -n "$WORK_TMP" ] && [ "$session_count" -gt 0 ]; then
  lookup_n=0
  while IFS= read -r dispatch; do
    [ -n "$dispatch" ] || continue
    [ "$lookup_n" -lt "$MAX_WORKER_LOOKUPS" ] || break
    lookup_n=$((lookup_n + 1))
    wfile="$WORK_TMP/job_w${lookup_n}.out"
    orca orchestration worker-show --dispatch "$dispatch" --json > "$wfile" 2>/dev/null &
    JOB_PIDS+=("$!")
    JOB_IDS+=("$dispatch")
    JOB_FILES+=("$wfile")
  done < <(printf '%s' "$prep_json" | jq -r '.lookup_ids[]' 2>/dev/null)
fi
if [ -z "$WORK_TMP" ] && [ "$session_count" -gt 0 ]; then
  orca_failed=1
fi
if [ "${#JOB_PIDS[@]}" -gt 0 ]; then
  wait_round "$ORCA_TIMEOUT"
fi

running_ndjson=""
for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
  val="unknown"
  if [ "${JOB_STATUS[i]}" = "124" ]; then
    orca_failed=1
  elif [ -s "${JOB_FILES[i]}" ]; then
    rawval=$(jq -r '
      def state_settled: type == "string" and (. == "succeeded" or . == "failed" or . == "stopped" or . == "abandoned");
      def stage_settled: type == "string" and (. == "settled" or . == "process_stopped" or . == "released");
      if type != "object" then "bad"
      elif .ok == true then
        (if ((.result? | type) == "object")
            and (((.result.state // null) | state_settled) or ((.result.stage // null) | stage_settled))
         then "no" else "yes" end)
      elif .ok == false and (.error | type) == "object" and .error.code == "dispatch_not_found" then "no"
      else "bad" end
    ' "${JOB_FILES[i]}" 2>/dev/null) || rawval="bad"
    case "$rawval" in
      yes|no) val="$rawval";;
      *) val="unknown"; orca_failed=1;;
    esac
  else
    orca_failed=1
  fi
  running_ndjson="${running_ndjson}$(jq -nc --arg d "${JOB_IDS[i]}" --arg r "$val" '{d: $d, running: $r}')"$'\n'
done

running_map=$(printf '%s' "$running_ndjson" | jq -sc 'map({key: .d, value: .running}) | from_entries' 2>/dev/null) || running_map="{}"
[ -n "$running_map" ] || running_map="{}"

view_ok=0
checks_ok=0
threads_ok=0
reviews_ok=0
whoami_ok=0
whoami_val=""
forge_failed=0
printf 'null\n' > "$WORK_TMP/remote_view.json"
printf 'null\n' > "$WORK_TMP/remote_checks.json"
printf 'null\n' > "$WORK_TMP/remote_threads.json"
printf 'null\n' > "$WORK_TMP/remote_reviews.json"
: > "$WORK_TMP/checks_lines.txt"
if [ "$REMOTE" = 1 ]; then
  if [ "$forge_load_failed" = 1 ]; then
    forge_failed=1
  elif [ "$remote_no_pr" = 1 ]; then
    forge_failed=0
  elif [ "$remote_target_ok" = 1 ]; then
    JOB_PIDS=()
    JOB_IDS=()
    JOB_FILES=()
    JOB_STATUS=()
    mkdir -p "$WORK_TMP/remote_tmp"
    # Job control (set -m) is on only while these five jobs are forked, so each becomes the leader of its own new
    # process group instead of sharing this script's; wait_round then ends a timed-out job's whole tree (gh or glab
    # included) by signalling that group, never any process outside it.
    set -m
    vfile="$WORK_TMP/forge_view.out"
    # Each job's temporary files live under the scratch directory, so a timed-out job can never leave a temp file behind.
    # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
    ( TMPDIR="$WORK_TMP/remote_tmp"; export TMPDIR; FORGE="$remote_forge"; cr_view "$remote_repo_id" "$remote_num" "number,url,state,isDraft,headSha,labels,files,mergeable" ) > "$vfile" 2>"$WORK_TMP/forge_view.err" &
    JOB_PIDS+=("$!"); JOB_IDS+=("view"); JOB_FILES+=("$vfile")
    cfile="$WORK_TMP/forge_checks.out"
    # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
    ( TMPDIR="$WORK_TMP/remote_tmp"; export TMPDIR; FORGE="$remote_forge"; cr_checks "$remote_repo_id" "$remote_num" ) > "$cfile" 2>"$WORK_TMP/forge_checks.err" &
    JOB_PIDS+=("$!"); JOB_IDS+=("checks"); JOB_FILES+=("$cfile")
    tfile="$WORK_TMP/forge_threads.out"
    # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
    ( TMPDIR="$WORK_TMP/remote_tmp"; export TMPDIR; FORGE="$remote_forge"; cr_list_review_threads "$remote_repo_id" "$remote_num" ) > "$tfile" 2>"$WORK_TMP/forge_threads.err" &
    JOB_PIDS+=("$!"); JOB_IDS+=("threads"); JOB_FILES+=("$tfile")
    rfile="$WORK_TMP/forge_reviews.out"
    # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
    ( TMPDIR="$WORK_TMP/remote_tmp"; export TMPDIR; FORGE="$remote_forge"; cr_latest_reviews "$remote_repo_id" "$remote_num" ) > "$rfile" 2>"$WORK_TMP/forge_reviews.err" &
    JOB_PIDS+=("$!"); JOB_IDS+=("reviews"); JOB_FILES+=("$rfile")
    wfile="$WORK_TMP/forge_whoami.out"
    # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
    ( TMPDIR="$WORK_TMP/remote_tmp"; export TMPDIR; FORGE="$remote_forge"; cr_whoami "$remote_repo_id" ) > "$wfile" 2>"$WORK_TMP/forge_whoami.err" &
    JOB_PIDS+=("$!"); JOB_IDS+=("whoami"); JOB_FILES+=("$wfile")
    set +m
    wait_round "$REMOTE_TIMEOUT"
    for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
      kind=${JOB_IDS[i]}
      file=${JOB_FILES[i]}
      status=${JOB_STATUS[i]}
      case "$kind" in
        view)
          if [ "$status" = "0" ] && [ -s "$file" ] && jq -ce '
            if type == "object"
               and ((.state | type) == "string")
               and ((.isDraft | type) == "boolean")
               and ((.files | type) == "array")
               and (all(.files[]; type == "object"))
               and ((.labels | type) == "array")
               and ((.mergeable | type) == "string")
               and ((.mergeable | length) > 0)
            then . else error("shape") end
          ' "$file" > "$WORK_TMP/remote_view.json" 2>/dev/null; then
            view_ok=1
          else
            printf 'null\n' > "$WORK_TMP/remote_view.json"
          fi
          ;;
        checks)
          if [ "$status" = "0" ] && [ -s "$file" ] && jq -ce '
            if type == "array"
               and all(.[]; (type == "object") and ((.state | type) == "string")
                              and (.state as $s | ["pass","fail","pending","other"] | index($s) != null))
            then . else error("shape") end
          ' "$file" > "$WORK_TMP/remote_checks.json" 2>/dev/null; then
            checks_ok=1
          else
            printf 'null\n' > "$WORK_TMP/remote_checks.json"
          fi
          ;;
        threads)
          if [ "$status" = "0" ] && [ -s "$file" ] && jq -ce '
            if type == "array"
               and all(.[]; (type == "object") and ((.isResolved | type) == "boolean"))
            then . else error("shape") end
          ' "$file" > "$WORK_TMP/remote_threads.json" 2>/dev/null; then
            threads_ok=1
          else
            printf 'null\n' > "$WORK_TMP/remote_threads.json"
          fi
          ;;
        reviews)
          if [ "$status" = "0" ]; then
            if [ ! -s "$file" ] || ! LC_ALL=C grep -q '[^[:space:]]' "$file" 2>/dev/null; then
              printf '[]\n' > "$WORK_TMP/remote_reviews.json"
              reviews_ok=1
            elif jq -ce '
              if type == "array"
                 and all(.[]; (type == "object") and ((.state | type) == "string")
                                and (((.login // null) == null) or ((.login | type) == "string")))
              then . else error("shape") end
            ' "$file" > "$WORK_TMP/remote_reviews.json" 2>/dev/null; then
              reviews_ok=1
            else
              printf 'null\n' > "$WORK_TMP/remote_reviews.json"
            fi
          else
            printf 'null\n' > "$WORK_TMP/remote_reviews.json"
          fi
          ;;
        whoami)
          if [ "$status" = "0" ] && [ -s "$file" ]; then
            raw_whoami=$(tr -d '\r\n' < "$file" 2>/dev/null) || raw_whoami=""
            if [[ "$raw_whoami" =~ ^[A-Za-z0-9_.-]{1,128}$ ]]; then
              whoami_val="$raw_whoami"
              whoami_ok=1
            fi
          fi
          ;;
      esac
    done
    if [ "$view_ok" != 1 ] || [ "$checks_ok" != 1 ] || [ "$threads_ok" != 1 ] || [ "$reviews_ok" != 1 ]; then
      forge_failed=1
    fi
    if [ "$reviews_ok" = 1 ]; then
      has_cr=$(jq -r 'any(.[]; .state == "CHANGES_REQUESTED")' "$WORK_TMP/remote_reviews.json" 2>/dev/null) || has_cr="false"
      if [ "$has_cr" = "true" ] && [ "$whoami_ok" != 1 ]; then
        forge_failed=1
      fi
    fi
  else
    forge_failed=1
  fi
fi
if [ "$REMOTE" = 1 ] && [ "$checks_helper_failed" = 1 ]; then
  forge_failed=1
fi

checks_green=0
checks_eval_failed=0
required_count_num=0
if [ "$checks_config_ok" = 1 ]; then required_count_num=$REQUIRED_COUNT; fi
# A failed evaluation (checks_by_name erroring on an invalid checksRe, or bin/checks.sh itself failing to load
# above) must never read as "no checks have reported": checks_eval_failed and checks_helper_failed below keep
# checksSummary null, and the final jq program gives the configuration reason or ready null instead of "none".
if [ "$checks_ok" = 1 ] && [ "$checks_config_ok" = 1 ] && [ "$checks_helper_failed" != 1 ]; then
  if checks_by_name < "$WORK_TMP/remote_checks.json" > "$WORK_TMP/checks_lines.txt" 2>/dev/null; then
    checks_lines_for_ok=$(cat "$WORK_TMP/checks_lines.txt")
    if checks_ok "$checks_lines_for_ok"; then checks_green=1; fi
  else
    checks_eval_failed=1
    : > "$WORK_TMP/checks_lines.txt"
  fi
fi

log_missing_json=false
[ "$log_missing" = 1 ] && log_missing_json=true
log_empty_json=false
[ "$log_empty" = 1 ] && log_empty_json=true
log_unreadable_json=false
[ "$log_unreadable" = 1 ] && log_unreadable_json=true
orca_failed_json=false
[ "$orca_failed" = 1 ] && orca_failed_json=true
remote_no_pr_json=false
[ "$remote_no_pr" = 1 ] && remote_no_pr_json=true
forge_failed_json=false
[ "$forge_failed" = 1 ] && forge_failed_json=true
checks_helper_failed_json=false
[ "$checks_helper_failed" = 1 ] && checks_helper_failed_json=true
checks_eval_failed_json=false
[ "$checks_eval_failed" = 1 ] && checks_eval_failed_json=true
target_num_json=0
[ -n "$remote_num" ] && target_num_json=$remote_num

if ! jq -n \
  --arg now "$NOW" \
  --arg key "$KEY" \
  --arg repo_slug "$claim_repo_slug" \
  --slurpfile claim "$WORK_TMP/claim.json" \
  --slurpfile log "$WORK_TMP/log.json" \
  --slurpfile prep "$WORK_TMP/prep.json" \
  --slurpfile rview "$WORK_TMP/remote_view.json" \
  --slurpfile rchecks "$WORK_TMP/remote_checks.json" \
  --slurpfile rthreads "$WORK_TMP/remote_threads.json" \
  --slurpfile rreviews "$WORK_TMP/remote_reviews.json" \
  --rawfile checks_lines "$WORK_TMP/checks_lines.txt" \
  --arg whoami "$whoami_val" \
  --argjson checks_config_ok "$checks_config_ok" \
  --argjson checks_green "$checks_green" \
  --argjson checks_helper_failed "$checks_helper_failed_json" \
  --argjson checks_eval_failed "$checks_eval_failed_json" \
  --argjson required_count "$required_count_num" \
  --argjson remote_requested "$REMOTE_JSON" \
  --argjson remote_no_pr "$remote_no_pr_json" \
  --argjson forge_failed "$forge_failed_json" \
  --argjson target_num "$target_num_json" \
  --arg approval_label "$APPROVAL_LABEL" \
  --argjson running_map "$running_map" \
  --argjson log_missing "$log_missing_json" \
  --argjson log_empty "$log_empty_json" \
  --argjson log_unreadable "$log_unreadable_json" \
  --argjson orca_failed "$orca_failed_json" \
'
def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
# GitLab reports job timestamps with fractional seconds (started_at, created_at); TS_FRAC accepts that form too, so a
# real check time is never discarded as null, which would otherwise let the 50 check limit and the newest-first sort
# both run on insertion order instead of real time.
def TS_FRAC: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$";
def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
def id_str: if (type == "string") and length >= 1 and length <= 64 and test("^[A-Za-z0-9_.:-]+$") then . else null end;
def stage_str: if (type == "string") and length <= 64 and test(SLUG) then . else null end;
def ts_str: if (type == "string") and test(TS) then . else null end;
# ts_sort keeps the full-precision timestamp (fractional seconds included) for ordering only, never for display.
def ts_sort: if (type == "string") and test(TS_FRAC) then . else null end;
# ts_display is ts_sort with any fractional seconds cut, so the printed check time is always whole seconds.
def ts_display: if (type == "string") and test(TS_FRAC) then sub("\\.[0-9]+Z$"; "Z") else null end;
def head_str: if (type == "string") and test("^[0-9a-fA-F]{7,64}$") then . else null end;
def int_or_null: if (type == "number") and . == floor then . else null end;
def nonneg_int: if (type == "number") and . == floor and . >= 0 then . else null end;
def text_cut($max):
  if type == "string" then
    (gsub("[[:cntrl:]]+"; " ")
     | gsub("(?<=/)Application Support(?!\\w)"; "Application\u0001Support")
     | gsub("(?:/Users/|/home/|/private/|/var/|/tmp/|~/)[^[:space:],;:()\"<>]*"; "[path]")
     | gsub("\u0001"; " ")) as $s
    | {value: (if ($s | length) > $max then $s[0:$max] else $s end),
       shortened: (($s | length) > $max)}
  else {value: null, shortened: false} end;
def text_field: text_cut(2000);
($claim[0] // {}) as $c
| ($log[0] // {}) as $lg
| ($prep[0] // {}) as $p
| ($c.stage | stage_str) as $stage
| (if $c.kind == "idea" or $stage == "idea-design" or $stage == "idea-criteria" then "idea" else "impl" end) as $kind
| (if ($c.reviewRounds == null) then
     {malformed: false, review: null}
   elif ($c.reviewRounds | type) != "object" then
     {malformed: true, review: null}
   elif (($c.reviewRounds.rounds | type) != "array")
        or (($c.reviewRounds | has("findings")) and (($c.reviewRounds.findings | type) != "array")) then
     {malformed: true, review: null}
   else
     ($c.reviewRounds.findings // []) as $findings_in
     | ($c.reviewRounds.rounds | to_entries | map(
         .key as $idx | .value as $r
         | (if ($r | type) == "object" then $r else {} end) as $ro
         | {
             round: ($ro.round | nonneg_int),
             verdict: (if $ro.verdict == "APPROVED" then "approved"
                       elif $ro.verdict == "CHANGES_REQUESTED" then "changes-requested"
                       else null end),
             head: ($ro.head | head_str),
             at: ($ro.at | ts_str),
             count: ($ro.count | nonneg_int),
             blocking: ($ro.blocking | nonneg_int),
             new: ($ro.new | nonneg_int),
             repeated: ($ro.repeated | nonneg_int),
             _idx: $idx
           }
       ) | sort_by([(.round // 999999999), (.at // ""), ._idx])) as $rounds_all
     | ($rounds_all | length) as $rounds_total
     | ($rounds_all | if length > 50 then .[length - 50:length] else . end) as $rounds_shown
     | ($findings_in | to_entries | map(
         .key as $idx | .value as $f
         | (if ($f | type) == "object" then $f else {} end) as $fo
         | ($fo.text | text_field) as $tf
         | ($fo.answer | text_field) as $af
         | ($fo.note | text_field) as $nf
         | {
             id: ($fo.id | id_str),
             blocking: (if ($fo.blocking | type) == "boolean" then $fo.blocking else null end),
             status: (if $fo.status == "open" or $fo.status == "closed" then $fo.status else null end),
             text: $tf.value,
             textShortened: $tf.shortened,
             answer: $af.value,
             answerShortened: $af.shortened,
             note: $nf.value,
             noteShortened: $nf.shortened,
             firstRound: ($fo.firstRound | nonneg_int),
             lastRound: ($fo.lastRound | nonneg_int),
             _idx: $idx,
             _open: ($fo.status == "open")
           }
       )) as $findings_all
     | ([ $findings_all[] | select(._open) ]) as $open_findings
     | ([ $findings_all[] | select(._open | not) ]) as $closed_findings
     | (($open_findings + $closed_findings)[0:100]) as $findings_picked
     | {
         malformed: false,
         review: (if ($rounds_total == 0) then null else
           {
             pr: ($c.reviewRounds.pr | int_or_null),
             stopped: ($c.reviewRounds.stop == true),
             rounds: ($rounds_shown | map(del(._idx))),
             roundsOmitted: ($rounds_total - ($rounds_shown | length)),
             findings: ($findings_picked | sort_by(._idx) | map(del(._idx, ._open))),
             findingsOmitted: (($findings_all | length) - ($findings_picked | length))
           } end)
       }
   end) as $rv
| ($p.sessions | map(
    . as $s
    | {
        dispatchId: $s.dispatchId,
        role: $s.role,
        stage: $s.stage,
        model: $s.model,
        startedAt: $s.startedAt,
        running: (if $s.dispatchId != null and ($running_map | has($s.dispatchId)) then $running_map[$s.dispatchId] else "unknown" end),
        source: $s.source
      }
  )) as $sessions_out
| (if $log_unreadable then
     {state: "unknown", message: "session log could not be read"}
   else
     (($p.claim_stage == "claimed")
      and (($p.claim_raw_ids | length) == 0)
      and ($p.log_session_count == 0)
      and (($lg.bad_key // false) | not)
      and (($p.log_unresolved // false) | not)) as $new_claim
     | (if $new_claim then false else
          (([ $p.claim_raw_ids[]
              | select(. as $id | (($p.log_dispatch_ids | index($id)) == null)) ] | length) > 0)
          or ($p.claim_started_at == null)
          or (($lg.oldest // null) != null and $p.claim_started_at != null and ($p.claim_started_at < $lg.oldest))
          or (($lg.bad_key // false) == true)
          or (($p.log_unresolved // false) == true)
          or $log_missing
          or $log_empty
        end) as $incomplete
     | if $incomplete then
         {state: "incomplete", message: "older sessions not recorded"}
       else
         {state: "complete", message: null}
       end
   end) as $history
| ($rview[0] // null) as $rvw
| ($rchecks[0] // null) as $rch
| ($rthreads[0] // null) as $rth
| ($rreviews[0] // null) as $rrv
| ([ ($rrv // [])[] | select(type == "object" and .state == "CHANGES_REQUESTED") ]) as $cr_reviews
| ($whoami // "") as $me
| (if $rrv == null then true
   elif (($cr_reviews | length) > 0) and ($me == "") then true
   else false end) as $reviews_unknown
| (if (($cr_reviews | length) > 0) and ($me != "")
   then any($cr_reviews[]; (.login // "") != $me)
   else false end) as $changes_requested
| ($rvw.mergeable // null) as $pr_mergeable
| (if $rvw == null then false else ($pr_mergeable == "unknown") end) as $merge_unknown
| ($checks_lines | split("\n") | map(select(length > 0) | split("\t") | {state: .[0], name: (.[1:] | join("\t"))})) as $required_checks
| (if $rvw != null then
     ($rvw.state) as $st_raw
     | ($rvw.isDraft == true) as $draft
     | ($rvw.headSha | if type == "string" and test("^[0-9a-fA-F]{7,64}$") then ascii_downcase else null end) as $head_sha
     | ([ ($rvw.labels // [])[] | select(type == "string") ]) as $labels
     | {
         number: (($rvw.number | int_or_null) // $target_num),
         url: (if ($rvw.url | type) == "string" then $rvw.url else null end),
         state: (if $st_raw == "merged" then "merged"
                 elif $st_raw == "closed" then "closed"
                 elif $st_raw == "open" then (if $draft then "draft" else "open" end)
                 else null end),
         headSha: $head_sha,
         headShaShort: (if $head_sha != null then $head_sha[0:12] else null end),
         approvalLabel: ($labels | any(. == $approval_label))
       }
   else null end) as $pr_out
| (if $rvw != null then
     ($rvw.files) as $files
     | {
         files: ($files | length),
         additions: (if all($files[]; (.additions | type) == "number")
                     then ([ $files[].additions ] | add // 0) else null end),
         deletions: (if all($files[]; (.deletions | type) == "number")
                     then ([ $files[].deletions ] | add // 0) else null end)
       }
   else null end) as $diff_out
| (if $rch != null then
     ($rch | to_entries | map(
        .key as $idx | .value as $ck
        | ($ck.name | text_cut(200)) as $cn
        | { name: $cn.value,
            state: $ck.state,
            at: ($ck.at | ts_display),
            _sort: ($ck.at | ts_sort),
            _i: $idx }
     )) as $checks_all
     | ($checks_all | sort_by([(._sort // ""), ._i]) | reverse) as $checks_sorted
     | ($checks_sorted[0:50] | map(del(._sort, ._i))) as $checks_shown
     | {
         checks: $checks_shown,
         checksOmitted: (($checks_all | length) - ($checks_shown | length)),
         checksSummary: (if $checks_helper_failed or $checks_eval_failed or $checks_config_ok != 1 then null
                          elif ($required_checks | length) == 0 then "none"
                          elif any($required_checks[]; .state == "fail" or .state == "other") then "failing"
                          elif any($required_checks[]; .state == "pending" or .state == "queued") then "pending"
                          elif ($required_checks | length) < $required_count then "pending"
                          elif $checks_green == 1 then "passing"
                          else "failing" end)
       }
   else {checks: null, checksOmitted: null, checksSummary: null} end) as $chk_out
| (if $rth != null then
     ([ $rth | to_entries[] | .key as $idx | .value as $t
        | select($t.isResolved == false)
        | ($t.author | text_cut(64)) as $ta
        | ($t.path | text_cut(300)) as $tp
        | ($t.body | text_cut(1000)) as $tb
        | {
            id: ($t.id | id_str),
            author: $ta.value,
            authorIsBot: (if ($t.authorIsBot | type) == "boolean" then $t.authorIsBot else false end),
            path: $tp.value,
            line: ($t.line | nonneg_int),
            body: $tb.value,
            bodyShortened: $tb.shortened,
            replyCount: (if ($t.replies | type) == "array" then ($t.replies | length) else 0 end),
            repliesOk: (if ($t.repliesOk | type) == "boolean" then $t.repliesOk else false end),
            url: (if ($t.url | type) == "string" and ($t.url | test("^https://[A-Za-z0-9][A-Za-z0-9.-]*/[A-Za-z0-9._~%/#?=&-]*$")) then $t.url else null end),
            _sort: (if ($t.createdAt | type) == "string" and ($t.createdAt | length) > 0 then $t.createdAt else "~" end),
            _i: $idx
          }
     ]) as $unres_all
     | ($unres_all | sort_by([._sort, ._i])) as $threads_sorted
     | ($threads_sorted[0:50] | map(del(._sort, ._i))) as $threads_shown
     | {
         threads: $threads_shown,
         threadsOmitted: (($unres_all | length) - ($threads_shown | length)),
         unresolvedThreads: ($unres_all | length)
       }
   else {threads: null, threadsOmitted: null, unresolvedThreads: null} end) as $thr_out
| ($pr_out.headSha) as $pr_head
| ($pr_out.state) as $pr_state
| ($pr_out.approvalLabel) as $pr_approved_label
| ($c.awaitingHead | if type == "string" and length > 0 then ascii_downcase else null end) as $awaiting_head
| (if $pr_head != null and $awaiting_head != null and ($awaiting_head | test("^[0-9a-f]{7,64}$"))
   then ($pr_head == $awaiting_head) else null end) as $head_matches
| (if ($c.awaitingDiffSha | type) == "string" and ($c.awaitingDiffSha | length) > 0 then true else false end) as $has_diff_sha
| ($c.reviewApproved == true) as $review_approved
| (if $remote_requested | not then null
   else
     (if $remote_no_pr then
        {ready: false, reason: "no pull request on the claim", stage: $stage, headMatches: $head_matches}
      elif ($rvw == null or $rch == null or $rth == null or $reviews_unknown) then
        {ready: null, reason: "the forge read could not be completed", stage: $stage, headMatches: $head_matches}
      elif $stage != "awaiting-approval" then
        {ready: false, reason: "the claim is not waiting for approval", stage: $stage, headMatches: $head_matches}
      elif ($review_approved | not) then
        {ready: false, reason: "the code review is not recorded as approved", stage: $stage, headMatches: $head_matches}
      elif ($has_diff_sha | not) then
        {ready: false, reason: "the approval baseline is missing", stage: $stage, headMatches: $head_matches}
      elif $pr_state == "merged" then
        {ready: false, reason: "the pull request is merged", stage: $stage, headMatches: $head_matches}
      elif $pr_state == "closed" then
        {ready: false, reason: "the pull request is closed", stage: $stage, headMatches: $head_matches}
      elif $pr_state == "draft" then
        {ready: false, reason: "the pull request is a draft", stage: $stage, headMatches: $head_matches}
      elif $pr_state != "open" then
        {ready: false, reason: "the pull request is closed", stage: $stage, headMatches: $head_matches}
      elif $merge_unknown then
        # GitHub reports mergeable UNKNOWN for a merged or closed pull request too, so this is reached only
        # once the pull request state is confirmed open, after the stage, review, baseline and state checks.
        {ready: null, reason: "the pull request merge state is unknown", stage: $stage, headMatches: $head_matches}
      elif (($head_matches == true) | not) then
        {ready: false, reason: "the head moved after the approval baseline", stage: $stage, headMatches: $head_matches}
      elif $pr_mergeable == "conflict" then
        {ready: false, reason: "the pull request has merge conflicts", stage: $stage, headMatches: $head_matches}
      elif $changes_requested then
        {ready: false, reason: "changes were requested on the pull request", stage: $stage, headMatches: $head_matches}
      elif $checks_helper_failed then
        # The local check helper itself could not be loaded, so the required check set could not be judged at
        # all; that is never "no checks have reported".
        {ready: null, reason: "the forge read could not be completed", stage: $stage, headMatches: $head_matches}
      elif ($checks_eval_failed or $checks_config_ok != 1) then
        {ready: false, reason: "the repository check configuration is missing or invalid", stage: $stage, headMatches: $head_matches}
      elif $chk_out.checksSummary == "failing" then
        {ready: false, reason: "checks are failing", stage: $stage, headMatches: $head_matches}
      elif $chk_out.checksSummary == "pending" then
        {ready: false, reason: "checks have not finished", stage: $stage, headMatches: $head_matches}
      elif $chk_out.checksSummary == "none" then
        {ready: false, reason: "no checks have reported", stage: $stage, headMatches: $head_matches}
      elif $thr_out.unresolvedThreads != 0 then
        {ready: false, reason: "review threads are unresolved", stage: $stage, headMatches: $head_matches}
      elif $pr_approved_label == true then
        {ready: false, reason: "already approved", stage: $stage, headMatches: $head_matches}
      else
        {ready: true, reason: null, stage: $stage, headMatches: $head_matches}
      end) as $approval_out
     | {
         pullRequest: $pr_out,
         diff: $diff_out,
         checks: $chk_out.checks,
         checksOmitted: $chk_out.checksOmitted,
         checksSummary: $chk_out.checksSummary,
         threads: $thr_out.threads,
         threadsOmitted: $thr_out.threadsOmitted,
         unresolvedThreads: $thr_out.unresolvedThreads,
         approval: $approval_out
       }
   end) as $remote_out
| {
    schemaVersion: 1,
    generatedAt: $now,
    error: null,
    issue: $key,
    repository: (if $repo_slug == "" then null else $repo_slug end),
    kind: $kind,
    stage: $stage,
    sessions: $sessions_out,
    sessionsOmitted: $p.sessionsOmitted,
    sessionHistory: $history,
    review: $rv.review,
    remote: $remote_out,
    sources: [
      {name: "factory-files",
       state: (if $rv.malformed then "failed" else "ok" end),
       readAt: $now,
       message: (if $rv.malformed then "factory files read failed" else null end)},
      {name: "factory-log",
       state: (if $log_unreadable then "failed" else "ok" end),
       readAt: $now,
       message: (if $log_unreadable then "session log could not be read" else null end)},
      {name: "orca",
       state: (if ($sessions_out | length) == 0 then "not-requested"
               elif $orca_failed then "failed" else "ok" end),
       readAt: (if ($sessions_out | length) == 0 then null else $now end),
       message: (if ($sessions_out | length) == 0 then "not requested"
                 elif $orca_failed then "orca not reachable" else null end)},
      {name: "forge",
       state: (if ($remote_requested | not) or $remote_no_pr then "not-requested"
               elif $forge_failed then "failed" else "ok" end),
       readAt: (if ($remote_requested | not) or $remote_no_pr then null else $now end),
       message: (if ($remote_requested | not) then "not requested"
                 elif $remote_no_pr then "no pull request"
                 elif $forge_failed then "forge read failed" else null end)}
    ]
  }
' > "$WORK_TMP/result.json" 2>/dev/null; then
  fail_unreadable
fi
cat "$WORK_TMP/result.json"
