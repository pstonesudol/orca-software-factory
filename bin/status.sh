#!/bin/bash
# status.sh --json [--remote] [--sf DIR]
# Read-only status output for the factory's own files, local Orca and, with --remote, Linear and the forge,
# following docs/STATUS-JSON.md.
# Reads intake-policy.json, state/intake-pause.json, snapshot/manifest.json, claim state.json files,
# the tail of logs/factory.jsonl, local Orca workspace directories and read-only Orca automation and
# worker listings. With --remote it also reads Linear titles and labels and GitHub pull request state and
# checks through the read-only forge layer. It never writes factory files, never calls git, and
# removes its temporary scratch directory on exit.
set -uo pipefail
if [ "${FACTORY_STATUS_EXTRA_PATH+set}" = "set" ]; then
  [ -z "$FACTORY_STATUS_EXTRA_PATH" ] || export PATH="$PATH:$FACTORY_STATUS_EXTRA_PATH"
else
  export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin"
fi

SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
JSON=0
REMOTE=0
# Fixed shipped-list window and cap: the last 3 days, at most 50 entries, newest first.
SHIPPED_WINDOW_SECONDS=259200
SHIPPED_MAX_ENTRIES=50

usage() { echo "usage: status.sh --json [--remote] [--sf DIR]"; }

# read_local_branch_head REPO_DIR BRANCH: print the commit id of refs/heads/BRANCH from the repository's git
# metadata, without running git or touching the network. Handles a linked worktree (.git file plus commondir) and
# packed-refs. Prints nothing and returns 1 when the ref cannot be read safely.
read_local_branch_head() {
  local repo=$1 branch=$2 gitdir common ref val
  [ -n "$repo" ] && [ -d "$repo" ] || return 1
  if [ -d "$repo/.git" ]; then
    gitdir="$repo/.git"
  elif [ -f "$repo/.git" ]; then
    val=$(head -n 1 "$repo/.git" 2>/dev/null) || return 1
    case "$val" in
      "gitdir: "*) gitdir=${val#gitdir: }; gitdir=${gitdir%/}; ;;
      *) return 1; ;;
    esac
    case "$gitdir" in
      /*) ;;
      *) gitdir="$repo/$gitdir"; ;;
    esac
  else
    return 1
  fi
  common="$gitdir"
  if [ -f "$gitdir/commondir" ]; then
    val=$(head -n 1 "$gitdir/commondir" 2>/dev/null) || return 1
    [ -n "$val" ] || return 1
    val=${val%/}
    case "$val" in
      /*) common="$val"; ;;
      *) common="$gitdir/$val"; ;;
    esac
  fi
  ref="refs/heads/$branch"
  val=""
  if [ -f "$common/$ref" ]; then
    val=$(head -n 1 "$common/$ref" 2>/dev/null) || val=""
  elif [ -f "$gitdir/$ref" ]; then
    val=$(head -n 1 "$gitdir/$ref" 2>/dev/null) || val=""
  elif [ -f "$common/packed-refs" ]; then
    val=$(awk -v r="$ref" '$2 == r && $1 ~ /^[0-9a-fA-F]+$/ { print $1; exit }' "$common/packed-refs" 2>/dev/null) || val=""
  fi
  val=$(printf '%s' "$val" | tr -d '[:space:]')
  [ -n "$val" ] || return 1
  case "$val" in ref:*) return 1;; esac
  printf '%s\n' "$val"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1; shift;;
    --remote) REMOTE=1; shift;;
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
      echo "With --remote, also reads Linear titles and labels and GitHub pull request state and checks."
      exit 0;;
    *) usage >&2; exit 2;;
  esac
done

[ "$JSON" = 1 ] || { usage >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "status.sh: jq is not installed" >&2; exit 1; }

STATUS_DIR=${0%/*}
[ "$STATUS_DIR" != "$0" ] || STATUS_DIR=.
REMOTE_JSON=false
[ "$REMOTE" = 1 ] && REMOTE_JSON=true
forge_load_failed=0
if [ "$REMOTE" = 1 ]; then
  export FORGE_READONLY=1
  FORGE=github
  if [ -r "$STATUS_DIR/forge.sh" ]; then
    . "$STATUS_DIR/forge.sh" 2>/dev/null || forge_load_failed=1
  else
    forge_load_failed=1
  fi
fi

NOW=$(date -u +%FT%TZ)
NOW_EPOCH=$(date -u +%s)
POLICY_FILE="$SF/intake-policy.json"
PAUSE_FILE="$SF/state/intake-pause.json"
MANIFEST_FILE="$SF/snapshot/manifest.json"
LOG_FILE="$SF/logs/factory.jsonl"

policy_json="null"
if [ -f "$POLICY_FILE" ] && jq -e 'type == "object" and (.repositories | type) == "object"' "$POLICY_FILE" >/dev/null 2>&1; then
  policy_json=$(jq -c . "$POLICY_FILE" 2>/dev/null) || policy_json="null"
fi
# The dashboard approve action is offered only when its switch is on and the sibling script exists.
# The switch rule twins approve_enabled() in bin/owner-approve.sh; keep the pair in step.
approve_script_json=false
[ -f "$STATUS_DIR/owner-approve.sh" ] && approve_script_json=true

intake_pause_json="null"
if [ -f "$PAUSE_FILE" ] && [ -r "$PAUSE_FILE" ]; then
  intake_pause_json=$(jq -c . "$PAUSE_FILE" 2>/dev/null) || intake_pause_json="null"
  case "$intake_pause_json" in
    ""|*$'\n'*) intake_pause_json="null";;
  esac
fi

template_commit=""
if [ -f "$MANIFEST_FILE" ]; then
  template_commit=$(jq -r 'if (.templateCommit | type) == "string" and .templateCommit != "unknown" and (.templateCommit | length) > 0 and (.templateCommit | test("^[A-Za-z0-9._-]+$")) then .templateCommit else "" end' "$MANIFEST_FILE" 2>/dev/null) || template_commit=""
fi

template_version=""
if [ -f "$MANIFEST_FILE" ]; then
  template_version=$(jq -r 'if (.version | type) == "string" and (.version | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) and (.version | length) <= 32 then .version else "" end' "$MANIFEST_FILE" 2>/dev/null) || template_version=""
fi

log_failed=0
log_tail=""
if [ -e "$LOG_FILE" ]; then
  if [ ! -f "$LOG_FILE" ] || [ ! -r "$LOG_FILE" ] || ! log_tail=$(tail -n 200 "$LOG_FILE" 2>/dev/null); then
    log_failed=1
    log_tail=""
  fi
fi

# Shipped list: one local pass over the whole log for merged events, no network call and no per-ticket lookup.
# A missing log file gives []; an unreadable log or a failed pass gives null and marks factory-files failed.
shipped_failed=0
shipped_json="[]"
if [ -e "$LOG_FILE" ]; then
  if [ ! -f "$LOG_FILE" ] || [ ! -r "$LOG_FILE" ]; then
    shipped_failed=1
    shipped_json="null"
  else
    merged_lines=""; grep_rc=0
    merged_lines=$(LC_ALL=C grep -aE '"event"[[:space:]]*:[[:space:]]*"merged"' "$LOG_FILE" 2>/dev/null); grep_rc=$?
    if [ "$grep_rc" -gt 1 ]; then
      shipped_failed=1
      shipped_json="null"
    elif [ "$grep_rc" -eq 0 ]; then
      if ! shipped_json=$(printf '%s\n' "$merged_lines" | jq -Rnc \
        --argjson now_epoch "$NOW_EPOCH" \
        --argjson window "$SHIPPED_WINDOW_SECONDS" \
        --argjson cap "$SHIPPED_MAX_ENTRIES" '
        def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
        def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
        def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
        def epoch_of: if type == "string" then (try fromdateiso8601 catch null) else null end;
        def ts: if (type == "string") and test(TS) and (epoch_of != null) then . else null end;
        def key_str: if (type == "string") and test(KEY_RE) then . else null end;
        def slug_str: if (type == "string") and length <= 64 and test(SLUG) then . else null end;
        def url_str: if (type == "string") and test("^https://[^[:space:]]+$") then . else null end;
        def count: if (type == "number") and . == floor and . >= 0 then . else null end;
        def pos_int: if (type == "number") and . == floor and . >= 1 then . else null end;
        [inputs] | to_entries | map(
          .key as $i
          | (.value | fromjson? // null)
          | select(type == "object")
          | select((.time | ts) != null)
          | select((.issue | key_str) != null)
          | select((.pr | pos_int) != null)
          | {
              i: $i,
              issue: .issue,
              pr: .pr,
              time: .time,
              title: (if (.title | type) == "string" then .title else null end),
              repository: (.repository | slug_str),
              project: (if (.project | type) == "string" then .project else null end),
              url: (.url | url_str),
              mergedAt: (.mergedAt | ts),
              additions: (.additions | count),
              deletions: (.deletions | count)
            }
        )
        | group_by([.issue, .pr])
        | map(
            sort_by([.time, .i]) as $ev
            | ([ $ev[] | .mergedAt | select(. != null) ] | max) as $forge_max
            | ([ $ev[] | .time ] | min) as $event_min
            | ($forge_max // $event_min) as $merged_at
            | ($ev | map(select(.additions != null and .deletions != null)) | last) as $counted
            | {
                issue: $ev[0].issue,
                pr: $ev[0].pr,
                title: ([ $ev[] | .title | select(. != null) ] | last),
                repository: ([ $ev[] | .repository | select(. != null) ] | last),
                project: ([ $ev[] | .project | select(. != null) ] | last),
                url: ([ $ev[] | .url | select(. != null) ] | last),
                mergedAt: $merged_at,
                additions: (if $counted != null then $counted.additions else null end),
                deletions: (if $counted != null then $counted.deletions else null end)
              }
          )
        | map(. + { merged_epoch: (.mergedAt | epoch_of) })
        | map(select(.merged_epoch != null and ($now_epoch - .merged_epoch) <= $window))
        | sort_by([ -(.merged_epoch), .issue ])
        | .[0:$cap]
        | map(del(.merged_epoch))
      ' 2>/dev/null); then
        shipped_failed=1
        shipped_json="null"
      fi
    fi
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
shipped_failed_json=false
[ "$shipped_failed" = 1 ] && shipped_failed_json=true
claims_failed_json=false
[ "$claims_failed" = 1 ] && claims_failed_json=true

# Local review heads for approved-review claims: read refs/heads/factory/<KEY> from the policy checkout path (or a
# matching local Orca workspace) directly as files. This is how plain --json gets a current head without any network
# call and without running git; when no ref is readable the head stays unknown.
local_head_ndjson=""
if [ "$claims_failed" = 0 ] && [ -n "$claims_ndjson" ]; then
  head_reqs=""
  if [ "$policy_json" != "null" ]; then
    head_reqs=$(printf '%s' "$claims_ndjson" | jq -nr --argjson policy "$policy_json" '
      def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
      def nonempty_str: if (type == "string") and length > 0 then . else null end;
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
      ($policy // {}) as $p
      | (if (($p.repositories | type) == "object") then
          [ $p.repositories | to_entries[] |
            (.key) as $name
            | (.value | if type == "object" then . else {} end) as $v
            | repo_forge($v) as $forge
            | { name: (if ($name | type) == "string" then $name else "" end),
                slug: repo_slug($v),
                forge: $forge,
                _github: (($v.github // null) | if (type == "string") and length > 0 then . else null end),
                _gitlab_url: (if $forge == "gitlab" then repo_url($v; "gitlab") else null end),
                path: (($v.path // "") | if type == "string" then . else "" end) }
          ]
        else [] end) as $repos
      | ((($p.linear // {}) | if type == "object" then . else {} end).projects) as $projects_raw
      | (if ($projects_raw | type) == "array" then ($projects_raw[0] // null) else null end) as $first_project
      | reduce inputs as $r ({seen: {}, list: []};
          if .seen[$r.key] then . else .seen[$r.key] = true | .list += [$r] end
        )
      | .list[]
      | . as $rec
      | ($rec.state // {}) as $s
      | select((($s.stage // "") == "review") and ($s.reviewApproved == true))
      | (if $rec.origin == "new" then find_repo_new($repos; $rec)
         else find_repo_old($repos; $first_project; $s) end) as $repo
      | [ $rec.key,
          (($repo.path // "") | if type == "string" then . else "" end) ] | @tsv
    ' 2>/dev/null) || head_reqs=""
  fi
  while IFS=$'\t' read -r hkey hpath; do
    [ -n "$hkey" ] || continue
    hhead=""
    if [ -n "$hpath" ]; then
      tilde='~'
      if [ "$hpath" = "$tilde" ]; then
        hpath="$HOME"
      elif [ "${hpath%%/*}" = "$tilde" ]; then
        hpath="$HOME/${hpath#*/}"
      fi
      hhead=$(read_local_branch_head "$hpath" "factory/$hkey" 2>/dev/null) || hhead=""
    fi
    if [ -z "$hhead" ]; then
      lower=$(printf '%s' "$hkey" | tr 'A-Z' 'a-z')
      for p in "$HOME"/orca/workspaces/*/"$lower"-*; do
        [ -d "$p" ] || continue
        hhead=$(read_local_branch_head "$p" "factory/$hkey" 2>/dev/null) || hhead=""
        [ -n "$hhead" ] && break
      done
    fi
    if [ -n "$hhead" ]; then
      local_head_ndjson="${local_head_ndjson}$(jq -nc --arg key "$hkey" --arg head "$hhead" '{key: $key, head: $head}')"$'\n'
    fi
  done <<< "$head_reqs"
fi

ORCA_TIMEOUT="${FACTORY_STATUS_ORCA_TIMEOUT:-8}"
case "$ORCA_TIMEOUT" in ''|*[!0-9]*) ORCA_TIMEOUT=8;; esac
[ "$ORCA_TIMEOUT" -gt 0 ] 2>/dev/null || ORCA_TIMEOUT=8
MAX_WORKER_LOOKUPS="${FACTORY_STATUS_MAX_WORKER_LOOKUPS:-40}"
case "$MAX_WORKER_LOOKUPS" in ''|*[!0-9]*) MAX_WORKER_LOOKUPS=40;; esac
HANDOVER_GRACE_SECONDS=120
HANDOVER_CLOCK_SLACK_SECONDS=10
REMOTE_TIMEOUT="${FACTORY_STATUS_REMOTE_TIMEOUT:-25}"
case "$REMOTE_TIMEOUT" in ''|*[!0-9]*) REMOTE_TIMEOUT=25;; esac
[ "$REMOTE_TIMEOUT" -gt 0 ] 2>/dev/null || REMOTE_TIMEOUT=25
MAX_LINEAR_LOOKUPS="${FACTORY_STATUS_MAX_LINEAR_LOOKUPS:-40}"
case "$MAX_LINEAR_LOOKUPS" in ''|*[!0-9]*) MAX_LINEAR_LOOKUPS=40;; esac
[ "$MAX_LINEAR_LOOKUPS" -gt 0 ] 2>/dev/null || MAX_LINEAR_LOOKUPS=40
MAX_FORGE_LOOKUPS="${FACTORY_STATUS_MAX_FORGE_LOOKUPS:-20}"
case "$MAX_FORGE_LOOKUPS" in ''|*[!0-9]*) MAX_FORGE_LOOKUPS=20;; esac
[ "$MAX_FORGE_LOOKUPS" -gt 0 ] 2>/dev/null || MAX_FORGE_LOOKUPS=20
MAX_QUESTION_PAGES="${FACTORY_STATUS_MAX_QUESTION_PAGES:-5}"
case "$MAX_QUESTION_PAGES" in ''|*[!0-9]*) MAX_QUESTION_PAGES=5;; esac
[ "$MAX_QUESTION_PAGES" -gt 0 ] 2>/dev/null || MAX_QUESTION_PAGES=5
MAX_QUESTION_LOOKUPS="${FACTORY_STATUS_MAX_QUESTION_LOOKUPS:-25}"
case "$MAX_QUESTION_LOOKUPS" in ''|*[!0-9]*) MAX_QUESTION_LOOKUPS=25;; esac
[ "$MAX_QUESTION_LOOKUPS" -gt 0 ] 2>/dev/null || MAX_QUESTION_LOOKUPS=25
QUESTIONS_TIMEOUT="${FACTORY_STATUS_QUESTIONS_TIMEOUT:-6}"
case "$QUESTIONS_TIMEOUT" in ''|*[!0-9]*) QUESTIONS_TIMEOUT=6;; esac
[ "$QUESTIONS_TIMEOUT" -gt 0 ] 2>/dev/null || QUESTIONS_TIMEOUT=6

TMPBASE="${TMPDIR:-/tmp}"
TMPBASE="${TMPBASE%/}"
ORCA_TMP=$(mktemp -d "$TMPBASE/ofs-status.XXXXXX" 2>/dev/null) || ORCA_TMP=""
if [ -n "$ORCA_TMP" ]; then
  trap 'rm -rf "${ORCA_TMP:-}"' EXIT
fi

JOB_PIDS=()
JOB_KIND=()
JOB_KEY=()
JOB_FILE=()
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
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        JOB_STATUS[i]=124
      done
      break
    fi
    sleep 0.05
  done
}

question_page_meta() { # FILE
  jq -sr '
    def CURSOR: "^[A-Za-z0-9:_.-]{1,128}$";
    if length != 1 then error("shape")
    else .[0]
      | if type != "object" or .ok != true or ((.result | type) != "object") then error("shape")
        elif ((.result.botId | type) != "string") or ((.result.botId | length) == 0)
             or ((.result.botId | test("^[A-Za-z0-9_.:-]{1,64}$")) | not) then error("botid")
        elif ((.result.items | type) != "array") then error("items")
        else
          (if (.result | has("nextCursor")) and (.result.nextCursor != null) then
             if ((.result.nextCursor | type) == "string") and (.result.nextCursor | test(CURSOR)) then .result.nextCursor
             else error("cursor") end
           else "" end) as $cursor
          | [ .result.botId, $cursor ] | @tsv
        end
    end
  ' "$1" 2>/dev/null
}

question_page_cards() { # FILE
  jq -c '.result.items[] | select(type == "object") | {uid, number, title, question, links, createdAt, waitingAsk, hasQuestion: has("question")}' "$1" 2>/dev/null
}

# Shared jq definitions for the open questions of a card. Both the ask id step and the
# final report call q_raw_asks so they agree on which cards and questions are readable.
Q_JQ_DEFS='
def q_safe_id: (type == "string") and (length > 0) and (length <= 128) and test("^[A-Za-z0-9_.:-]+$");
def q_nonblank: (type == "string") and (length > 0) and ((try test("[^[:space:]]") catch false));
def q_raw_choice:
  if type != "object" then null
  elif ((.label | q_nonblank) | not) then null
  elif (has("detail") and (.detail != null) and ((.detail | type) != "string")) then null
  elif (has("recommended") and (.recommended != null) and ((.recommended | type) != "boolean")) then null
  else
    {
      label: .label,
      detail: (if (has("detail") and (.detail != null)) then .detail else null end),
      recommended: (.recommended == true)
    }
  end;
def q_raw_decision:
  if type != "object" then null
  elif ((.question | q_nonblank) | not) then null
  elif ((has("replies") | not) or ((.replies | type) != "array")) then null
  elif (has("multi") and (.multi != null) and ((.multi | type) != "boolean")) then null
  else
    ([ .replies[] | q_raw_choice ]) as $choices
    | if ([ $choices[] | select(. == null) ] | length) > 0 then null
      elif ([ $choices[] | select(.recommended == true) ] | length) > 1 then null
      else {question: .question, choices: $choices, multiple: (.multi == true)} end
  end;
def q_raw_asks:
  if type != "object" then null
  elif (.hasQuestion != true) then null
  elif ((.uid | q_safe_id) | not) then null
  elif .question == null then
    (if (has("waitingAsk") and (.waitingAsk != null)) then null else [] end)
  elif ((.question | type) != "object") then null
  elif ((.question.eventId | q_safe_id) | not) then null
  elif (.question.partiallyAnswered == true) then null
  elif (has("waitingAsk") and (.waitingAsk != null) and (.waitingAsk != .question.eventId)) then null
  elif ((.question | has("decisions")) and ((.question.decisions | type) != "array")) then null
  elif ((.question | has("decisions")) and ((.question.decisions | length) > 0)) then
    ([ .question.decisions[] | q_raw_decision ]) as $asks
    | if ([ $asks[] | select(. == null) ] | length) > 0 then null else $asks end
  else
    (.question.gist as $g | .question.text as $t
     | if ($g | q_nonblank) then [{question: $g, choices: [], multiple: false}]
       elif ($t | q_nonblank) then [{question: $t, choices: [], multiple: false}]
       elif ((($g | type) == "string") or (($t | type) == "string")) then []
       else null end)
  end;
'

claim_lookups=""
if [ -n "$claims_ndjson" ]; then
  claim_lookups=$(printf '%s' "$claims_ndjson" | jq -nr '
    reduce inputs as $r ({seen: {}, list: []};
      if .seen[$r.key] then . else .seen[$r.key] = true | .list += [$r] end
    )
    | .list[]
    | select(((.state.stage // "") != "done") and ((.state.stage // "") != "released"))
    | [
        (.key // ""),
        ((.state.dispatchId // "") | if (type == "string") and test("^[A-Za-z0-9_.:-]{1,64}$") then . else "~" end),
        (if .state.kind == "idea" or .state.stage == "idea-design" or .state.stage == "idea-criteria" then "idea" else "impl" end)
      ]
    | @tsv
  ' 2>/dev/null) || claim_lookups=""
fi

workspace_ndjson=""
worker_ndjson=""
orca_failed=0
automations_ok=0
sweeps_available=0
sweeps_out_ndjson=""
sweep_base_file=""
questions_failed=1
questions_bot_id=""
questions_cards_file=""
questions_times_file=""
questions_ids_file=""
questions_round1_status=1
questions_round1_file=""

JOB_PIDS=()
JOB_KIND=()
JOB_KEY=()
JOB_FILE=()
if [ -n "$ORCA_TMP" ]; then
  sweep_base_file="$ORCA_TMP/sweeps_base.ndjson"
  orca automations list --json > "$ORCA_TMP/job_auto.out" 2>/dev/null &
  JOB_PIDS+=("$!")
  JOB_KIND+=("auto")
  JOB_KEY+=("")
  JOB_FILE+=("$ORCA_TMP/job_auto.out")
  questions_cards_file="$ORCA_TMP/questions_cards.ndjson"
  questions_times_file="$ORCA_TMP/questions_times.ndjson"
  questions_ids_file="$ORCA_TMP/questions_ids.ndjson"
  : > "$questions_cards_file"
  : > "$questions_times_file"
  : > "$questions_ids_file"
  orca bot item list --bot "Factory Lead" --status needs-you --limit 50 --json > "$ORCA_TMP/job_questions_1.out" 2>/dev/null &
  JOB_PIDS+=("$!")
  JOB_KIND+=("questions")
  JOB_KEY+=("1")
  JOB_FILE+=("$ORCA_TMP/job_questions_1.out")
fi

worker_lookups=0
while IFS=$'\t' read -r key dispatch ideaflag; do
  [ -n "$key" ] || continue
  if [ "$ideaflag" = "impl" ] && [[ "$key" =~ ^[A-Za-z0-9]+-[0-9]+$ ]]; then
    lower=$(printf '%s' "$key" | tr 'A-Z' 'a-z')
    cand_count=0
    for p in "$HOME"/orca/workspaces/*/"$lower"-*; do
      [ -d "$p" ] || continue
      repo_dir=${p%/*}
      repo_name=${repo_dir##*/}
      ws_name=${p##*/}
      workspace_ndjson="${workspace_ndjson}$(jq -nc --arg key "$key" --arg repo "$repo_name" --arg name "$ws_name" '{key: $key, repo: $repo, name: $name}')"$'\n'
      cand_count=$((cand_count + 1))
      [ "$cand_count" -ge 5 ] && break
    done
  fi
  if [ -n "$ORCA_TMP" ] && [ "$dispatch" != "~" ] && [ "$worker_lookups" -lt "$MAX_WORKER_LOOKUPS" ]; then
    worker_lookups=$((worker_lookups + 1))
    wfile="$ORCA_TMP/job_w${worker_lookups}.out"
    orca orchestration worker-show --dispatch "$dispatch" --json --full > "$wfile" 2>/dev/null &
    JOB_PIDS+=("$!")
    JOB_KIND+=("worker")
    JOB_KEY+=("$key")
    JOB_FILE+=("$wfile")
  fi
done <<< "$claim_lookups"

wait_round "$ORCA_TIMEOUT"

if [ -z "$ORCA_TMP" ]; then orca_failed=1; fi
for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
  case "${JOB_KIND[i]}" in
    auto)
      auto_ok=0
      if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "${JOB_FILE[i]}" ]; then
        if jq -e 'type == "object" and .ok == true and (((.result.automations? // null) | type) == "array" or ((.result? // null) | type) == "array")' "${JOB_FILE[i]}" >/dev/null 2>&1; then
          auto_ok=1
        fi
      fi
      if [ "$auto_ok" = 1 ]; then
        if jq -c '
          [
            {name: "intake-sweep", match: "factory intake sweep"},
            {name: "health-sweep", match: "factory health sweep"},
            {name: "idea-sweep", match: "factory idea sweep"},
            {name: "approval-sweep", match: "factory approval sweep"},
            {name: "score-summary-sweep", match: "factory score summary"}
          ] as $defs
          | (if ((.result.automations? // null) | type) == "array" then .result.automations else .result end) as $list
          | $defs[] as $d
          | ($list | map(select(type == "object" and (.name | type) == "string" and (.name | ascii_downcase) == $d.match)) | .[0]) as $a
          | {
              name: $d.name,
              id: (if $a != null and ($a.id | type) == "string" and ($a.id | test("^[A-Za-z0-9_.:-]{1,64}$")) then $a.id else null end),
              enabled: (if $a != null and ($a.enabled | type) == "boolean" then $a.enabled else null end),
              lastRunAt: (if $a != null and ($a.lastRunAt | type) == "number" and $a.lastRunAt >= 0 then $a.lastRunAt else null end)
            }
        ' "${JOB_FILE[i]}" > "$sweep_base_file" 2>/dev/null; then
          automations_ok=1
          sweeps_available=1
        fi
      fi
      [ "$automations_ok" = 1 ] || orca_failed=1
      ;;
    worker)
      live=null
      completed_at=""
      wfailed=0
      if [ "${JOB_STATUS[i]}" = "124" ]; then
        wfailed=1
      elif [ -s "${JOB_FILE[i]}" ]; then
        val=$(jq -r '
          def state_settled: type == "string" and (. == "succeeded" or . == "failed" or . == "stopped" or . == "abandoned");
          def stage_settled: type == "string" and (. == "settled" or . == "process_stopped" or . == "released");
          def norm_completed:
            if type != "string" then null
            else
              (gsub(" "; "T") | sub("\\.[0-9]+"; "")) as $t0
              | (if ($t0 | endswith("Z")) then $t0 else ($t0 + "Z") end) as $t
              | if ($t | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) then $t else null end
            end;
          def obj: if type == "object" then . else {} end;
          if type != "object" then {live: "bad", completedAt: null}
          else
            (.result | obj) as $res
            | ($res.worker | obj) as $worker
            | ($res.projection | obj) as $projection
            | ($worker.state // $res.state // null) as $state
            | ($worker.stage // $res.stage // null) as $stage
            | (($projection.stage | obj).detail // $res.stage // null) as $detail
            | if .ok == true then
                {live: (if (($state | state_settled) or ($stage | stage_settled) or ($detail | stage_settled)) then "false" else "true" end),
                 completedAt: ((($res.dispatch | obj).completedAt // null) | norm_completed)}
              elif .ok == false and (.error | type) == "object" and .error.code == "dispatch_not_found" then
                {live: "false", completedAt: null}
              else {live: "bad", completedAt: null} end
          end
          | [(.live // "bad"), (.completedAt // "")] | @tsv
        ' "${JOB_FILE[i]}" 2>/dev/null) || val="bad"
        lval=${val%%$'\t'*}
        case "$val" in
          *$'\t'*) completed_at=${val#*$'\t'};;
        esac
        case "$lval" in
          true|false) live=$lval;;
          *) wfailed=1;;
        esac
      else
        wfailed=1
      fi
      if [ "$wfailed" = 1 ]; then orca_failed=1; completed_at=""; fi
      worker_ndjson="${worker_ndjson}$(jq -nc --arg key "${JOB_KEY[i]}" --argjson live "$live" --arg completed "$completed_at" '{key: $key, live: $live, completedAt: (if $completed == "" then null else $completed end)}')"$'\n'
      ;;
    questions)
      questions_round1_status=${JOB_STATUS[i]}
      questions_round1_file=${JOB_FILE[i]}
      ;;
  esac
done

questions_worker_pid=""
if [ -n "$ORCA_TMP" ] && [ "$questions_round1_status" = "0" ] && [ -s "$questions_round1_file" ] && [ -n "$questions_cards_file" ]; then
  (
    q_failed=1
    q_bot_id=""
    qmeta=$(question_page_meta "$questions_round1_file") || qmeta=""
    if [ -n "$qmeta" ]; then
      IFS=$'\t' read -r qbot qcursor <<< "$qmeta"
      if [ -n "$qbot" ] && question_page_cards "$questions_round1_file" >> "$questions_cards_file"; then
        q_bot_id=$qbot
        q_deadline=$((SECONDS + QUESTIONS_TIMEOUT))
        q_pages=1
        q_seen_cursors=""
        q_chain_ok=1
        while [ -n "$qcursor" ]; do
          if [ "$q_pages" -ge "$MAX_QUESTION_PAGES" ]; then q_chain_ok=0; break; fi
          case "$q_seen_cursors" in *"|$qcursor|"*) q_chain_ok=0; break;; esac
          q_seen_cursors="${q_seen_cursors}|${qcursor}|"
          q_pages=$((q_pages + 1))
          qrem=$((q_deadline - SECONDS))
          [ "$qrem" -ge 0 ] || qrem=0
          qpage_file="$ORCA_TMP/job_questions_page_${q_pages}.out"
          JOB_PIDS=()
          JOB_KIND=()
          JOB_KEY=()
          JOB_FILE=()
          orca bot item list --bot "Factory Lead" --status needs-you --limit 50 --json --cursor "$qcursor" > "$qpage_file" 2>/dev/null &
          JOB_PIDS+=("$!")
          JOB_KIND+=("qpage")
          JOB_KEY+=("$q_pages")
          JOB_FILE+=("$qpage_file")
          wait_round "$qrem"
          if [ "${JOB_STATUS[0]}" != "0" ] || [ ! -s "$qpage_file" ]; then q_chain_ok=0; break; fi
          qmeta=$(question_page_meta "$qpage_file") || qmeta=""
          if [ -z "$qmeta" ]; then q_chain_ok=0; break; fi
          IFS=$'\t' read -r qbot qcursor <<< "$qmeta"
          if [ "$qbot" != "$q_bot_id" ]; then q_chain_ok=0; break; fi
          if ! question_page_cards "$qpage_file" >> "$questions_cards_file"; then q_chain_ok=0; break; fi
        done
        if [ "$q_chain_ok" = 1 ]; then
          q_failed=0
          q_lookups=$(jq -sr --argjson cap "$MAX_QUESTION_LOOKUPS" '
            def safe_id: (type == "string") and (length > 0) and (length <= 128) and test("^[A-Za-z0-9_.:-]+$");
            map(select((.question | type) == "object"
                       and (.uid | safe_id)
                       and (.question.eventId | safe_id)))
            | to_entries
            | sort_by([
                (if (.value.createdAt | type) == "number" and .value.createdAt >= 0 then 0 else 1 end),
                (if (.value.createdAt | type) == "number" and .value.createdAt >= 0 then .value.createdAt else 0 end),
                .key
              ])
            | map(.value)
            | .[0:$cap]
            | .[]
            | [ .uid, .question.eventId ] | @tsv
          ' "$questions_cards_file" 2>/dev/null) || q_lookups=""
          if [ -n "$q_lookups" ]; then
            JOB_PIDS=()
            JOB_KIND=()
            JOB_KEY=()
            JOB_FILE=()
            q_show_n=0
            while IFS=$'\t' read -r quid qevent; do
              [ -n "$quid" ] || continue
              q_show_n=$((q_show_n + 1))
              qshow_file="$ORCA_TMP/job_questions_show_${q_show_n}.out"
              orca bot item show "$quid" --json > "$qshow_file" 2>/dev/null &
              JOB_PIDS+=("$!")
              JOB_KIND+=("qshow")
              JOB_KEY+=("${quid}"$'\t'"${qevent}")
              JOB_FILE+=("$qshow_file")
            done <<< "$q_lookups"
            if [ ${#JOB_PIDS[@]} -gt 0 ]; then
              qrem=$((q_deadline - SECONDS))
              [ "$qrem" -ge 0 ] || qrem=0
              wait_round "$qrem"
              for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
                [ "${JOB_STATUS[i]}" = "0" ] || continue
                [ -s "${JOB_FILE[i]}" ] || continue
                quid=${JOB_KEY[i]%%$'\t'*}
                qevent=${JOB_KEY[i]#*$'\t'}
                qrow=$(jq -c --arg uid "$quid" --arg eid "$qevent" '
                  def ms: if (type == "number") and . == floor and . >= 0 then . else null end;
                  if type != "object" or .ok != true or ((.result | type) != "object") or ((.result.events | type) != "array") then error("shape")
                  else (.result.events | map(select(type == "object" and .id == $eid)) | .[0] // null) as $ev
                    | if $ev != null and ($ev.at | ms) != null then {uid: $uid, eventId: $eid, at: ($ev.at | ms)} else empty end
                  end
                ' "${JOB_FILE[i]}" 2>/dev/null) || qrow=""
                [ -z "$qrow" ] || printf '%s\n' "$qrow" >> "$questions_times_file"
              done
            fi
          fi
        fi
      fi
    fi
    printf '%s\t%s\n' "$q_failed" "$q_bot_id" > "$ORCA_TMP/questions_state"
  ) &
  questions_worker_pid=$!
fi
if [ "$automations_ok" = 1 ]; then
  JOB_PIDS=()
  JOB_KIND=()
  JOB_KEY=()
  JOB_FILE=()
  : > "$ORCA_TMP/sweeps_runs.ndjson"
  sweep_idx=0
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    sname=$(printf '%s' "$row" | jq -r '.name')
    sid=$(printf '%s' "$row" | jq -r '.id // ""')
    if [ -n "$sid" ]; then
      rfile="$ORCA_TMP/job_r${sweep_idx}.out"
      sweep_idx=$((sweep_idx + 1))
      orca automations runs --id "$sid" --limit 1 --json > "$rfile" 2>/dev/null &
      JOB_PIDS+=("$!")
      JOB_KIND+=("run")
      JOB_KEY+=("$sname")
      JOB_FILE+=("$rfile")
    fi
  done < "$sweep_base_file"
  wait_round "$ORCA_TIMEOUT"
  for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
    sname=${JOB_KEY[i]}
    rfailed=1
    if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "${JOB_FILE[i]}" ]; then
      if jq -e 'type == "object" and .ok == true and ((.result.runs // null) | type) == "array"' "${JOB_FILE[i]}" >/dev/null 2>&1; then
        if jq -c --arg name "$sname" '
          (.result.runs | .[0] // null) as $run
          | {name: $name, failed: false,
             status: (if $run != null and ($run.status | type) == "string" then $run.status else null end),
             startedAt: (if $run != null and ($run.startedAt | type) == "number" and $run.startedAt >= 0 then $run.startedAt else null end),
             scheduledFor: (if $run != null and ($run.scheduledFor | type) == "number" and $run.scheduledFor >= 0 then $run.scheduledFor else null end)}
        ' "${JOB_FILE[i]}" >> "$ORCA_TMP/sweeps_runs.ndjson" 2>/dev/null; then
          rfailed=0
        fi
      fi
    fi
    if [ "$rfailed" = 1 ]; then
      orca_failed=1
      jq -nc --arg name "$sname" '{name: $name, failed: true, status: null, startedAt: null, scheduledFor: null}' >> "$ORCA_TMP/sweeps_runs.ndjson"
    fi
  done
  if ! sweeps_out_ndjson=$(jq -nc --slurpfile base "$sweep_base_file" --slurpfile runs "$ORCA_TMP/sweeps_runs.ndjson" '
    def sweep_status:
      if type != "string" then null
      else (ascii_downcase) as $s
        | if ($s | contains("skip")) then "skipped"
          elif ($s | test("fail|error|cancel|abort|timeout")) then "failed"
          elif ($s | test("complete|success|done")) then "ok"
          elif ($s | test("running|dispatch|start|queued|pending")) then "running"
          else null end
      end;
    $base[] as $b
    | (($runs | map(select(.name == $b.name)) | .[0]) // null) as $r
    | {
        name: $b.name,
        enabled: $b.enabled,
        lastRunAt: (if $b.lastRunAt != null then $b.lastRunAt
                    elif ($r != null and ($r.failed | not)) then
                      (if $r.startedAt != null then $r.startedAt else $r.scheduledFor end)
                    else null end),
        lastStatus: (if $r != null and ($r.failed | not) then ($r.status | sweep_status) else null end)
      }
  ' 2>/dev/null); then
    sweeps_out_ndjson=""
    sweeps_available=0
    orca_failed=1
  fi
fi

linear_ndjson=""
needs_ndjson=""
forge_ndjson=""
linear_failed=0
forge_failed=0
forge_lookups=""
linear_lookups=""

parse_linear_issue() { # FILE KEY
  jq -c --arg key "$2" '
    def clean_title:
      if type == "string" then
        (gsub("[[:cntrl:]]+"; " ") | .[0:200]) as $t
        | if ($t | length) == 0 then null else $t end
      else null end;
    def clean_url: if type == "string" and test("^https://linear\\.app/[A-Za-z0-9._~%/-]+$") then . else null end;
    def label_name: if type == "object" then (.name // "") else . end;
    if type != "object" then error("bad")
    elif ((.result.issue? // null) | type) != "object" then error("issue")
    elif (((.result.issue.identifier? // null) | type) != "string" or (.result.issue.identifier | length) == 0) then error("identifier")
    elif (.result.issue | has("labels") | not) or ((.result.issue.labels | type) != "array") then error("labels")
    else
      { key: $key,
        found: true,
        title: (.result.issue.title | clean_title),
        url: (.result.issue.url | clean_url),
        open: (if ((.result.issue.state? // null) | type) == "object" and ((.result.issue.state.type? // null) | type) == "string"
               then (((.result.issue.state.type | ascii_downcase) as $s |
                      if $s == "completed" or $s == "canceled" then false else true end))
               else null end),
        needsHuman: ([ .result.issue.labels[] | label_name ] | any(. == "needs-human"))
      }
    end
  ' "$1" 2>/dev/null
}

parse_needs_list() { # FILE
  jq -c --argjson policy "$policy_json" '
    def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
    def clean_title:
      if type == "string" then
        (gsub("[[:cntrl:]]+"; " ") | .[0:200]) as $t
        | if ($t | length) == 0 then null else $t end
      else null end;
    def clean_url: if type == "string" and test("^https://linear\\.app/[A-Za-z0-9._~%/-]+$") then . else null end;
    def project_name:
      if type == "object" then (if (.name | type) == "string" then .name else null end)
      elif type == "string" then .
      else null end;
    if type != "object" or ((.result.issues? // null) | type) != "array" then error("issues")
    else
      (($policy.linear // {}) | if type == "object" then . else {} end) as $lin
      | ($lin.projects // [] | if type == "array" then . else [] end) as $projects
      | ($lin.excludedProjects // [] | if type == "array" then . else [] end) as $excluded
      | .result.issues[]
      | select(type == "object")
      | (.identifier // null) as $id
      | select(($id | type) == "string" and ($id | test(KEY_RE)))
      | ((.project // null) | project_name) as $proj
      | select(($proj == null) or (($excluded | index($proj)) == null and ($projects | index($proj)) != null))
      | {issue: $id, title: (.title | clean_title), url: (.url | clean_url)}
    end
  ' "$1" 2>/dev/null
}

parse_prview() { # FILE KEY
  jq -c --arg key "$2" '
    def count: if (type == "number") and . == floor and . >= 0 then . else null end;
    if type != "object" or ((.state | type) != "string") or ((.isDraft | type) != "boolean") then error("shape")
    else
      (.additions | count) as $a
      | (.deletions | count) as $d
      | { key: $key, failed: false,
          state: (if .state == "merged" then "merged"
                  elif .state == "closed" then "closed"
                  elif .state == "open" then (if .isDraft then "draft" else "open" end)
                  else null end),
          additions: (if $a != null and $d != null then $a else null end),
          deletions: (if $a != null and $d != null then $d else null end) }
    end
  ' "$1" 2>/dev/null
}

parse_prchecks() { # FILE KEY
  jq -c --arg key "$2" '
    if type != "array" then error("shape")
    elif (all(.[]; (type == "object") and ((.state | type) == "string")
              and (.state as $s | ["pass","fail","pending","other"] | index($s) != null))) | not then error("shape")
    else
      { key: $key, failed: false,
        checks: (if length == 0 then "none"
                 elif any(.[]; .state == "fail") then "failing"
                 elif any(.[]; .state == "pending" or .state == "other") then "pending"
                 elif all(.[]; .state == "pass") then "passing"
                 else null end) }
    end
  ' "$1" 2>/dev/null
}

if [ "$REMOTE" = 1 ]; then
  [ "$forge_load_failed" = 1 ] && forge_failed=1

  if [ -n "$claims_ndjson" ]; then
    linear_lookups=$(printf '%s' "$claims_ndjson" | jq -nr '
      def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
      def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
      def ts: if (type == "string") and test(TS) then . else null end;
      reduce inputs as $r ({seen: {}, list: []};
        if .seen[$r.key] then . else .seen[$r.key] = true | .list += [$r] end
      )
      | .list
      | map(
          . as $rec
          | ($rec.state // {}) as $s
          | ([ $s.heartbeatAt, $s.stageStartedAt, $s.updatedAt, $s.startedAt, $s.reviewRouteAt ] | map(ts) | map(select(. != null))) as $tsl
          | { key: $rec.key,
              stage: (if ($s.stage | type) == "string" then $s.stage else null end),
              lastProgressAt: (if ($tsl | length) > 0 then ($tsl | sort | last) else null end) }
        )
      | map(select((.key | type) == "string" and (.key | test(KEY_RE))))
      | (map(select(.stage != "done" and .stage != "released")) | sort_by(.lastProgressAt // "") | reverse) as $active
      | (map(select(.stage == "done" or .stage == "released")) | sort_by(.lastProgressAt // "") | reverse) as $rest
      | ($active + $rest)[]
      | .key
    ' 2>/dev/null) || linear_lookups=""
  fi

  if [ -n "$claims_ndjson" ] && [ "$policy_json" != "null" ]; then
    forge_lookups=$(printf '%s' "$claims_ndjson" | jq -nr --argjson policy "$policy_json" '
      def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
      def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
      def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
      def ts: if (type == "string") and test(TS) then . else null end;
      def int_or_null: if (type == "number") and . == floor then . else null end;
      def nonempty_str: if (type == "string") and length > 0 then . else null end;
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
      ($policy.repositories | if type == "object" then . else {} end) as $rd
      | ($rd | to_entries | map(
          .key as $name
          | (.value | if type == "object" then . else {} end) as $v
          | repo_forge($v) as $forge
          | { name: (if ($name | type) == "string" then $name else "" end),
              slug: repo_slug($v),
              forge: $forge,
              _github: (($v.github // null) | if (type == "string") and length > 0 then . else null end),
              _gitlab_url: (if $forge == "gitlab" then repo_url($v; "gitlab") else null end) }
        )) as $repos
      | (($policy.linear // {}) | if type == "object" then . else {} end) as $lin
      | ($lin.projects) as $projects_raw
      | (if ($projects_raw | type) == "array" then ($projects_raw[0] // null) else null end) as $first_project
      | reduce inputs as $r ({seen: {}, list: []};
          if .seen[$r.key] then . else .seen[$r.key] = true | .list += [$r] end
        )
      | .list
      | map(
          . as $rec
          | ($rec.state // {}) as $s
          | (if $rec.origin == "new" then
                (($repos | map(select(.slug != null and .slug == ($rec.repo_slug // null))) | .[0])
                 // ($repos | map(select(.name == ($rec.repo_name // null))) | .[0]))
             else
                ($s.repo | nonempty_str) as $rp
                | if $rp != null then
                    ($repos | map(select(if .forge == "gitlab" then ._gitlab_url == $rp else ._github == $rp end)) | .[0])
                  else
                    ($repos | map(select($first_project != null and .name == $first_project)) | .[0])
                  end
             end) as $repo
          | ($repo // {}) as $rr
          | ([ $s.heartbeatAt, $s.stageStartedAt, $s.updatedAt, $s.startedAt, $s.reviewRouteAt ] | map(ts) | map(select(. != null))) as $tsl
          | { key: $rec.key,
              stage: (if ($s.stage | type) == "string" then $s.stage else null end),
              lastProgressAt: (if ($tsl | length) > 0 then ($tsl | sort | last) else null end),
              prNumber: ($s.prNumber | int_or_null),
              forge: ($rr.forge // null),
              repo_id: ($rr._github // null),
              need_head: ((($s.stage // "") == "review") and ($s.reviewApproved == true)) }
        )
      | map(select((.key | type) == "string" and (.key | test(KEY_RE))
                   and .prNumber != null and .forge == "github"
                   and (.repo_id | type) == "string" and (.repo_id | test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"))))
      | (map(select(.stage != "done" and .stage != "released")) | sort_by(.lastProgressAt // "") | reverse) as $active
      | (map(select(.stage == "done" or .stage == "released")) | sort_by(.lastProgressAt // "") | reverse) as $rest
      | ($active + $rest)[]
      | [.key, .repo_id, (.prNumber | tostring), (if .need_head then "1" else "0" end)] | @tsv
    ' 2>/dev/null) || forge_lookups=""
  fi

  teams_list=""
  if [ "$policy_json" != "null" ]; then
    teams_list=$(printf '%s' "$policy_json" | jq -r '
      ((.linear // {}) | if type == "object" then . else {} end) as $lin
      | ($lin.teams // [])
      | if type == "array" then .[0:5][] | select(type == "string" and length > 0) else empty end
    ' 2>/dev/null) || teams_list=""
  fi

  if [ -z "$ORCA_TMP" ]; then
    linear_failed=1
    forge_failed=1
  else
    JOB_PIDS=()
    JOB_KIND=()
    JOB_KEY=()
    JOB_FILE=()
    linear_lookup_n=0
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      [ "$linear_lookup_n" -lt "$MAX_LINEAR_LOOKUPS" ] || break
      linear_lookup_n=$((linear_lookup_n + 1))
      lfile="$ORCA_TMP/job_linear_${linear_lookup_n}.out"
      orca linear issue "$key" --json > "$lfile" 2>/dev/null &
      JOB_PIDS+=("$!")
      JOB_KIND+=("linear")
      JOB_KEY+=("$key")
      JOB_FILE+=("$lfile")
    done <<< "$linear_lookups"

    team_n=0
    while IFS= read -r team; do
      [ -n "$team" ] || continue
      [ "$team_n" -lt 5 ] || break
      team_n=$((team_n + 1))
      nfile="$ORCA_TMP/job_needs_${team_n}.out"
      orca linear list-issues --team "$team" --label needs-human --state open --limit 50 --json > "$nfile" 2>/dev/null &
      JOB_PIDS+=("$!")
      JOB_KIND+=("needs")
      JOB_KEY+=("$team")
      JOB_FILE+=("$nfile")
    done <<< "$teams_list"

    if [ "$forge_load_failed" = 0 ]; then
      forge_lookup_n=0
      while IFS=$'\t' read -r key repo_id num need_head; do
        [ -n "$key" ] || continue
        [ "$forge_lookup_n" -lt "$MAX_FORGE_LOOKUPS" ] || break
        forge_lookup_n=$((forge_lookup_n + 1))
        vfile="$ORCA_TMP/job_prview_${forge_lookup_n}.out"
        # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
        ( FORGE=github; cr_view "$repo_id" "$num" state,isDraft,additions,deletions ) > "$vfile" 2>/dev/null &
        JOB_PIDS+=("$!")
        JOB_KIND+=("prview")
        JOB_KEY+=("$key")
        JOB_FILE+=("$vfile")
        cfile="$ORCA_TMP/job_prchecks_${forge_lookup_n}.out"
        # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
        ( FORGE=github; cr_checks "$repo_id" "$num" ) > "$cfile" 2>/dev/null &
        JOB_PIDS+=("$!")
        JOB_KIND+=("prchecks")
        JOB_KEY+=("$key")
        JOB_FILE+=("$cfile")
        if [ "$need_head" = "1" ]; then
          hfile="$ORCA_TMP/job_prhead_${forge_lookup_n}.out"
          # shellcheck disable=SC2034 # bin/forge.sh's cr_* functions read FORGE at call time
          ( FORGE=github; cr_view "$repo_id" "$num" headSha ) > "$hfile" 2>/dev/null &
          JOB_PIDS+=("$!")
          JOB_KIND+=("prhead")
          JOB_KEY+=("$key")
          JOB_FILE+=("$hfile")
        fi
      done <<< "$forge_lookups"
    fi

    wait_round "$REMOTE_TIMEOUT"

    forge_view_ndjson=""
    forge_checks_ndjson=""
    forge_head_ndjson=""
    for ((i = 0; i < ${#JOB_PIDS[@]}; i++)); do
      kind=${JOB_KIND[i]}
      key=${JOB_KEY[i]}
      file=${JOB_FILE[i]}
      case "$kind" in
        linear)
          row=""
          if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "$file" ]; then
            row=$(parse_linear_issue "$file" "$key") || row=""
          fi
          if [ -n "$row" ]; then
            linear_ndjson="${linear_ndjson}${row}"$'\n'
          else
            linear_failed=1
            linear_ndjson="${linear_ndjson}$(jq -nc --arg key "$key" '{key: $key, found: false, title: null, url: null, open: null, needsHuman: null}')"$'\n'
          fi
          ;;
        needs)
          if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "$file" ]; then
            if rows=$(parse_needs_list "$file"); then
              [ -z "$rows" ] || needs_ndjson="${needs_ndjson}${rows}"$'\n'
            else
              linear_failed=1
            fi
          else
            linear_failed=1
          fi
          ;;
        prview)
          row=""
          if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "$file" ]; then
            row=$(parse_prview "$file" "$key") || row=""
          fi
          if [ -z "$row" ]; then
            forge_failed=1
            row=$(jq -nc --arg key "$key" '{key: $key, failed: true, state: null, additions: null, deletions: null}')
          fi
          forge_view_ndjson="${forge_view_ndjson}${row}"$'\n'
          ;;
        prchecks)
          row=""
          if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "$file" ]; then
            row=$(parse_prchecks "$file" "$key") || row=""
          fi
          if [ -z "$row" ]; then
            forge_failed=1
            row=$(jq -nc --arg key "$key" '{key: $key, failed: true, checks: null}')
          fi
          forge_checks_ndjson="${forge_checks_ndjson}${row}"$'\n'
          ;;
        prhead)
          row=""
          if [ "${JOB_STATUS[i]}" = "0" ] && [ -s "$file" ]; then
            row=$(jq -c --arg key "$key" '
              if type == "object" and ((.headSha | type) == "string") and (.headSha | length) > 0
              then {key: $key, failed: false, head: .headSha}
              else {key: $key, failed: true, head: null} end
            ' "$file" 2>/dev/null) || row=""
          fi
          if [ -z "$row" ]; then
            forge_failed=1
            row=$(jq -nc --arg key "$key" '{key: $key, failed: true, head: null}')
          elif printf '%s' "$row" | jq -e '.failed == true' >/dev/null 2>&1; then
            forge_failed=1
          fi
          forge_head_ndjson="${forge_head_ndjson}${row}"$'\n'
          ;;
      esac
    done

    if [ -n "$forge_lookups" ] && [ "$forge_load_failed" = 0 ]; then
      printf '%s' "$forge_view_ndjson" > "$ORCA_TMP/forge_view.ndjson"
      printf '%s' "$forge_checks_ndjson" > "$ORCA_TMP/forge_checks.ndjson"
      printf '%s' "$forge_head_ndjson" > "$ORCA_TMP/forge_head.ndjson"
      if ! forge_ndjson=$(printf '%s\n' "$forge_lookups" | jq -Rc \
        --slurpfile view "$ORCA_TMP/forge_view.ndjson" \
        --slurpfile checks "$ORCA_TMP/forge_checks.ndjson" \
        --slurpfile heads "$ORCA_TMP/forge_head.ndjson" '
          split("\t")[0] as $key
          | select($key != "")
          | (($view | map(select(.key == $key)) | .[0]) // null) as $v
          | (($checks | map(select(.key == $key)) | .[0]) // null) as $c
          | (($heads | map(select(.key == $key)) | .[0]) // null) as $h
          | { key: $key,
              failed: ((if $v != null then $v.failed else true end) or (if $c != null then $c.failed else true end)
                       or (if $h != null then $h.failed else false end)),
              state: (if $v != null then ($v.state // null) else null end),
              checks: (if $c != null then ($c.checks // null) else null end),
              head: (if $h != null then ($h.head // null) else null end),
              additions: (if $v != null and $v.additions != null then $v.additions else null end),
              deletions: (if $v != null and $v.deletions != null then $v.deletions else null end) }
        ' 2>/dev/null); then
        forge_ndjson=""
        forge_failed=1
      fi
    fi
  fi
fi

linear_failed_json=false
[ "$linear_failed" = 1 ] && linear_failed_json=true
forge_failed_json=false
[ "$forge_failed" = 1 ] && forge_failed_json=true
orca_failed_json=false
[ "$orca_failed" = 1 ] && orca_failed_json=true
sweeps_available_json=false
[ "$sweeps_available" = 1 ] && sweeps_available_json=true
if [ -n "$questions_worker_pid" ]; then
  wait "$questions_worker_pid" 2>/dev/null || true
  if [ -f "$ORCA_TMP/questions_state" ]; then
    qstate=$(cat "$ORCA_TMP/questions_state" 2>/dev/null) || qstate=""
    IFS=$'\t' read -r questions_failed questions_bot_id <<< "$qstate"
  fi
fi
questions_failed_json=false
[ "$questions_failed" = 1 ] && questions_failed_json=true
questions_cards_ndjson=""
if [ -n "$questions_cards_file" ] && [ -f "$questions_cards_file" ]; then
  questions_cards_ndjson=$(cat "$questions_cards_file" 2>/dev/null) || questions_cards_ndjson=""
fi
questions_times_ndjson=""
if [ -n "$questions_times_file" ] && [ -f "$questions_times_file" ]; then
  questions_times_ndjson=$(cat "$questions_times_file" 2>/dev/null) || questions_times_ndjson=""
fi

if [ "$questions_failed" = 0 ] && [ -n "$ORCA_TMP" ] && [ -n "$questions_ids_file" ] && [ -f "$questions_cards_file" ]; then
  {
    qid_dir="$ORCA_TMP/question_ids"
    if mkdir -p "$qid_dir"; then
      qid_lines="$qid_dir/lines"
      if jq -sr "$Q_JQ_DEFS"'
        to_entries[]
        | select((.value | type) == "object")
        | . as $card
        | ($card.value | q_raw_asks) as $asks
        | if ($asks | type) == "array" then
            $asks | to_entries[]
            | . as $ae
            | (($card.key | tostring) + ":" + ($ae.key | tostring)) as $key
            | ([ $card.value.uid, $card.value.question.eventId, $ae.key, $ae.value.question, $ae.value.choices, $ae.value.multiple ] | tojson) as $canon
            | "\($key) \($canon)"
          else empty end
      ' "$questions_cards_file" > "$qid_lines"; then
        q_ok=1
        q_n=0
        : > "$qid_dir/keymap"
        while IFS=' ' read -r qkey qcanon; do
          [ -n "$qkey" ] || continue
          q_n=$((q_n + 1))
          if ! printf '%s' "$qcanon" > "$qid_dir/$q_n"; then q_ok=0; break; fi
          if ! printf '%s\t%s\n' "$q_n" "$qkey" >> "$qid_dir/keymap"; then q_ok=0; break; fi
        done < "$qid_lines"
        if [ "$q_ok" = 1 ] && [ "$q_n" -gt 0 ] && shasum -a 256 "$qid_dir"/[0-9]* > "$qid_dir/sums"; then
          q_keys=()
          while IFS=$'\t' read -r qn qkey; do
            [ -n "$qn" ] || continue
            q_keys[$qn]="$qkey"
          done < "$qid_dir/keymap"
          while read -r qhash qpath; do
            [ -n "$qhash" ] || continue
            qn=${qpath##*/}
            case "$qn" in ''|*[!0-9]*) continue;; esac
            qkey=${q_keys[$qn]:-}
            [ -n "$qkey" ] || continue
            case "$qhash" in *[!0-9a-f]*) continue;; esac
            [ "${#qhash}" -ge 32 ] || continue
            qid=${qhash:0:32}
            printf '{"key":"%s","id":"%s"}\n' "$qkey" "$qid" >> "$questions_ids_file"
          done < "$qid_dir/sums"
        fi
      fi
    fi
  } 2>/dev/null
fi
questions_ids_ndjson=""
if [ -n "$questions_ids_file" ] && [ -f "$questions_ids_file" ]; then
  questions_ids_ndjson=$(cat "$questions_ids_file" 2>/dev/null) || questions_ids_ndjson=""
fi

# mergeLine: read the merge queue and the merge-queue lock holder without writing anything.
# Rows carry status, issue, repository, pr, waitingSince and an internal _waitingFallback flag.
# The final jq assigns place from row order and fills a missing repository and claim time.
_merge_line_turn_ready() { # ISSUE PR [REPOSITORY_SLUG]
  local issue=$1 pr=$2 lock_slug=${3:-} f="$SF/state/merge-queue/turns" out
  [ -f "$f" ] && [ -r "$f" ] || return 0
  out=$(jq -R -s -r --arg issue "$issue" --argjson pr "$pr" \
    --arg lock_slug "$lock_slug" --argjson policy "$policy_json" \
    --slurpfile claims_in <(printf '%s' "$claims_ndjson") '
    def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
    def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
    def int_or_null: if (type == "number") and . == floor then . else null end;
    def nonempty_str: if (type == "string") and length > 0 then . else null end;
    def repo_slug($v):
      ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
        | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
      | if (type == "string") and length > 0 and test(SLUG) then . else null end;
    def repo_forge($v):
      ($v.forge // "github") | if (type == "string") and length > 0 then . else null end;
    def repo_url($v; $forge):
      if $forge == "gitlab" then
        (($v.host // "gitlab.com") | if type == "string" then . else "" end) as $h
        | (($v.project // "") | if type == "string" then . else "" end) as $prj
        | if ($h | test("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$")) and ($prj | test("^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$"))
          then "https://" + $h + "/" + $prj else null end
      elif $forge == "github" then
        (($v.github // "") | if type == "string" then . else "" end) as $g
        | if $g | test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$") then "https://github.com/" + $g else null end
      else null end;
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
    ($policy // {}) as $p
    | (if ($policy != null) and (($p.repositories | type) == "object") then
        [ $p.repositories | to_entries[] |
          (.key) as $name
          | (.value | if type == "object" then . else {} end) as $v
          | repo_forge($v) as $forge
          | { name: (if ($name | type) == "string" then $name else "" end),
              slug: repo_slug($v),
              forge: $forge,
              _github: (($v.github // null) | if (type == "string") and length > 0 then . else null end),
              _gitlab_url: (if $forge == "gitlab" then repo_url($v; "gitlab") else null end) }
        ]
      else [] end) as $repos
    | ((($p.linear // {}) | if type == "object" then . else {} end).projects) as $projects_raw
    | (if ($projects_raw | type) == "array" then ($projects_raw[0] // null) else null end) as $first_project
    | [ $repos[].slug | select(. != null) ] as $configured_slugs
    | [ $claims_in[] | . as $rec
        | ($rec.state // {}) as $s
        | select(($rec.key == $issue) and (($s.prNumber | int_or_null) == $pr))
        | (if $rec.origin == "new" then find_repo_new($repos; $rec)
           else find_repo_old($repos; $first_project; $s) end) as $repo
        | (($repo // {}).slug // null)
      ] as $claim_repos
    | (if $lock_slug != "" then [$lock_slug]
       elif ($claim_repos | length) == 1 and ($claim_repos[0] != null) then [$claim_repos[0]]
       else $configured_slugs end) as $candidate_slugs
    | split("\n") | map(select(length > 0)) as $lines
    | if ($lines | length) == 0 then empty
      elif ($lines | all(. as $l | try ((fromjson) as $t
          | ($t | type) == "object" and ($t.seq | type) == "number"
            and ($t.id | type) == "string" and ($t.pr | type) == "number"
            and ($t.readySince | type) == "string" and ($t.readySince | test(TS)))
          catch false) | not)
      then empty
      else
        ($pr | tostring) as $ps
        | [ $lines[] | fromjson
            | select(.pr == $pr)
            | select((.id | endswith("-" + $ps)) and ((.id | length) > (($ps | length) + 1)))
            | { seq: .seq, readySince: .readySince,
                slug: .id[0 : ((.id | length) - ($ps | length) - 1)] }
            | . as $t
            | select(($candidate_slugs | index($t.slug)) != null) ]
        | ([ .[].slug ] | unique) as $hits
        | if ($hits | length) == 1 then (sort_by(.seq) | last | .readySince)
          else empty end
      end
  ' "$f" 2>/dev/null) || out=""
  printf '%s\n' "$out"
}

# _merge_line_claim_repo ISSUE PR: print the repository slug of the single claim matching ISSUE and PR,
# or nothing when no claim matches, more than one matches, or that claim's repository is unknown.
_merge_line_claim_repo() { # ISSUE PR
  local issue=$1 pr=$2 out
  out=$(jq -r -n --arg issue "$issue" --argjson pr "$pr" \
    --argjson policy "$policy_json" \
    --slurpfile claims_in <(printf '%s' "$claims_ndjson") '
    def int_or_null: if (type == "number") and . == floor then . else null end;
    def nonempty_str: if (type == "string") and length > 0 then . else null end;
    def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
    def repo_slug($v):
      ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
        | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
      | if (type == "string") and length > 0 and test(SLUG) then . else null end;
    def repo_forge($v):
      ($v.forge // "github") | if (type == "string") and length > 0 then . else null end;
    def repo_url($v; $forge):
      if $forge == "gitlab" then
        (($v.host // "gitlab.com") | if type == "string" then . else "" end) as $h
        | (($v.project // "") | if type == "string" then . else "" end) as $prj
        | if ($h | test("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$")) and ($prj | test("^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$"))
          then "https://" + $h + "/" + $prj else null end
      elif $forge == "github" then
        (($v.github // "") | if type == "string" then . else "" end) as $g
        | if $g | test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$") then "https://github.com/" + $g else null end
      else null end;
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
    ($policy // {}) as $p
    | (if ($policy != null) and (($p.repositories | type) == "object") then
        [ $p.repositories | to_entries[] |
          (.key) as $name
          | (.value | if type == "object" then . else {} end) as $v
          | repo_forge($v) as $forge
          | { name: (if ($name | type) == "string" then $name else "" end),
              slug: repo_slug($v),
              forge: $forge,
              _github: (($v.github // null) | if (type == "string") and length > 0 then . else null end),
              _gitlab_url: (if $forge == "gitlab" then repo_url($v; "gitlab") else null end) }
        ]
      else [] end) as $repos
    | ((($p.linear // {}) | if type == "object" then . else {} end).projects) as $projects_raw
    | (if ($projects_raw | type) == "array" then ($projects_raw[0] // null) else null end) as $first_project
    | [ $claims_in[] | . as $rec
        | ($rec.state // {}) as $s
        | select(($rec.key == $issue) and (($s.prNumber | int_or_null) == $pr))
        | (if $rec.origin == "new" then find_repo_new($repos; $rec)
           else find_repo_old($repos; $first_project; $s) end) as $repo
        | (($repo // {}).slug // null)
      ] as $claim_repos
    | if ($claim_repos | length) == 1 and ($claim_repos[0] != null) then $claim_repos[0] else empty end
  ' 2>/dev/null) || out=""
  printf '%s\n' "$out"
}

# _ml_read_holders: print a compact JSON array of the live merge-queue lock holders, one per lock directory,
# each with its lock repository slug in lock_repo (null for the legacy shared merge-queue directory). Returns
# non-zero when state/, state/locks or a lock directory cannot be read or a lock holder cannot be parsed.
_ml_read_holders() {
  local locks="$SF/state/locks" d name slug h rc rows=()
  if [ -e "$SF/state" ] && { [ ! -d "$SF/state" ] || [ ! -r "$SF/state" ] || [ ! -x "$SF/state" ]; }; then
    return 1
  fi
  if [ -e "$locks" ] && { [ ! -d "$locks" ] || [ ! -r "$locks" ] || [ ! -x "$locks" ]; }; then
    return 1
  fi
  if [ -d "$locks" ]; then
    for d in "$locks"/merge-queue "$locks"/merge-queue-*; do
      [ -e "$d" ] || continue
      name=${d##*/}
      if [ "$name" = "merge-queue" ]; then
        slug=""
      else
        slug=${name#merge-queue-}
        [[ "$slug" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || return 1
      fi
      h=$(mq_lock_holder "$slug" 2>/dev/null); rc=$?
      case "$rc" in
        0)
          rows+=("$(printf '%s' "$h" | jq -c --arg lock "$slug" \
            '. + {lock_repo: (if $lock == "" then null else $lock end)}' 2>/dev/null)") || return 1
          ;;
        1) ;;
        *) return 1;;
      esac
    done
  fi
  if [ ${#rows[@]} -eq 0 ]; then
    printf '[]\n'
  else
    printf '%s\n' "${rows[@]}" | jq -sc '.'
  fi
}

# Returns 0 on success (sets merge_line_json), 2 when a lock holder changed and the read must
# start over, 3 when an entry is malformed or liveness is unknown, and 1 for another failure.
_merge_line_attempt() {
  local qdir="$SF/state/merge-queue"
  local holders_before holders_after
  holders_before=$(_ml_read_holders 2>/dev/null)
  [ $? = 0 ] || return 1

  local e_id e_key e_pr e_pid e_status e_ready e_slug e_repo
  e_id=(); e_key=(); e_pr=(); e_pid=(); e_status=(); e_ready=(); e_slug=(); e_repo=()
  local f id json parsed vkey vpr vpid vstatus vready vrepo vslug
  if [ -e "$SF/state" ] && { [ ! -d "$SF/state" ] || [ ! -r "$SF/state" ] || [ ! -x "$SF/state" ]; }; then
    return 1
  fi
  if [ -e "$qdir" ]; then
    if [ ! -d "$qdir" ] || [ ! -r "$qdir" ] || [ ! -x "$qdir" ]; then return 1; fi
    for f in "$qdir"/*.json; do
      [ -e "$f" ] || continue
      id=${f##*/}
      id=${id%.json}
      if [ ! -r "$f" ]; then
        [ -e "$f" ] || continue
        return 3
      fi
      json=$(cat "$f" 2>/dev/null) || { [ -e "$f" ] || continue; return 3; }
      if ! parsed=$(printf '%s' "$json" | jq -re --arg id "$id" '
        def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
        def KEY_RE: "^[A-Za-z0-9]+-[0-9]+$";
        def SLUG: "^[A-Za-z0-9_][A-Za-z0-9_.-]*$";
        if type != "object" then error("entry")
        elif ((.id | type) != "string") or (.id != $id) then error("id")
        elif ((.key | type) != "string") or (.key | test(KEY_RE) | not) then error("key")
        elif ((.pr | type) != "number") or (.pr != (.pr | floor)) or (.pr < 1) then error("pr")
        elif ((.pid | type) != "number") or (.pid != (.pid | floor)) or (.pid < 1) then error("pid")
        elif ((.status | type) != "string") or (.status != "waiting" and .status != "merging") then error("status")
        elif ((.pr | tostring) as $prs
              | ((.id | endswith("-" + $prs)) | not)
                or ((.id | length) <= (($prs | length) + 1))
                or ((.id[0 : ((.id | length) - ($prs | length) - 1)] | test(SLUG)) | not))
          then error("id")
        else
          [
            .key,
            (.pr | tostring),
            (.pid | tostring),
            .status,
            (if ((.readySince | type) == "string") and (.readySince | test(TS)) then .readySince else "-" end),
            (if ((.repo | type) == "string") and (.repo | test("^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$")) then .repo else "-" end)
          ] | @tsv
        end
      ' 2>/dev/null); then
        [ -e "$f" ] || continue
        return 3
      fi
      IFS=$'\t' read -r vkey vpr vpid vstatus vready vrepo <<< "$parsed"
      [ "$vready" = "-" ] && vready=""
      [ "$vrepo" = "-" ] && vrepo=""
      vslug=${id%-$vpr}
      e_id+=("$id")
      e_key+=("$vkey")
      e_pr+=("$vpr")
      e_pid+=("$vpid")
      e_status+=("$vstatus")
      e_ready+=("$vready")
      e_slug+=("$vslug")
      e_repo+=("$vrepo")
    done
  fi

  local h_lock=() h_issue=() h_pr=() h_pid=() h_active=() h_idx=() h_group=()
  local hl hi hp hpid hrc hfields k i j s
  if [ "$holders_before" != "[]" ]; then
    hfields=$(printf '%s' "$holders_before" | jq -r '.[] | [(.lock_repo // "-"), .issue, (.pr | tostring), (.pid | tostring)] | @tsv' 2>/dev/null) || return 1
    while IFS=$'\t' read -r hl hi hp hpid; do
      [ -n "$hi" ] || continue
      [ "$hl" = "-" ] && hl=""
      if ! [[ "$hp" =~ ^[0-9]+$ ]] || ! [[ "$hpid" =~ ^[1-9][0-9]*$ ]]; then
        return 1
      fi
      _mq_process_alive "$hpid" "$hi" "$hp"
      hrc=$?
      if [ "$hrc" = 2 ]; then return 3; fi
      h_lock+=("$hl")
      h_issue+=("$hi")
      h_pr+=("$hp")
      h_pid+=("$hpid")
      h_idx+=("-1")
      if [ "$hrc" = 0 ]; then h_active+=(1); else h_active+=(0); fi
    done <<< "$hfields"
  fi

  for ((k = 0; k < ${#h_issue[@]}; k++)); do
    [ "${h_active[$k]}" = 1 ] || continue
    for ((i = 0; i < ${#e_id[@]}; i++)); do
      [ "${e_key[$i]}" = "${h_issue[$k]}" ] || continue
      [ "${e_pr[$i]}" = "${h_pr[$k]}" ] || continue
      [ "${e_pid[$i]}" = "${h_pid[$k]}" ] || continue
      if [ -n "${h_lock[$k]}" ] && [ "${e_slug[$i]}" != "${h_lock[$k]}" ]; then continue; fi
      h_idx[$k]=$i
      break
    done
    if [ -n "${h_lock[$k]}" ]; then
      h_group[$k]="${h_lock[$k]}"
    elif [ "${h_idx[$k]}" != "-1" ]; then
      h_group[$k]="${e_slug[${h_idx[$k]}]}"
    else
      h_group[$k]=$(_merge_line_claim_repo "${h_issue[$k]}" "${h_pr[$k]}")
    fi
  done

  local w_ok=() alive_rc is_holder
  for ((i = 0; i < ${#e_id[@]}; i++)); do
    w_ok+=(0)
    [ "${e_status[$i]}" = "waiting" ] || continue
    is_holder=0
    for ((k = 0; k < ${#h_issue[@]}; k++)); do
      if [ "${h_active[$k]}" = 1 ] && [ "${h_idx[$k]}" = "$i" ]; then is_holder=1; break; fi
    done
    [ "$is_holder" = 0 ] || continue
    mq_entry_alive "${e_id[$i]}" 2>/dev/null
    alive_rc=$?
    if [ "$alive_rc" = 2 ]; then
      [ -e "$qdir/${e_id[$i]}.json" ] || continue
      return 3
    fi
    [ "$alive_rc" = 0 ] && w_ok[$i]=1
  done

  local slugs=() found sorted_slugs
  for ((i = 0; i < ${#e_id[@]}; i++)); do
    [ "${w_ok[$i]}" = 1 ] || continue
    s="${e_slug[$i]}"
    found=0
    for ((j = 0; j < ${#slugs[@]}; j++)); do
      if [ "${slugs[$j]}" = "$s" ]; then found=1; break; fi
    done
    [ "$found" = 1 ] || slugs+=("$s")
  done
  for ((k = 0; k < ${#h_issue[@]}; k++)); do
    [ "${h_active[$k]}" = 1 ] || continue
    s="${h_group[$k]}"
    found=0
    for ((j = 0; j < ${#slugs[@]}; j++)); do
      if [ "${slugs[$j]}" = "$s" ]; then found=1; break; fi
    done
    [ "$found" = 1 ] || slugs+=("$s")
  done
  if [ ${#slugs[@]} -gt 0 ]; then
    sorted_slugs=$(printf '%s\n' "${slugs[@]}" | LC_ALL=C sort)
    slugs=()
    while IFS= read -r s; do
      slugs+=("$s")
    done <<< "$sorted_slugs"
  fi

  local rows=() row ready repo fallback sidx place ordered wid w_ids=() repo_full g
  for g in ${slugs[@]+"${slugs[@]}"}; do
    place=0
    for ((k = 0; k < ${#h_issue[@]}; k++)); do
      [ "${h_active[$k]}" = 1 ] || continue
      [ "${h_group[$k]}" = "$g" ] || continue
      place=$((place + 1))
      fallback=false
      if [ "${h_idx[$k]}" != "-1" ]; then
        i=${h_idx[$k]}
        ready="${e_ready[$i]}"
        repo="${h_group[$k]}"
      else
        ready=$(_merge_line_turn_ready "${h_issue[$k]}" "${h_pr[$k]}" "${h_lock[$k]}")
        [ -n "$ready" ] || fallback=true
        repo="${h_group[$k]}"
      fi
      row=$(jq -cn --arg status "merging" --arg issue "${h_issue[$k]}" --arg repository "$repo" \
        --argjson pr "${h_pr[$k]}" --arg ready "$ready" --argjson fallback "$fallback" \
        --argjson place "$place" '
        {status: $status, issue: $issue,
         repository: (if $repository == "" then null else $repository end),
         pr: $pr, waitingSince: (if $ready == "" then null else $ready end),
         _waitingFallback: $fallback, _place: $place}
      ' 2>/dev/null) || return 1
      rows+=("$row")
    done

    w_ids=()
    repo_full=""
    for ((i = 0; i < ${#e_id[@]}; i++)); do
      [ "${e_slug[$i]}" = "$g" ] || continue
      if [ -n "${e_repo[$i]}" ]; then repo_full="${e_repo[$i]}"; fi
      [ "${w_ok[$i]}" = 1 ] || continue
      w_ids+=("${e_id[$i]}")
    done
    ordered=""
    if [ ${#w_ids[@]} -gt 0 ]; then
      ordered=$(REPO_GH="$repo_full" mq_order "${w_ids[@]}" 2>/dev/null) || return 3
    fi
    while IFS= read -r wid; do
      [ -n "$wid" ] || continue
      sidx=-1
      for ((i = 0; i < ${#e_id[@]}; i++)); do
        if [ "${e_id[$i]}" = "$wid" ]; then sidx=$i; break; fi
      done
      [ "$sidx" -ge 0 ] || return 3
      place=$((place + 1))
      ready="${e_ready[$sidx]}"
      repo="${e_slug[$sidx]}"
      row=$(jq -cn --arg status "waiting" --arg issue "${e_key[$sidx]}" --arg repository "$repo" \
        --argjson pr "${e_pr[$sidx]}" --arg ready "$ready" --argjson place "$place" '
        {status: $status, issue: $issue, repository: $repository,
         pr: $pr, waitingSince: (if $ready == "" then null else $ready end),
         _waitingFallback: false, _place: $place}
      ' 2>/dev/null) || return 1
      rows+=("$row")
    done <<< "$ordered"
  done

  holders_after=$(_ml_read_holders 2>/dev/null)
  [ $? = 0 ] || return 1
  [ "$holders_after" = "$holders_before" ] || return 2

  if [ ${#rows[@]} -eq 0 ]; then
    merge_line_json="[]"
  else
    merge_line_json=$(printf '%s\n' "${rows[@]}" | jq -sc '.' 2>/dev/null) || return 1
  fi
  return 0
}

merge_line_json="null"
if [ -r "$STATUS_DIR/merge-queue.sh" ]; then
  POL="$POLICY_FILE"
  export POL
  export SF
  export FACTORY_READONLY=1
  if . "$STATUS_DIR/merge-queue.sh" 2>/dev/null; then
    ml_attempt=0
    ml_malformed_retries=0
    ml_ok=0
    while [ "$ml_attempt" -lt 3 ]; do
      ml_attempt=$((ml_attempt + 1))
      _merge_line_attempt
      ml_rc=$?
      case "$ml_rc" in
        0) ml_ok=1; break;;
        2) continue;;
        3) ml_malformed_retries=$((ml_malformed_retries + 1))
           [ "$ml_malformed_retries" -lt 2 ] && continue
           break;;
        *) [ "$ml_attempt" -lt 2 ] && continue
           break;;
      esac
    done
    [ "$ml_ok" = 1 ] || merge_line_json="null"
  fi
fi

jq -n \
  --arg now "$NOW" \
  --argjson now_epoch "$NOW_EPOCH" \
  --argjson handover_grace "$HANDOVER_GRACE_SECONDS" \
  --argjson handover_slack "$HANDOVER_CLOCK_SLACK_SECONDS" \
  --argjson policy "$policy_json" \
  --argjson approve_script "$approve_script_json" \
  --argjson intake_pause "$intake_pause_json" \
  --arg template_commit "$template_commit" \
  --arg template_version "$template_version" \
  --arg home "$HOME" \
  --slurpfile claims_in <(printf '%s' "$claims_ndjson") \
  --slurpfile workers_in <(printf '%s' "$worker_ndjson") \
  --slurpfile workspaces_in <(printf '%s' "$workspace_ndjson") \
  --slurpfile sweeps_in <(printf '%s' "$sweeps_out_ndjson") \
  --slurpfile linear_in <(printf '%s' "$linear_ndjson") \
  --slurpfile needs_in <(printf '%s' "$needs_ndjson") \
  --slurpfile forge_in <(printf '%s' "$forge_ndjson") \
  --slurpfile local_heads_in <(printf '%s' "$local_head_ndjson") \
  --slurpfile questions_cards <(printf '%s' "$questions_cards_ndjson") \
  --slurpfile question_times <(printf '%s' "$questions_times_ndjson") \
  --slurpfile question_ids <(printf '%s' "$questions_ids_ndjson") \
  --slurpfile shipped_in <(printf '%s' "$shipped_json") \
  --argjson shipped_failed "$shipped_failed_json" \
  --argjson sweeps_available "$sweeps_available_json" \
  --argjson remote "$REMOTE_JSON" \
  --argjson linear_failed "$linear_failed_json" \
  --argjson forge_failed "$forge_failed_json" \
  --argjson log_lines "$log_lines_json" \
  --argjson log_failed "$log_failed_json" \
  --argjson claims_failed "$claims_failed_json" \
  --argjson orca_failed "$orca_failed_json" \
  --argjson questions_failed "$questions_failed_json" \
  --arg questions_bot_id "$questions_bot_id" \
  --argjson merge_line "$merge_line_json" \
  "$Q_JQ_DEFS"'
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
def strip_paths($home):
  gsub("/Users/\\S+"; "")
  | (if ($home | length) > 0 then split($home) | join("") else . end);
def iso_of: if . == null then null else (try todateiso8601 catch null) end;
def ms_iso: if (type == "number") and . >= 0 then (try ((. / 1000) | floor | todateiso8601) catch null) else null end;
def pos_int_or_null: if (type == "number") and . == floor and . >= 1 then . else null end;
def q_regex_escape: gsub("(?<c>[\\\\.^$|?*+(){}\\[\\]])"; "\\" + .c);
def q_path_giveback:
  def closes_unopened($open; $close):
    endswith($close) and ((split($close) | length) > (split($open) | length));
  def walk_back($acc):
    ((capture("(?<t>[.,;:!?]+)$") | .t) // null) as $t
    | if $t != null then .[:-($t | length)] | walk_back($t + $acc)
      elif closes_unopened("("; ")") or closes_unopened("["; "]") or closes_unopened("{"; "}")
      then .[-1:] as $c | .[:-1] | walk_back($c + $acc)
      else $acc end;
  walk_back("");
def strip_question_paths($home):
  "(?:\\\\[ ]|[^\\s\"\u0027`<>/])" as $ch
  | "[\\p{Lu}0-9]\($ch)*(?<![.,;:!?)\\]}])" as $word
  | "(?:\($ch)*/|\($word)(?:[ ]\($word)){1,2}/)*\($ch)*" as $rest
  | "(?:Users|home|var|private|tmp|opt|etc|root|Volumes|Applications|usr|mnt|srv|Library|workspace)" as $roots
  | (if ($home | test("^/[^\\s/]")) then "|" + ($home | sub("/+$"; "") | q_regex_escape) else "" end) as $home_root
  | gsub("(?<p>(?:file://(?:localhost)?|(?<![A-Za-z0-9./])(?<![A-Za-z0-9./]_))(?:/\($roots)\($home_root))/\($rest))"; .p | q_path_giveback)
  | (if ($home | length) > 0 then split($home) | join("") else . end);
def clean_question_text($home; $max):
  if type == "string" then
    (gsub("[[:cntrl:]]+"; " ") | strip_question_paths($home) | .[0:$max])
  else "" end;
def clean_optional_question_text($home; $max):
  clean_question_text($home; $max) as $t
  | if ($t | length) == 0 then null else $t end;
def shipped_row($repos; $home):
  . as $r
  | ($r.additions | if (type == "number") and . == floor and . >= 0 then . else null end) as $a
  | ($r.deletions | if (type == "number") and . == floor and . >= 0 then . else null end) as $d
  | (if $a != null and $d != null then [$a, $d] else [null, null] end) as $counts
  | ($r.repository | if (type == "string") and length <= 64 and test(SLUG) then . else null end) as $rslug
  | ($repos // []) as $rs
  | ((if $rslug != null then ($rs | map(select(.slug == $rslug)) | .[0]) else null end)
     // (if ($r.project | type) == "string" then ($rs | map(select(.name == $r.project)) | .[0]) else null end)
     // null) as $match
  | ($r.url | if (type == "string") and test("^https://[^[:space:]]+$") then . else null end) as $rurl
  | {
      issue: $r.issue,
      title: ($r.title | clean_optional_question_text($home; 200)),
      repository: ($rslug // (if $match != null then ($match.slug // null) else null end)),
      pr: $r.pr,
      url: (if $rurl != null then $rurl
            elif $match != null and ($match.url // null) != null then
              $match.url + (if $match.forge == "gitlab" then "/-/merge_requests/" else "/pull/" end) + ($r.pr | tostring)
            else null end),
      mergedAt: $r.mergedAt,
      additions: $counts[0],
      deletions: $counts[1]
    };
def q_clean_limited($home; $max):
  (if type == "string" then (gsub("[[:cntrl:]]+"; " ") | strip_question_paths($home)) else "" end) as $clean
  | {value: ($clean[0:$max]), shortened: (($clean | length) > $max)};
def q_clean_optional_limited($home; $max):
  q_clean_limited($home; $max) as $r
  | {value: (if ($r.value | length) == 0 then null else $r.value end), shortened: $r.shortened};
def q_render_choice($home; $c):
  ($c.label | q_clean_optional_limited($home; 200)) as $l
  | ($c.detail | q_clean_optional_limited($home; 500)) as $d
  | {
      label: $l.value,
      detail: $d.value,
      recommended: ($c.recommended == true),
      shortened: ($l.shortened or $d.shortened)
    };
def q_render_ask($home; $id; $a):
  ($a.question | q_clean_optional_limited($home; 500)) as $t
  | {
      id: $id,
      text: $t.value,
      shortened: $t.shortened,
      choices: [ $a.choices[] | q_render_choice($home; .) ],
      multiple: ($a.multiple == true),
      freeText: true
    };
def q_ask_id($ids; $key):
  (($ids | map(select(type == "object" and .key == $key)) | .[0]) // null) as $r
  | if $r != null and ($r.id | type) == "string" and ($r.id | test("^[0-9a-f]{32}$")) then $r.id else null end;
def q_linear_key:
  if (type == "string") then
    (try (match("^https://linear\\.app/[A-Za-z0-9._~%-]+/issue/([A-Za-z0-9]+-[0-9]+)") | .captures[0].string) catch null)
  else null end;
def q_pr_ref:
  if (type == "string") then
    (try (
      if test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+$") then
        capture("^(?<owner>[A-Za-z0-9_.-]+)/(?<reponame>[A-Za-z0-9_.-]+)#(?<prnum>[0-9]+)$")
      elif test("^https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+") then
        capture("^https://github\\.com/(?<owner>[A-Za-z0-9_.-]+)/(?<reponame>[A-Za-z0-9_.-]+)/pull/(?<prnum>[0-9]+)")
      else null end
    ) catch null)
    | if . == null then null
      else {owner: (.owner | ascii_downcase), repo: (.reponame | ascii_downcase), num: (.prnum | tonumber)} end
  else null end;
def repo_id_parts:
  if (type == "string") and test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$") then
    (split("/") | {owner: (.[0] | ascii_downcase), repo: (.[1] | ascii_downcase)})
  elif (type == "string") and test("^https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/|$)") then
    (try (capture("^https://github\\.com/(?<owner>[A-Za-z0-9_.-]+)/(?<reponame>[A-Za-z0-9_.-]+)(/|$)")
      | {owner: (.owner | ascii_downcase), repo: (.reponame | ascii_downcase)}) catch null)
  else null end;
def q_dispatch_ref:
  if (type == "string") and test("^ctx_[A-Za-z0-9]{1,64}$") then . else null end;
def q_issue($item; $claims; $claims_failed):
  (($item.links // []) | if type == "array" then . else [] end) as $links
  | ([ $links[] | select(type == "object" and .kind == "url") | (.ref | q_linear_key) | select(. != null) ] | unique) as $lkeys
  | if ($lkeys | length) >= 1 then
      (if ($lkeys | length) == 1 then $lkeys[0] else null end)
    elif $claims_failed then null
    else
      ([ $links[] | select(type == "object" and .kind == "pr") | (.ref | q_pr_ref) | select(. != null)
         | . as $r
         | $claims[] | select(.pr == $r.num and .owner != null and .repo != null
             and .owner == $r.owner and .repo == $r.repo) | .key ] | unique) as $pkeys
      | if ($pkeys | length) >= 1 then
          (if ($pkeys | length) == 1 then $pkeys[0] else null end)
        else
          ([ $links[] | select(type == "object" and .kind == "dispatch") | (.ref | q_dispatch_ref) | select(. != null)
             | . as $r
             | $claims[] | select(.dispatch != null and .dispatch == $r) | .key ] | unique) as $dkeys
          | if ($dkeys | length) == 1 then $dkeys[0] else null end
        end
    end;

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
   ownerAction, attempts, clashRounds, skipped, startedAt, stageStartedAt, lastProgressAt, waitingSince,
   timeoutAt, blockedBy, review, pr, worker, workspace};

($policy != null) as $pok
| ($intake_pause |
    if type != "object" then null
    elif ((.owner | type) != "string") or ((.expiresAt | type) != "string") then null
    else
      (.expiresAt | ts | epoch_of) as $exp
      | if $exp != null and $exp > $now_epoch then
          {
            owner: (.owner | gsub("[[:cntrl:]]+"; " ") | strip_paths($home) | .[0:200]),
            reason: (if (.reason | type) == "string"
                     then (.reason | gsub("[[:cntrl:]]+"; " ") | strip_paths($home) | .[0:200]) as $r
                       | if ($r | length) == 0 then null else $r end
                     else null end),
            setAt: (.setAt | ts),
            expiresAt: (.expiresAt | ts)
          }
        else null end
    end) as $intake_pause_out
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
| (($l.maxRemediationAttempts // 3) as $m | if ($m | type) == "number" and $m == ($m | floor) and $m >= 1 then $m else 3 end) as $max_attempts
| (if ($l | has("maxClashRounds")) then ($l.maxClashRounds as $m | if ($m | type) == "number" and $m == ($m | floor) and $m >= 1 then $m else 10 end) else 10 end) as $max_clash
| (($routing.botReplyTimeoutMinutes // 10) as $t
   | if ($t | type) == "number" and $t == ($t | floor) and $t >= 3 and $t <= 30 then $t else 10 end) as $bot_timeout
| (($l.workerHardCapMinutes // 180) as $h
   | if ($h | type) == "number" and $h == ($h | floor) and $h >= 1 then $h else 180 end) as $worker_hard_cap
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
          _repo_name: (if $forge == "gitlab" then ($v.project // "") else ($v.github // "") end
            | if type == "string" then (split("/") | last // "") else "" end),
          _label: $approval_label,
          _cmd: approval_cmd($approval; $v; $forge)
        }
    ]
  else null end) as $repos
| (if $shipped_failed then null else (($shipped_in[0] // []) | map(shipped_row($repos; $home))) end) as $shipped_out
| ($linear_in | reduce .[] as $r ({}; if $r.found == true then .[$r.key] = $r else . end)) as $lmap
| ($needs_in | reduce .[] as $r ({}; .[$r.issue] = $r)) as $nmap
| ($forge_in | reduce .[] as $r ({}; .[$r.key] = $r)) as $pmap
| ($workers_in | reduce .[] as $w ({}; .[$w.key] = $w.live)) as $live_by_key
| ($workers_in | reduce .[] as $w ({}; .[$w.key] = $w.completedAt)) as $completed_by_key
| (reduce $claims_in[] as $rec ({seen: {}, list: []};
    if .seen[$rec.key] then .
    else .seen[$rec.key] = true | .list += [$rec]
    end
  )) as $deduped
| ($deduped.list | map(
    . as $rec
    | ($rec.state // {}) as $s
    | $rec.key as $key
    | ($lmap[$key] // null) as $lin
    | ($pmap[$key] // null) as $prinfo
    | (if ($live_by_key | has($key)) then $live_by_key[$key] else null end) as $live
    | ([ $local_heads_in[] | select(.key == $key) | .head ] | .[0] // null) as $local_head
    | ($s.reviewPostedHead | if (type == "string") and length > 0 and (length <= 128)
                              and test("^[A-Za-z0-9._-]+$") then . else null end) as $review_head
    | ($s.reviewPostedLocalHead | if (type == "string") and length > 0 and (length <= 128)
                              and test("^[A-Za-z0-9._-]+$") then . else null end) as $review_local_head
    | (if $prinfo != null and ($prinfo.head // null) != null then $prinfo.head
       elif $local_head != null and $review_head != null and $review_local_head != null
            and $local_head == $review_local_head and $local_head != $review_head
       then $review_head
       else $local_head end) as $cur_head
    | (if $s.reviewApproved != true then false
       elif $cur_head == null then true
       elif $review_head != null and $review_head == $cur_head then true
       else false end) as $review_fresh
    | (if $rec.origin == "new" then find_repo_new($repos; $rec)
       else find_repo_old($repos; $first_project; $s) end) as $repo
    | ($repo // {}) as $r
    | ($s.stage | slug_str) as $stage
    | (if $s.reviewRoute == "bot" or $s.reviewRoute == "worker-fallback" then $s.reviewRoute else null end) as $route
    | (if ($s.skipped | type) == "array" and ($s.skipped | all(.[]; type == "string"))
       then [$s.skipped[] | slug_str | select(. != null)] else null end) as $skipped
    | ($s.startedAt | ts) as $started
    | ($s.stageStartedAt | ts) as $stage_started
    | ([$s.heartbeatAt, $s.stageStartedAt, $s.updatedAt, $s.startedAt, $s.reviewRouteAt] | map(ts) | map(select(. != null))) as $ts_list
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
    | (($s.waitingForPr // null) != null) as $has_waiting_pr
    | (($s.waitingForIssue // null) != null) as $has_waiting_issue
    | (($has_pr or $has_issue or $has_blocker or $has_waiting_pr or $has_waiting_issue) | not) as $no_blockers
    | ($s.onHold == true) as $on_hold
    | ($stage == "awaiting-approval" or $stage == "done" or $stage == "released" or $on_hold) as $exempt
    | (if $exempt then {kind: "none", timeout: null, start: null, limit: null}
       elif $rw_active then {kind: "review", timeout: $rw, start: null, limit: null}
       elif $bot_wait then
         ($bot_sent | epoch_of) as $bs
         | ($s.botWorkingAt | ts | epoch_of) as $bw
         | (if $bw != null and $bs != null and $bw >= $bs then $worker_hard_cap
            elif $bot_timeout > $worker_hard_cap then $worker_hard_cap
            else $bot_timeout end) as $bot_limit
         | if $bs != null then {kind: "bot", timeout: ($bs + $bot_limit * 60), start: $bs, limit: $bot_limit}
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
    | (($stage == "qa") and (($s.draftOpen == true) or ($prinfo != null and ($prinfo.state // null) == "draft"))) as $draft_qa
    | ($stage == "triage" or $stage == "architect" or $stage == "spec" or $stage == "dev" or
       $stage == "qa" or $stage == "fix" or $stage == "idea-design" or $stage == "idea-criteria" or
       ($stage == "review" and $route != "bot")) as $worker_stage
    | ($stage == "claimed" or $stage == "ci-wait" or $stage == "pr-maintenance" or
       $stage == "merge-queue" or $stage == "merging" or
       ($stage == "review" and $route == "bot" and $has_bot_reply)) as $nonworker_working
    | (def handover_time:
         if . == null then null
         elif . > $now_epoch + $handover_slack then null
         elif . > $now_epoch then $now_epoch
         else . end;
       [ ($stage_started | epoch_of),
         ($completed_by_key[$key] | epoch_of),
         ($s.reviewRouteAt | epoch_of) ]
       | map(select(. != null))
       | map(handover_time)
       | map(select(. != null))
      ) as $change_times
    | (if ($change_times | length) > 0 then ($change_times | max) else null end) as $last_change
    | ($last_change != null and ($now_epoch - $last_change) <= $handover_grace) as $handing_over
    | (if $stage == "done" then {status: "done", reason: "stage is done"}
       elif $stage == "released" then
         (if ($linear_failed | not) and $lin != null and $lin.found == true and ($lin.open != null) then
            (if $lin.open == false then {status: "done", reason: "released, ticket closed"}
             elif $lin.needsHuman == true then {status: "needs-you-gave-up", reason: "released, ticket open with needs-human label"}
             else {status: "requeued", reason: "requeued, ticket open without needs-human label"} end)
          else {status: null, reason: null} end)
       elif $stage == "awaiting-approval" then {status: "needs-you-approve-merge", reason: "stage is awaiting-approval"}
       elif $on_hold and $no_blockers then {status: "needs-you-decision", reason: "on hold, no overlap or blocker recorded"}
       elif $on_hold and ($has_pr or $has_issue or $has_blocker)
         then {status: "waiting-other-work", reason: "on hold, overlap or blocker recorded"}
       elif $on_hold and ($has_waiting_pr or $has_waiting_issue)
         then {status: "waiting-other-work", reason: "on hold, waiting for a recorded pull request or ticket"}
       elif $rw_active then {status: "waiting-reviews", reason: "review wait still running"}
       elif $bot_wait and $deadline != null and $now_epoch < $deadline
         then {status: "waiting-reviews", reason: "bot review requested, no reply yet"}
       elif ($stage == "merge-queue" or $stage == "merging") and ($past | not)
         then {status: "merging", reason: (if $stage == "merge-queue" then "stage is merge-queue" else "stage is merging" end)}
       elif $stage == "review" and $review_fresh and $live != true and ($past | not)
         then {status: "merging", reason: "review approved, waiting for the tests or the merge queue"}
       elif $draft_qa and ($past | not) and ($live != false)
         then {status: "working", reason: "draft pull request open while QA runs"}
       elif $worker_stage and $live == false and $dl.kind != "ci" and ($past | not) and $handing_over
         then {status: "working", reason: "handing over to the next worker"}
       elif $worker_stage and $live == false and $dl.kind != "ci"
         then {status: "stuck", reason: "worker stage with no live worker"}
       elif $past then {status: "stuck", reason: "past the time limit"}
       elif $worker_stage and $dl.kind != "ci" and $live == null then {status: null, reason: null}
       elif $bot_wait then {status: null, reason: null}
       elif ($dl.kind == "ci" or $dl.kind == "stage") and $dl.start != null and $dl.limit != null and
            (($now_epoch - $dl.start) * 10 > $dl.limit * 60 * 7)
         then {status: "at-risk",
               reason: (if $dl.kind == "ci" then "past 70 percent of the CI wait limit"
                        else "past 70 percent of the stage time limit" end)}
       elif $nonworker_working or ($worker_stage and ($dl.kind == "ci" or $live == true))
         then {status: "working",
               reason: (if $live == true then "worker live" else "active claim, no earlier rule matched" end)}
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
             $st.status == "needs-you-decision" or $st.status == "needs-you-approve-merge" or
             ($st.status == "merging" and $st.reason == "review approved, waiting for the tests or the merge queue")))
         then $stage_started
       else null end) as $waiting_since
    | worker_role($stage; $route) as $role
    | (log_model($log_lines; $key) // policy_model($models; $idea_models; $stage; $role)) as $model
    | (if $s.kind == "idea" or $stage == "idea-design" or $stage == "idea-criteria" then null
       else ([$workspaces_in[] | select(.key == $key and .repo == ($r._repo_name // ""))] | .[0].name // null)
       end) as $ws_name
    | ($s.prNumber | int_or_null) as $pr_number
    | ([ $s.repo,
         (if $pr_number != null and $r.forge == "github" and ($r.url // null) != null
          then $r.url + "/pull/" + ($pr_number | tostring) else null end),
         ($r._github // null)
       ] | map(repo_id_parts) | map(select(. != null)) | .[0] // null) as $claim_repo
    | {
        issue: $key,
        title: (if $lin != null then ($lin.title // null) else null end),
        issueUrl: (if $lin != null then ($lin.url // null) else null end),
        kind: (if $s.kind == "idea" then "idea" else "impl" end),
        repository: ($r.slug // null),
        stage: $stage,
        status: $st.status,
        statusReason: $st.reason,
        needsOwner: $needs_owner,
        ownerAction: $owner_action,
        attempts: ($s.attempts | int_or_null),
        clashRounds: (if ($s | has("clashRounds")) then ($s.clashRounds | int_or_null) else 0 end),
        skipped: $skipped,
        startedAt: $started,
        stageStartedAt: $stage_started,
        lastProgressAt: $lp,
        waitingSince: $waiting_since,
        timeoutAt: ($deadline | iso_of),
        blockedBy: {
          pr: (($s.overlapPr | int_or_null) // (if $on_hold then ($s.waitingForPr | int_or_null) else null end)),
          issue: (($s.overlapIssue | key_str) // ($s.blockerIssue | key_str) // (if $on_hold then ($s.waitingForIssue | key_str) else null end))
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
          state: (if $prinfo != null then ($prinfo.state // null) else null end),
          checks: (if $prinfo != null then ($prinfo.checks // null) else null end),
          additions: (if $prinfo != null and $prinfo.additions != null then $prinfo.additions else null end),
          deletions: (if $prinfo != null and $prinfo.deletions != null then $prinfo.deletions else null end)
        },
        worker: {
          role: $role,
          live: $live,
          model: $model
        },
        workspace: {
          name: $ws_name,
          branch: (if $s.kind == "idea" or $stage == "idea-design" or $stage == "idea-criteria" then null else ("factory/" + $key) end)
        },
        _finished: ($stage == "done" or $stage == "released"),
        _onHold: $on_hold,
        _noBlockers: $no_blockers,
        _awaitingSince: ($s.awaitingSince | ts),
        _reviewPostedAt: ($s.reviewPostedAt | ts),
        _dispatchId: ($s.dispatchId | if (type == "string") and test("^[A-Za-z0-9_.:-]{1,64}$") then . else null end),
        _repoOwner: ($claim_repo.owner // null),
        _repoName: ($claim_repo.repo // null)
      }
  )) as $all_claims
| ($claims_in | map(
    . as $rec
    | ($rec.state // {}) as $s
    | (if $rec.origin == "new" then find_repo_new($repos; $rec)
       else find_repo_old($repos; $first_project; $s) end) as $repo
    | { _issue: $rec.key,
        _pr: ($s.prNumber | int_or_null),
        _repository: (($repo // {}).slug // null),
        _awaitingSince: ($s.awaitingSince | ts),
        _reviewPostedAt: ($s.reviewPostedAt | ts) }
  )) as $raw_claims
| ([$all_claims[] | select(.kind != "idea" and .stage != null and .stage != "done" and .stage != "released")]) as $impl_live
| ($impl_live | map(select(._onHold | not)) | length) as $slots_used
| ($impl_live | map(select(._onHold)) | length) as $held_count
| ([$all_claims[] | select(._finished | not)]) as $active_claims
| ([$all_claims[] | select(._finished)]) as $finished_claims
| (($active_claims + ($finished_claims | by_time_desc | .[0:50])) | by_time_desc) as $shown
| ($all_claims | reduce .[] as $c ({}; .[$c.issue] = $c)) as $claim_map
| (([$all_claims[] | select(._finished | not) |
    . as $c |
    (if $c.stage == "awaiting-approval" then
       {type: "approve-merge", issue: $c.issue, title: null,
        since: ($c._awaitingSince // $c.stageStartedAt), url: null}
     else empty end),
    (if $c._onHold and $c._noBlockers then
       {type: "decision", issue: $c.issue, title: null, since: $c.stageStartedAt, url: null}
     else empty end)
  ] + [$needs_in[] | {
       type: "needs-human",
       issue: .issue,
       title: .title,
       since: ((($claim_map[.issue] // null) | if . != null then (.waitingSince // null) else null end)),
       url: .url
     }])
  | group_by(.issue)
  | map(sort_by(if .type == "needs-human" then 0 elif .type == "decision" then 1 else 2 end) | .[0])
  | map(
      . as $row
      | ($lmap[$row.issue] // null) as $lin
      | ($nmap[$row.issue] // null) as $need
      | {
          type: $row.type,
          issue: $row.issue,
          title: (if $row.title != null then $row.title
                  elif $lin != null and $lin.title != null then $lin.title
                  elif $need != null and $need.title != null then $need.title
                  else null end),
          since: $row.since,
          url: (if $row.url != null then $row.url
                elif $lin != null and $lin.url != null then $lin.url
                elif $need != null and $need.url != null then $need.url
                else null end)
        }
    )) as $queue
| ($log_lines | sort_by([.time, .i]) | reverse | .[0:20]
   | map({time: .time, issue: .issue, type: .type, stage: .stage})) as $recent_list
| (($policy == null) or $log_failed or $claims_failed or $shipped_failed) as $sf_failed
| ($all_claims | map({
    key: .issue,
    pr: .pr.number,
    owner: ._repoOwner,
    repo: ._repoName,
    dispatch: ._dispatchId
  })) as $qclaims
| (if $questions_failed then null else
    ([ $questions_cards | to_entries[]
       | .key as $card_idx
       | .value
       | select(type == "object")
       | . as $item
       | ($item.number | pos_int_or_null) as $num
       | select($num != null)
       | (($item.question // {}) | if type == "object" then . else {} end) as $q
       | (if (($q.decisions | type) == "array") and (($q.decisions | length) > 0)
             and (($q.decisions[0] | type) == "object")
             and (($q.decisions[0].question | type) == "string")
             and (($q.decisions[0].question | length) > 0)
          then $q.decisions[0].question
          elif (($q.gist | type) == "string") and (($q.gist | length) > 0) then $q.gist
          else null end | if . == null then null else clean_optional_question_text($home; 500) end) as $text
       | (if (($q.decisions | type) == "array") and (($q.decisions | length) > 0)
          then ($q.decisions | length) else 1 end) as $ask_count
       | (if (($q.eventId | type) == "string") and (($q.eventId | length) > 0)
          then ([ $question_times[] | select(type == "object" and .uid == $item.uid and .eventId == $q.eventId) | .at ] | .[0] // null)
          else null end | ms_iso) as $since
       | ($item | q_raw_asks) as $raw_asks
       | (if ($raw_asks | type) == "array" then
            [ $raw_asks | to_entries[]
              | . as $ae
              | (($card_idx | tostring) + ":" + ($ae.key | tostring)) as $akey
              | q_ask_id($question_ids; $akey) as $aid
              | {id: $aid, raw: $ae.value}
            ] as $ask_rows
            | if ([ $ask_rows[] | select(.id == null) ] | length) > 0 then null
              else [ $ask_rows[] | q_render_ask($home; .id; .raw) ] end
          else null end) as $asks
       | {
           botId: $questions_bot_id,
           number: $num,
           title: ($item.title | clean_question_text($home; 200)),
           text: $text,
           askCount: $ask_count,
           issue: q_issue($item; $qclaims; $claims_failed),
           since: $since,
           asks: $asks
         }
     ] | sort_by(if .since != null then [0, .since, .number] else [1, "", .number] end)) end) as $questions_out
| {
    schemaVersion: 1,
    generatedAt: $now,
    features: ["ticket-detail", "merge-line", "ticket-detail-remote", "owner-approve", "actions", "questions", "owner-release", "reports", "shipped", "line-counts"],
    actions: {
      approve: (if $pok and $approve_script
                   and (($p.dashboard | type) == "object")
                   and (($p.dashboard.actions | type) == "object")
                   and ($p.dashboard.actions.approve == true)
                then true else false end)
    },
    factory: {
      enabled: (if $pok and ($p.enabled | type) == "boolean" then $p.enabled else null end),
      intakePause: $intake_pause_out,
      templateCommit: (if $template_commit == "" then null else $template_commit end),
      version: (if $template_version == "" then null else $template_version end)
    },
    limits: (if $pok then
      {
        slots: $slots,
        slotsUsed: (if $claims_failed then null else $slots_used end),
        held: (if $claims_failed then null else $held_count end),
        maxHeld: $maxheld,
        stageTimeoutMinutes: $stage_timeout,
        ciWaitMaxMinutes: $ci_max,
        maxAttempts: $max_attempts,
        maxClashRounds: $max_clash
      }
    else
      {slots: null, slotsUsed: null, held: null, maxHeld: null,
       stageTimeoutMinutes: null, ciWaitMaxMinutes: null, maxAttempts: null, maxClashRounds: null}
    end),
    repositories: (if $pok then ($repos | map({name: .name, slug: .slug, forge: .forge, url: .url, mergeMode: .mergeMode})) else null end),
    claims: (if $pok and ($claims_failed | not) then ($shown | map(claim_out)) else null end),
    ownerQueue: (if $pok and ($claims_failed | not) then $queue else null end),
    questions: $questions_out,
    mergeLine: (if $merge_line == null then null else
      ($merge_line | to_entries | map(
        . as $e
        | ($e.value) as $r
        | ([ $raw_claims[] | select(._issue == $r.issue and ._pr == $r.pr) ]) as $matches
        | {
            place: $r._place,
            status: $r.status,
            issue: $r.issue,
            repository: (if $r.repository != null then $r.repository
                         elif ($matches | length) == 1 then ($matches[0]._repository // null)
                         else null end),
            pr: $r.pr,
            waitingSince: (if $r.waitingSince != null then $r.waitingSince
                           elif ($r._waitingFallback == true) and (($matches | length) == 1)
                             then ($matches[0]._awaitingSince // $matches[0]._reviewPostedAt // null)
                           else null end)
          }
      ))
    end),
    sweeps: (if $sweeps_available then
      ($sweeps_in | map({name: .name, enabled: .enabled, lastRunAt: (.lastRunAt | ms_iso), lastStatus: .lastStatus}))
    else null end),
    recent: (if $log_failed then null else $recent_list end),
    shipped: $shipped_out,
    sources: [
      {name: "factory-files",
       state: (if $sf_failed then "failed" else "ok" end),
       readAt: $now,
       message: (if $sf_failed then "factory files read failed" else null end)},
      {name: "orca",
       state: (if $orca_failed then "failed" else "ok" end),
       readAt: $now,
       message: (if $orca_failed then "orca not reachable" else null end)},
      {name: "orca-questions",
       state: (if $questions_failed then "failed" else "ok" end),
       readAt: $now,
       message: (if $questions_failed then "orca questions read failed" else null end)},
      {name: "linear",
       state: (if $remote then (if $linear_failed then "failed" else "ok" end) else "not-requested" end),
       readAt: (if $remote then $now else null end),
       message: (if $remote then (if $linear_failed then "linear read failed" else null end) else "remote not requested" end)},
      {name: "forge",
       state: (if $remote then (if $forge_failed then "failed" else "ok" end) else "not-requested" end),
       readAt: (if $remote then $now else null end),
       message: (if $remote then (if $forge_failed then "github checks read failed" else null end) else "remote not requested" end)}
    ]
  }
'
