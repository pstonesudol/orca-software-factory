#!/bin/bash
# test-rerun.sh: one automatic rerun of failed Mac or Linux test groups per commit, shared by bin/merge.sh,
# bin/merge-batch.sh, bin/remediate.sh and prechecks/precheck-health.sh.
# Defines functions only and never sleeps, so every caller keeps its own poll loop, locks and wait limits.
# State lives on the claim (.testReruns, keyed by commit sha and then check name):
#   {"<sha>":{"<check>":{"runId":1,"attempt":1,"phase":"requested","at":"<iso>",
#     "jobs":[{"name":"tests","suites":["tests/x.sh"],"tests":["name"],"readable":true}],
#     "result":null}}}
# Requires the forge layer (bin/forge.sh) and jq. Claim state reads and writes require bin/lib.sh (claim_dir, SF).

# is_test_check NAME: true when NAME looks like one of the repository's Mac or Linux test checks. The configured
# preMergeStatus context is always a test group. A name containing lint, title or description is never one.
is_test_check() { # NAME
  local name=$1 l ctx=""
  if declare -F pre_merge_status >/dev/null 2>&1; then
    ctx=$(pre_merge_status 2>/dev/null) || ctx=""
  fi
  if [ -n "$ctx" ] && [ "$name" = "$ctx" ]; then return 0; fi
  l=$(printf '%s' "$name" | tr 'A-Z' 'a-z')
  case "$l" in *lint*|*title*|*description*) return 1;; esac
  printf '%s' "$l" | grep -Eq '(^|[^a-z0-9])(test|tests|suite|suites)([^a-z0-9]|$)'
}

_tr_now() { date -u +%FT%TZ; }

_tr_prs_json() {
  if [ -n "${TR_PRS_JSON:-}" ]; then printf '%s\n' "$TR_PRS_JSON"; else printf '[%s]\n' "${TR_PR:-}"; fi
}

# _tr_state_json KEY: prints the claim's testReruns object, or returns 1 when it cannot be read.
_tr_state_json() { # KEY
  local f out
  f="$(claim_dir "$1")/state.json"
  [ -f "$f" ] || return 1
  out=$(jq -c 'if (.testReruns | type) == "object" then .testReruns else {} end' "$f" 2>/dev/null) || return 1
  printf '%s\n' "$out"
}

# _tr_sha_object KEY SHA: prints the sha's object (or {}).
_tr_sha_object() { # KEY SHA
  local st
  st=$(_tr_state_json "$1") || { printf '{}\n'; return 0; }
  printf '%s' "$st" | jq -c --arg s "$2" '.[$s] // {}'
}

# _tr_get_entry KEY SHA CHECK: prints the entry JSON, or nothing when there is none.
_tr_get_entry() { # KEY SHA CHECK
  local st
  st=$(_tr_state_json "$1") || return 1
  printf '%s' "$st" | jq -c --arg s "$2" --arg c "$3" '.[$s][$c] // empty'
}

# _tr_prune_filter: jq filter keeping the newest 10 sha entries by their newest check time.
_tr_prune_filter='
  to_entries
  | map(. + {_t: ([.value[]? | .at // ""] | max // "")})
  | sort_by(._t) | reverse | .[0:10]
  | map(del(._t)) | from_entries'

# _tr_write_sha KEYS SHA SHA_OBJECT: writes the sha object into every claim's testReruns (pruning to 10 shas).
# Returns nonzero when any write fails.
# _tr_set_entry KEYS SHA CHECK ENTRY: replaces that check entry in the sha object and writes every key.
_tr_set_entry() { # KEYS SHA CHECK ENTRY
  local keys=$1 sha=$2 chk=$3 entry=$4 first obj new rc=0 k
  first=${keys%% *}
  obj=$(_tr_sha_object "$first" "$sha")
  new=$(printf '%s' "$obj" | jq -c --arg c "$chk" --argjson e "$entry" '.[$c] = $e') || return 1
  for k in $keys; do
    _tr_write_sha_single "$k" "$sha" "$new" || rc=1
  done
  return $rc
}

_tr_write_sha_single() { # KEY SHA SHA_OBJECT
  local k=$1 sha=$2 obj=$3 st new
  st=$(_tr_state_json "$k") || st='{}'
  new=$(printf '%s' "$st" | jq -c --arg s "$sha" --argjson o "$obj" \
    '.[$s] = $o | '"$_tr_prune_filter" 2>/dev/null) || return 1
  "$SF/bin/claimctl.sh" set-json "$k" testReruns "$new" >/dev/null 2>&1
}

# _tr_parse_log: reads a raw job log on stdin and prints {suites:[...],tests:[...],readable:bool}.
_tr_parse_log() {
  sed -E $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' \
    | tr -d '\000-\010\013-\037\177' \
    | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z?[[:space:]]*//; s/[[:space:]]+$//' \
    | jq -R -s '
    split("\n")
    | {
        suites: [ .[] | (try capture("^FAILED:[ \t]+(?<s>[^ \t]+)") catch null) | select(. != null) | .s ],
        tests: [ .[] | select((startswith("FAILED:")) | not)
                     | (try capture("^FAIL[ \t]+(?<t>.+)$") catch null) | select(. != null) | .t ]
      }
    | .suites |= (map(.[0:200]) | unique | .[0:20])
    | .tests |= (map(.[0:200]) | unique | .[0:20])
    | . + {readable: (((.suites | length) > 0) or ((.tests | length) > 0))}
  ' 2>/dev/null || printf '{"suites":[],"tests":[],"readable":false}\n'
}

# _tr_run_failed_jobs REPO RUN_ID ALLOW_CANCELLED: prints the run's failed jobs as [{id,name}] lines joined by tabs?
# Prints one JSON array of {id,name}. Completed failure or timed_out always counts; cancelled only with ALLOW_CANCELLED=1.
_tr_run_failed_jobs() { # REPO RUN_ID ALLOW_CANCELLED
  local repo=$1 run_id=$2 allow=${3:-0} jobs
  jobs=$(cr_run_jobs "$repo" "$run_id" 2>/dev/null) || return 1
  # Any job cancelled by someone else means the run is not eligible: the always() report job can still end as a
  # failure, which would otherwise hide the cancelled suites. Only our own recorded stop cancels jobs.
  if [ "$allow" != 1 ] && printf '%s' "$jobs" | jq -e 'any(.[]; .conclusion == "cancelled")' >/dev/null 2>&1; then
    return 1
  fi
  printf '%s' "$jobs" | jq -c --argjson allow "$allow" '
    [ .[] | select(
        (.conclusion == "failure" or .conclusion == "timed_out"
         or ($allow == 1 and .conclusion == "cancelled"))
      ) | {id, name} ]' 2>/dev/null || return 1
}

# _tr_collect_jobs REPO RUN_ID ALLOW_CANCELLED: prints the jobs array for the entry, reading each failed job's log.
_tr_collect_jobs() { # REPO RUN_ID ALLOW_CANCELLED
  local repo=$1 run_id=$2 allow=${3:-0} failed jid jname log parsed acc="" job
  failed=$(_tr_run_failed_jobs "$repo" "$run_id" "$allow") || return 1
  if [ "$(printf '%s' "$failed" | jq 'length' 2>/dev/null)" = "0" ] || [ -z "$failed" ]; then
    printf '[]\n'; return 0
  fi
  while IFS=$'\t' read -r jid jname; do
    [ -n "$jid" ] || continue
    log=$(cr_job_log "$repo" "$jid" 2>/dev/null) || log=""
    if [ -z "$log" ]; then
      parsed='{"suites":[],"tests":[],"readable":false}'
    else
      parsed=$(printf '%s' "$log" | _tr_parse_log)
    fi
    job=$(jq -cn --arg n "$jname" --argjson p "$parsed" '{name:$n, suites:($p.suites // []), tests:($p.tests // []), readable:($p.readable // false)}') || job='{"name":"","suites":[],"tests":[],"readable":false}'
    acc="${acc:+$acc,}$job"
  done < <(printf '%s' "$failed" | jq -r '.[] | [.id, .name] | @tsv')
  printf '[%s]\n' "$acc"
}

# _tr_jobs_text JOBS_JSON: human readable job/suite/test summary for log lines.
_tr_jobs_text() { # JOBS_JSON
  printf '%s' "$1" | jq -r '
    if (type != "array") or (length == 0) then "suite and test names were not readable"
    else
      [ .[] | (
        (.name // "job") as $n
        | if (.readable == true) and (((.suites // []) | length) > 0 or ((.tests // []) | length) > 0) then
            $n + ": " + ([
              (if ((.suites // []) | length) > 0 then "suites " + ((.suites // []) | join(", ")) else empty end),
              (if ((.tests // []) | length) > 0 then "tests " + ((.tests // []) | join(", ")) else empty end)
            ] | map(select(length > 0)) | join("; "))
          else $n + ": suite and test names were not readable" end
      ) ] | join("; ")
    end' 2>/dev/null || printf 'suite and test names were not readable\n'
}

# _tr_log_pass KEYS SHA CHECK ENTRY: logs the second-try pass once and marks result pass.
_tr_log_pass() { # KEYS SHA CHECK ENTRY
  local keys=$1 sha=$2 chk=$3 entry=$4 jobs text extra rc=0 k
  jobs=$(printf '%s' "$entry" | jq -c '.jobs // []')
  text="test rerun passed: $chk on ${sha:0:12}: $(_tr_jobs_text "$jobs")"
  extra=$(jq -cn --arg c "$chk" --arg sha "$sha" --argjson j "$jobs" --argjson prs "$(_tr_prs_json)" \
    '{event:"test_rerun_pass", check:$c, commit:$sha, prs:$prs, jobs:$j}') || extra=""
  if [ "${TR_BATCH:-0}" = 1 ]; then
    local issues
    issues=$(printf '%s\n' $keys | jq -R -s -c 'split("\n") | map(select(length>0))') || issues='[]'
    extra=$(printf '%s' "$extra" | jq -c --argjson is "$issues" '. + {issues:$is}') || true
    log "" merge "$text" "$extra"
  else
    log "$keys" merge "$text" "$extra"
  fi
  local new
  new=$(printf '%s' "$entry" | jq -c '.result="pass"') || return 1
  for k in $keys; do
    _tr_set_entry "$k" "$sha" "$chk" "$new" || rc=1
  done
  return $rc
}

# _tr_set_result KEYS SHA CHECK ENTRY RESULT: saves result pass/fail on every key.
_tr_set_result() { # KEYS SHA CHECK ENTRY RESULT
  local keys=$1 sha=$2 chk=$3 entry=$4 res=$5 new rc=0 k
  new=$(printf '%s' "$entry" | jq -c --arg r "$res" '.result=$r') || return 1
  for k in $keys; do
    _tr_set_entry "$k" "$sha" "$chk" "$new" || rc=1
  done
  return $rc
}

# _tr_log_request KEYS SHA RUN_ID CHECKS_JSON: one factory log line when a rerun is requested.
_tr_log_request() { # KEYS SHA RUN_ID CHECKS_JSON
  local keys=$1 sha=$2 run_id=$3 checks=$4 text extra issues check_text
  check_text=$(printf '%s' "$checks" | jq -r 'if type == "array" then join(", ") else tostring end' 2>/dev/null) || check_text="$checks"
  text="test rerun requested: $check_text on ${sha:0:12}: run $run_id"
  if [ "${TR_BATCH:-0}" = 1 ]; then
    issues=$(printf '%s\n' $keys | jq -R -s -c 'split("\n") | map(select(length>0))') || issues='[]'
    extra=$(jq -cn --arg sha "$sha" --argjson r "$run_id" --argjson prs "$(_tr_prs_json)" --argjson is "$issues" \
      '{event:"test_rerun_request", commit:$sha, run:$r, prs:$prs, issues:$is}') || extra=""
    log "" merge "$text" "$extra"
  else
    extra=$(jq -cn --arg sha "$sha" --argjson r "$run_id" --argjson prs "$(_tr_prs_json)" \
      '{event:"test_rerun_request", commit:$sha, run:$r, prs:$prs}') || extra=""
    log "$keys" merge "$text" "$extra"
  fi
}

# _tr_run_sibling KEY SHA RUN_ID CHECK: prints another check's entry for the same run on SHA that already requested
# the rerun or finished it failed, or nothing. Two stopping entries for one run must never send a second POST.
_tr_run_sibling() { # KEY SHA RUN_ID CHECK
  local st
  st=$(_tr_state_json "$1") || return 0
  printf '%s' "$st" | jq -c --arg s "$2" --argjson r "$3" --arg self "$4" '
    [ (.[$s] // {}) | to_entries[]
      | select(.key != $self)
      | select((.value.runId // 0) == $r)
      | select((.value.result // null) == "fail" or (.value.phase // "") == "requested")
      | .value ] | first // empty' 2>/dev/null
}

# test_rerun_follow_one KEY REPO SHA CHECK ENTRY: follows one in-flight entry. Prints one token line:
#   inflight | passed | failed | readerr
# The entry may be updated on the claim (stopping -> requested, result pass/fail). Prints the possibly updated entry
# on line 2 for the caller.
test_rerun_follow_one() { # KEYS REPO SHA CHECK ENTRY
  local keys=$1 repo=$2 sha=$3 chk=$4 entry=$5
  local key=${keys%% *}
  local phase attempt run_id detail rc b status conclusion head r2 post_rc jobs newentry allow sib
  phase=$(printf '%s' "$entry" | jq -r '.phase // ""')
  attempt=$(printf '%s' "$entry" | jq -r '.attempt // 0')
  run_id=$(printf '%s' "$entry" | jq -r '.runId // 0')
  if [ "$phase" = stopping ]; then
    detail=$(cr_run_detail "$repo" "$run_id" 2>/dev/null); rc=$?
    if [ $rc -ne 0 ]; then printf 'readerr\n%s\n' "$entry"; return 0; fi
    b=$(printf '%s' "$detail" | jq -r '.attempt // 0')
    status=$(printf '%s' "$detail" | jq -r '.status // ""')
    conclusion=$(printf '%s' "$detail" | jq -r '.conclusion // ""')
    head=$(printf '%s' "$detail" | jq -r '.headSha // ""')
    if [ -n "$sha" ] && [ -n "$head" ] && [ "$head" != "$sha" ]; then
      printf 'readerr\n%s\n' "$entry"; return 0
    fi
    if [ "${b:-0}" -gt "${attempt:-0}" ]; then
      newentry=$(printf '%s' "$entry" | jq -c --arg at "$(_tr_now)" '.phase="requested" | .at=$at')
      _tr_set_entry "$key" "$sha" "$chk" "$newentry" || true
      printf 'inflight\n%s\n' "$newentry"; return 0
    fi
    if [ "$status" != completed ]; then
      printf 'inflight\n%s\n' "$entry"; return 0
    fi
    if [ "$conclusion" = success ]; then
      # The run finished green before the cancel took effect (or the cancel failed): save the pass so the merge can go
      # on, send no POST, and do not log a second-try pass because nothing was rerun.
      newentry=$(printf '%s' "$entry" | jq -c '.result="pass"')
      _tr_set_result "$keys" "$sha" "$chk" "$newentry" pass >/dev/null 2>&1 || true
      printf 'passed\n%s\n' "$newentry"; return 0
    fi
    # Another check for the same run already requested the rerun or finished it failed: share that outcome, no POST.
    sib=$(_tr_run_sibling "$key" "$sha" "$run_id" "$chk")
    if [ -n "$sib" ]; then
      if printf '%s' "$sib" | jq -e '(.result // null) == "fail"' >/dev/null 2>&1; then
        newentry=$(printf '%s' "$entry" | jq -c '.result="fail"')
        _tr_set_result "$key" "$sha" "$chk" "$newentry" fail >/dev/null 2>&1 || true
        log "$key" merge "test rerun request failed: $chk on ${sha:0:12}: run $run_id" '{"event":"test_rerun_request_failed"}'
        printf 'failed\n%s\n' "$newentry"; return 0
      fi
      jobs=$(printf '%s' "$sib" | jq -c '.jobs // []')
      # Refresh at with the transition so the lost-request guard counts from when the rerun was confirmed.
      newentry=$(printf '%s' "$entry" | jq -c --argjson j "$jobs" --arg at "$(_tr_now)" '.jobs=$j | .phase="requested" | .at=$at')
      _tr_set_entry "$keys" "$sha" "$chk" "$newentry" >/dev/null 2>&1 || true
      printf 'inflight\n%s\n' "$newentry"; return 0
    fi
    # Our cancelled run has ended; send the one POST now and mark requested.
    allow=1
    jobs=$(_tr_collect_jobs "$repo" "$run_id" "$allow") || jobs=$(printf '%s' "$entry" | jq -c '.jobs // []')
    # Refresh at here too: stopping may have outlived the 5 minute lost-request guard, and GitHub can still report
    # the old completed attempt right after the POST is accepted.
    newentry=$(printf '%s' "$entry" | jq -c --argjson j "$jobs" --arg at "$(_tr_now)" '.jobs=$j | .phase="requested" | .at=$at')
    _tr_set_entry "$key" "$sha" "$chk" "$newentry" || true
    _tr_log_request "$keys" "$sha" "$run_id" "$(jq -cn --arg c "$chk" '[$c]')"
    cr_rerun_failed "$repo" "$run_id" >/dev/null 2>&1; post_rc=$?
    if [ $post_rc -ne 0 ]; then
      detail=$(cr_run_detail "$repo" "$run_id" 2>/dev/null) || detail=""
      r2=""
      [ -n "$detail" ] && r2=$(printf '%s' "$detail" | jq -r '.attempt // 0' 2>/dev/null)
      if ! [[ "$r2" =~ ^[0-9]+$ ]] || [ "$r2" -le "${attempt:-0}" ]; then
        newentry=$(printf '%s' "$newentry" | jq -c '.result="fail"')
        _tr_set_result "$key" "$sha" "$chk" "$newentry" fail >/dev/null 2>&1 || true
        log "$key" merge "test rerun request failed: $chk on ${sha:0:12}: run $run_id" '{"event":"test_rerun_request_failed"}'
        printf 'failed\n%s\n' "$newentry"; return 0
      fi
    fi
    printf 'inflight\n%s\n' "$newentry"; return 0
  fi
  # phase requested (or unknown with an entry): follow the attempt.
  detail=$(cr_run_detail "$repo" "$run_id" 2>/dev/null); rc=$?
  if [ $rc -ne 0 ]; then printf 'readerr\n%s\n' "$entry"; return 0; fi
  b=$(printf '%s' "$detail" | jq -r '.attempt // 0')
  status=$(printf '%s' "$detail" | jq -r '.status // ""')
  conclusion=$(printf '%s' "$detail" | jq -r '.conclusion // ""')
  head=$(printf '%s' "$detail" | jq -r '.headSha // ""')
  if [ -n "$sha" ] && [ -n "$head" ] && [ "$head" != "$sha" ]; then
    printf 'readerr\n%s\n' "$entry"; return 0
  fi
  if ! [[ "$b" =~ ^[0-9]+$ ]] || [ "$b" -le "${attempt:-0}" ]; then
    # A lost request (the process died before the POST, or only some writes succeeded) stays requested with an attempt
    # that never goes up. Once the run is completed and the entry is older than 5 minutes, save fail and follow today's
    # path. The POST is never sent a second time.
    if [ "$status" = completed ]; then
      local at ep now
      at=$(printf '%s' "$entry" | jq -r '.at // empty' 2>/dev/null) || at=""
      if [ -n "$at" ]; then
        ep=$(iso_to_epoch "$at" 2>/dev/null) || ep=""
        if [[ "$ep" =~ ^[0-9]+$ ]]; then
          now=$(now_epoch)
          if [ $(( now - ep )) -gt 300 ]; then
            newentry=$(printf '%s' "$entry" | jq -c '.result="fail"')
            _tr_set_result "$key" "$sha" "$chk" "$newentry" fail >/dev/null 2>&1 || true
            log "$key" merge "test rerun request lost: $chk on ${sha:0:12}: run $run_id did not start a new attempt" '{"event":"test_rerun_fail"}'
            printf 'failed\n%s\n' "$newentry"; return 0
          fi
        fi
      fi
    fi
    # The POST was accepted (a failed POST already followed today's path when it was sent); GitHub may report the
    # old attempt for a moment, so the rerun is still in flight and the POST is never sent again.
    printf 'inflight\n%s\n' "$entry"; return 0
  fi
  if [ "$status" != completed ]; then
    printf 'inflight\n%s\n' "$entry"; return 0
  fi
  if [ "$conclusion" = success ]; then
    newentry=$(printf '%s' "$entry" | jq -c '.result="pass"')
    _tr_log_pass "$keys" "$sha" "$chk" "$newentry"
    printf 'passed\n%s\n' "$newentry"; return 0
  fi
  newentry=$(printf '%s' "$entry" | jq -c '.result="fail"')
  _tr_set_result "$key" "$sha" "$chk" "$newentry" fail >/dev/null 2>&1 || true
  log "$key" merge "test rerun failed again: $chk on ${sha:0:12}: conclusion $conclusion" '{"event":"test_rerun_fail"}'
  printf 'failed\n%s\n' "$newentry"; return 0
}

# test_rerun_poll KEYS REPO SHA: follows every unfinished rerun entry for SHA. Prints one line per check:
#   <state><TAB><check>   where state is inflight, passed, failed or readerr.
# Returns 1 when the claim state cannot be read.
test_rerun_poll() { # KEYS REPO SHA [SIDE]
  local keys=$1 repo=$2 sha=$3 side=${4:-} first st checks chk entry out state newentry rest ctx=""
  first=${keys%% *}
  st=$(_tr_state_json "$first") || return 1
  if declare -F pre_merge_status >/dev/null 2>&1; then ctx=$(pre_merge_status 2>/dev/null) || ctx=""; fi
  checks=$(printf '%s' "$st" | jq -r --arg s "$sha" --arg side "$side" --arg ctx "$ctx" '
    (.[$s] // {}) | to_entries[]
    | select((.value.result // null) == null)
    | select((.value.phase // "") == "requested" or (.value.phase // "") == "stopping")
    | select(if $side == "pm" then .key == $ctx
             elif $side == "ci" then (($ctx == "") or .key != $ctx)
             else true end)
    | .key' 2>/dev/null) || return 0
  local out_lines=""
  while IFS= read -r chk; do
    [ -n "$chk" ] || continue
    entry=$(printf '%s' "$st" | jq -c --arg s "$sha" --arg c "$chk" '.[$s][$c] // empty') || continue
    [ -n "$entry" ] || continue
    out=$(test_rerun_follow_one "$keys" "$repo" "$sha" "$chk" "$entry")
    state=${out%%$'\n'*}
    newentry=${out#*$'\n'}
    # Propagate the updated entry to every key (single key is a no-op rewrite of the same value).
    [ -n "$newentry" ] && _tr_set_entry "$keys" "$sha" "$chk" "$newentry" >/dev/null 2>&1 || true
    out_lines="${out_lines}${state}"$'\t'"${chk}"$'\n'
  done <<< "$checks"
  printf '%s' "$out_lines"
  return 0
}

# _tr_runs_for_sha REPO SHA: prints the cr_commit_runs array sorted newest first, or fails.
_tr_runs_for_sha() { # REPO SHA
  local out
  out=$(cr_commit_runs "$1" "$2" 2>/dev/null) || return 1
  printf '%s' "$out" | jq -c 'if type != "array" then error("bad") else sort_by(.createdAt // "") | reverse end' 2>/dev/null
}

# _tr_find_run_for_check RUNS_JSON REPO CHECK: prints run id of the newest run whose jobs include CHECK, or returns 1.
_tr_find_run_for_check() { # RUNS_JSON REPO CHECK
  local runs=$1 repo=$2 check=$3 n i rid jobs found
  n=$(printf '%s' "$runs" | jq 'length' 2>/dev/null) || return 1
  i=0
  while [ "$i" -lt "$n" ]; do
    rid=$(printf '%s' "$runs" | jq -r ".[$i].id // empty") || return 1
    [ -n "$rid" ] || { i=$((i+1)); continue; }
    jobs=$(cr_run_jobs "$repo" "$rid" 2>/dev/null) || return 1
    found=$(printf '%s' "$jobs" | jq -r --arg c "$check" '[.[] | select(.name == $c)] | length' 2>/dev/null) || return 1
    if [ "${found:-0}" -gt 0 ]; then printf '%s\n' "$rid"; return 0; fi
    i=$((i+1))
  done
  return 1
}

# _tr_name_lines NAMES: prints one name per line.
_tr_name_lines() { printf '%s\n' "$1" | sed '/^[[:space:]]*$/d'; }

# _tr_mask_premerge_ctx LINES CTX: marks the configured preMergeStatus context line as pass in the CI check lines.
# The gated wait tracks that context on the PM side separately, so its own state must not trigger a CI rerun offer
# or a CI failure. The name is compared exactly.
_tr_mask_premerge_ctx() { # LINES CTX
  local lines=$1 ctx=$2
  [ -n "$ctx" ] || { printf '%s\n' "$lines"; return 0; }
  printf '%s\n' "$lines" | awk -F'\t' -v c="$ctx" 'BEGIN{OFS="\t"} $2==c{$1="pass"} {print}'
}

# apply_test_rerun_poll LINES POLL: adjust per-name check lines for the rerun entries reported by test_rerun_poll.
# In-flight or unreadable entries and a pass whose check row has not caught up yet (stale fail or vanished row)
# count as pending, so that side can never be accepted as passed until the fresh row does. Names are compared exactly.
apply_test_rerun_poll() { # LINES POLL
  local lines=$1 poll=$2 state chk cur newlines="$1" nl=$'\n' newstate found
  while IFS=$'\t' read -r state chk; do
    [ -n "$chk" ] || continue
    case "$state" in
      inflight)
        # A rerun job waiting for a runner keeps its queued row so a pure queue wait stays frozen out of the active limit.
        cur=$(printf '%s\n' "$newlines" | awk -F'\t' -v n="$chk" '$2==n{print $1; exit}')
        [ "$cur" = queued ] && continue
        newstate=pending;;
      readerr) newstate=pending;;
      passed)
        cur=$(printf '%s\n' "$newlines" | awk -F'\t' -v n="$chk" '$2==n{print $1; exit}')
        [ "$cur" = pass ] && continue
        newstate=pending;;
      failed) newstate=fail;;
      *) continue;;
    esac
    found=$(printf '%s\n' "$newlines" | awk -F'\t' -v n="$chk" '$2==n{print "yes"; exit}')
    if [ "$found" = yes ]; then
      newlines=$(printf '%s\n' "$newlines" | awk -F'\t' -v n="$chk" -v st="$newstate" 'BEGIN{OFS="\t"} $2==n{$1=st} {print}')
    else
      newlines="${newlines:+$newlines$nl}${newstate}"$'\t'"${chk}"
    fi
  done <<< "$poll"
  printf '%s\n' "$newlines"
}

# test_rerun_offer KEYS REPO SHA SIDE FAILING_NAMES HEAD_PR [CTX]
# Offers to request the one rerun for the failed required checks. Prints one token line: requested | wait | none.
# SIDE is ci (Linux required checks) or pm (Mac preMergeStatus context CTX).
test_rerun_offer() { # KEYS REPO SHA SIDE FAILING_NAMES HEAD_PR [CTX]
  local keys=$1 repo=$2 sha=$3 side=$4 names=$5 head_pr=${6:-} ctx=${7:-}
  local first st name i
  [ "${FORGE:-github}" = github ] || { printf 'none\n'; return 0; }
  first=${keys%% *}
  st=$(_tr_state_json "$first") || { printf 'none\n'; return 0; }
  if [ "$side" = pm ]; then
    [ -n "$ctx" ] || ctx=$(pre_merge_status 2>/dev/null)
    [ -n "$ctx" ] || { printf 'none\n'; return 0; }
    names="$ctx"
  fi
  # Every failing required check must be a test group.
  local nlist=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    is_test_check "$name" || { printf 'none\n'; return 0; }
    nlist="${nlist}${nlist:+
}$name"
  done <<< "$(_tr_name_lines "$names")"
  [ -n "$nlist" ] || { printf 'none\n'; return 0; }

  # Existing entries: unfinished means wait, failed means today's path, and a saved pass means wait only while its
  # own run still reads completed and successful and the failing row or status still belongs to that run.
  local existing action own_rid own_detail own_url own_status_rid own_runs own_newest existing_wait=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    existing=$(printf '%s' "$st" | jq -c --arg s "$sha" --arg c "$name" '.[$s][$c] // empty' 2>/dev/null)
    if [ -n "$existing" ]; then
      action=$(printf '%s' "$existing" | jq -r '
        if (.result // null) == null then "wait"
        elif .result == "pass" then "pass"
        else "none" end')
      case "$action" in
        wait) existing_wait=1;;
        pass)
          own_rid=$(printf '%s' "$existing" | jq -r '.runId // 0')
          [[ "$own_rid" =~ ^[0-9]+$ ]] && [ "$own_rid" -gt 0 ] || { printf 'none\n'; return 0; }
          own_detail=$(cr_run_detail "$repo" "$own_rid" 2>/dev/null) || { printf 'none\n'; return 0; }
          if ! printf '%s' "$own_detail" | jq -e --arg s "$sha" \
            '(.status // "") == "completed" and (.conclusion // "") == "success" and (.headSha // "") == $s' >/dev/null 2>&1; then
            printf 'none\n'; return 0
          fi
          if [ "$side" = pm ]; then
            own_url=$(cr_commit_status_url "$repo" "$sha" "$ctx" 2>/dev/null) || { printf 'none\n'; return 0; }
            own_status_rid=$(pre_merge_run_id "$own_url" 2>/dev/null) || own_status_rid=""
            [ "$own_status_rid" = "$own_rid" ] || { printf 'none\n'; return 0; }
          else
            own_runs=$(_tr_runs_for_sha "$repo" "$sha") || { printf 'none\n'; return 0; }
            own_newest=$(_tr_find_run_for_check "$own_runs" "$repo" "$name") || { printf 'none\n'; return 0; }
            [ "$own_newest" = "$own_rid" ] || { printf 'none\n'; return 0; }
          fi
          existing_wait=1;;
        *) printf 'none\n'; return 0;;
      esac
    fi
  done <<< "$nlist"
  if [ "$existing_wait" = 1 ]; then printf 'wait\n'; return 0; fi

  # Find the runs to rerun: one per run id, with the check names mapped to it.
  local run_ids="" rid runs="" url
  if [ "$side" = ci ]; then
    runs=$(_tr_runs_for_sha "$repo" "$sha") || { printf 'none\n'; return 0; }
    [ "$(printf '%s' "$runs" | jq 'length' 2>/dev/null)" != 0 ] || { printf 'none\n'; return 0; }
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      rid=$(_tr_find_run_for_check "$runs" "$repo" "$name") || { printf 'none\n'; return 0; }
      case "
$run_ids
" in *"
$rid
"*) ;; *) run_ids="${run_ids}${run_ids:+
}$rid";; esac
    done <<< "$nlist"
  else
    url=$(cr_commit_status_url "$repo" "$sha" "$ctx" 2>/dev/null) || { printf 'none\n'; return 0; }
    rid=$(pre_merge_run_id "$url" 2>/dev/null) || rid=""
    [[ "$rid" =~ ^[0-9]+$ ]] || { printf 'none\n'; return 0; }
    run_ids="$rid"
  fi
  [ -n "$run_ids" ] || { printf 'none\n'; return 0; }

  # Validate every run and collect the entries to record. Any live run means wait; any ineligible run means none.
  local plan="" any_wait=0 detail rc attempt status conclusion head jobs failed ncount jname all_test cnames
  while IFS= read -r rid; do
    [ -n "$rid" ] || continue
    detail=$(cr_run_detail "$repo" "$rid" 2>/dev/null) || { printf 'none\n'; return 0; }
    attempt=$(printf '%s' "$detail" | jq -r '.attempt // 0')
    status=$(printf '%s' "$detail" | jq -r '.status // ""')
    head=$(printf '%s' "$detail" | jq -r '.headSha // ""')
    if [ -n "$head" ] && [ "$head" != "$sha" ]; then printf 'none\n'; return 0; fi
    if [ "$status" != completed ]; then any_wait=1; continue; fi
    failed=$(_tr_run_failed_jobs "$repo" "$rid" 0) || { printf 'none\n'; return 0; }
    ncount=$(printf '%s' "$failed" | jq 'length' 2>/dev/null) || { printf 'none\n'; return 0; }
    [ "${ncount:-0}" -gt 0 ] || { printf 'none\n'; return 0; }
    all_test=1
    while IFS=$'\t' read -r jname _; do
      [ -n "$jname" ] || continue
      is_test_check "$jname" || { all_test=0; break; }
    done < <(printf '%s' "$failed" | jq -r '.[] | [.name, (.conclusion // "")] | @tsv')
    [ "$all_test" = 1 ] || { printf 'none\n'; return 0; }
    # The failing required checks covered by this run.
    if [ "$side" = pm ]; then
      cnames="$nlist"
    else
      cnames=""
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        rid2=$(_tr_find_run_for_check "$runs" "$repo" "$name") || continue
        [ "$rid2" = "$rid" ] && cnames="${cnames}${cnames:+
}$name"
      done <<< "$nlist"
    fi
    [ -n "$cnames" ] || { printf 'none\n'; return 0; }
    jobs=$(_tr_collect_jobs "$repo" "$rid" 0) || jobs='[]'
    local cnames_json
    cnames_json=$(printf '%s\n' "$cnames" | jq -R -s -c 'split("\n") | map(select(length>0))') || cnames_json='[]'
    plan="${plan}${plan:+
}${rid}"$'\x1f'"${attempt}"$'\x1f'"${cnames_json}"$'\x1f'"${jobs}"
  done <<< "$run_ids"
  if [ "$any_wait" = 1 ]; then printf 'wait\n'; return 0; fi
  if [ -z "$plan" ]; then printf 'none\n'; return 0; fi

  # Head re-read just before recording: a moved commit gets no rerun.
  if [ "${TR_BATCH:-0}" != 1 ] && [ -n "$head_pr" ]; then
    local cur_head
    cur_head=$(cr_view "$repo" "$head_pr" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || { printf 'none\n'; return 0; }
    [ -n "$cur_head" ] && [ "$cur_head" = "$sha" ] || { printf 'none\n'; return 0; }
  fi

  # Batch pre-check: if any member already has an entry for any check, do not rerun.
  local k chk chk_text
  if [ "${TR_BATCH:-0}" = 1 ]; then
    for k in $keys; do
      st=$(_tr_state_json "$k") || { printf 'none\n'; return 0; }
      while IFS= read -r chk; do
        [ -n "$chk" ] || continue
        if printf '%s' "$st" | jq -e --arg s "$sha" --arg c "$chk" '.[$s][$c] != null' >/dev/null 2>&1; then
          printf 'none\n'; return 0
        fi
      done <<< "$nlist"
    done
  fi

  # Dry evaluation (bin/remediate.sh --dry): report what would be requested without writing or posting.
  if [ "${TR_DRY:-0}" = 1 ]; then printf 'requested\n'; return 0; fi

  # Record every entry on every key before any POST.
  local at now rid attempt2 cnames2 jobs2 e entry_json written="" wk wc
  now=$(_tr_now)
  local to_post=""
  while IFS=$'\x1f' read -r rid attempt2 cnames2 jobs2; do
    [ -n "$rid" ] || continue
    e=0
    while IFS= read -r chk; do
      [ -n "$chk" ] || continue
      entry_json=$(jq -cn --argjson r "$rid" --argjson a "$attempt2" --arg at "$now" --argjson j "$jobs2" \
        '{runId:$r, attempt:$a, phase:"requested", at:$at, jobs:$j, result:null}')
      for k in $keys; do
        if _tr_add_entry_new "$k" "$sha" "$chk" "$entry_json"; then
          written="${written}${written:+
}${k}"$'\t'"${chk}"
        else
          e=1
        fi
      done
    done < <(printf '%s' "$cnames2" | jq -r '.[]' 2>/dev/null)
    if [ "$e" = 1 ]; then
      # A partial write: mark every entry already written as fail, best effort, and send no POST at all.
      while IFS=$'\t' read -r wk wc; do
        [ -n "$wk" ] && [ -n "$wc" ] || continue
        entry_json=$(_tr_get_entry "$wk" "$sha" "$wc") || entry_json=""
        [ -n "$entry_json" ] || continue
        newentry=$(printf '%s' "$entry_json" | jq -c '.result="fail"') || continue
        _tr_set_entry "$wk" "$sha" "$wc" "$newentry" >/dev/null 2>&1 || true
      done <<< "$written"
      printf 'none\n'; return 0
    fi
    to_post="${to_post}${to_post:+
}${rid}"$'\x1f'"${attempt2}"$'\x1f'"${cnames2}"
  done <<< "$plan"

  local any_requested=0 post_rc detail2 r2 newentry
  while IFS=$'\x1f' read -r rid attempt2 cnames2; do
    [ -n "$rid" ] || continue
    _tr_log_request "$keys" "$sha" "$rid" "$cnames2"
    cr_rerun_failed "$repo" "$rid" >/dev/null 2>&1; post_rc=$?
    if [ $post_rc -ne 0 ]; then
      detail2=$(cr_run_detail "$repo" "$rid" 2>/dev/null) || detail2=""
      r2=""
      [ -n "$detail2" ] && r2=$(printf '%s' "$detail2" | jq -r '.attempt // 0' 2>/dev/null)
      if ! [[ "$r2" =~ ^[0-9]+$ ]] || [ "$r2" -le "${attempt2:-0}" ]; then
        while IFS= read -r chk; do
          [ -n "$chk" ] || continue
          entry_json=$(_tr_get_entry "$first" "$sha" "$chk") || entry_json=""
          [ -n "$entry_json" ] || continue
          newentry=$(printf '%s' "$entry_json" | jq -c '.result="fail"') || continue
          _tr_set_entry "$keys" "$sha" "$chk" "$newentry" >/dev/null 2>&1 || true
        done < <(printf '%s' "$cnames2" | jq -r '.[]' 2>/dev/null)
        chk_text=$(printf '%s' "$cnames2" | jq -r 'join(", ")' 2>/dev/null) || chk_text="$cnames2"
        log "$first" merge "test rerun request failed: $chk_text on ${sha:0:12}: run $rid" '{"event":"test_rerun_request_failed"}'
        continue
      fi
    fi
    any_requested=1
  done <<< "$to_post"
  if [ "$any_requested" = 1 ] || [ "$any_wait" = 1 ]; then
    if [ "$any_requested" = 1 ]; then printf 'requested\n'; else printf 'wait\n'; fi
  else
    printf 'none\n'
  fi
  return 0
}

# _tr_add_entry_new KEY SHA CHECK ENTRY: adds an entry only when the check has none yet for that sha.
_tr_add_entry_new() { # KEY SHA CHECK ENTRY
  local k=$1 sha=$2 chk=$3 entry=$4 st obj new
  st=$(_tr_state_json "$k") || return 1
  if printf '%s' "$st" | jq -e --arg s "$sha" --arg c "$chk" '.[$s][$c] != null' >/dev/null 2>&1; then
    return 1
  fi
  obj=$(printf '%s' "$st" | jq -c --arg s "$sha" '.[$s] // {}') || return 1
  new=$(printf '%s' "$obj" | jq -c --arg c "$chk" --argjson e "$entry" '.[$c] = $e') || return 1
  _tr_write_sha_single "$k" "$sha" "$new"
}

# test_rerun_stop_check KEYS REPO SHA SIDE CHECKS_LINES [CTX]
# Called when the 40 minute active limit has run out while the overall limit still has time. Prints one line:
#   stopping<TAB><run_id><TAB><checks comma list>   when every unfinished required check is a test group in one live run
#   none                                            otherwise
test_rerun_stop_check() { # KEYS REPO SHA SIDE CHECKS_LINES [CTX]
  local keys=$1 repo=$2 sha=$3 side=$4 lines=$5 ctx=${6:-}
  local first st name state nlist cfg_names unfinished=""
  [ "${FORGE:-github}" = github ] || { printf 'none\n'; return 0; }
  first=${keys%% *}
  st=$(_tr_state_json "$first") || { printf 'none\n'; return 0; }
  [ -n "$lines" ] || { printf 'none\n'; return 0; }
  # Unfinished listed checks: pending, queued, other.
  while IFS=$'\t' read -r state name; do
    [ -n "$name" ] || continue
    case "$state" in
      pending|queued|other|fail) unfinished="${unfinished}${unfinished:+
}$name";;
    esac
  done <<< "$lines"
  # Missing required literal names count as unfinished too.
  cfg_names=$(checks_re_names 2>/dev/null)
  if [ -n "$cfg_names" ]; then
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      if ! printf '%s\n' "$lines" | grep -q $'\t'"$name"$'$'; then
        unfinished="${unfinished}${unfinished:+
}$name"
      fi
    done <<< "$cfg_names"
  else
    # Cannot name the missing checks: if fewer required checks are listed than needed, it is not safe to stop.
    local seen need=${REQUIRED_COUNT:-0}
    seen=$(printf '%s\n' "$lines" | grep -c . || true)
    if [ "${need:-0}" -gt "$seen" ]; then printf 'none\n'; return 0; fi
  fi
  [ -n "$unfinished" ] || { printf 'none\n'; return 0; }
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    is_test_check "$name" || { printf 'none\n'; return 0; }
    if printf '%s' "$st" | jq -e --arg s "$sha" --arg c "$name" '.[$s][$c] != null' >/dev/null 2>&1; then
      printf 'none\n'; return 0
    fi
  done <<< "$unfinished"
  local runs rid rid2 common="" url missing="" cand="" nr nrid nstatus njobs njn njst okrun
  runs=$(_tr_runs_for_sha "$repo" "$sha") || { printf 'none\n'; return 0; }
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if rid2=$(_tr_find_run_for_check "$runs" "$repo" "$name"); then
      if [ -z "$common" ]; then common=$rid2
      elif [ "$common" != "$rid2" ]; then printf 'none\n'; return 0; fi
    else
      missing="${missing}${missing:+
}$name"
    fi
  done <<< "$unfinished"
  if [ -n "$missing" ]; then
    # A required check whose job has not been listed yet (tests appears only after the suites end) still belongs to
    # the one live test-only run on this sha. Accept a unique live run whose jobs are all test groups.
    nr=$(printf '%s' "$runs" | jq 'length' 2>/dev/null) || { printf 'none\n'; return 0; }
    local pi=0
    while [ "$pi" -lt "$nr" ]; do
      nrid=$(printf '%s' "$runs" | jq -r ".[$pi].id // empty" 2>/dev/null) || { pi=$((pi+1)); continue; }
      pi=$((pi+1))
      [ -n "$nrid" ] || continue
      nstatus=$(cr_run_detail "$repo" "$nrid" 2>/dev/null | jq -r '.status // ""' 2>/dev/null) || continue
      [ "$nstatus" != completed ] || continue
      njobs=$(cr_run_jobs "$repo" "$nrid" 2>/dev/null) || continue
      okrun=1
      while IFS=$'\t' read -r njn njst; do
        [ -n "$njn" ] || continue
        case "$njst" in success|skipped|neutral) ;; *) is_test_check "$njn" || { okrun=0; break; };; esac
      done < <(printf '%s' "$njobs" | jq -r '.[] | [.name, (.conclusion // "")] | @tsv' 2>/dev/null)
      [ "$okrun" = 1 ] || continue
      if [ -z "$cand" ]; then cand=$nrid
      elif [ "$cand" != "$nrid" ]; then cand="" ; break; fi
    done
    [ -n "$cand" ] || { printf 'none\n'; return 0; }
    if [ -z "$common" ]; then common=$cand
    elif [ "$common" != "$cand" ]; then printf 'none\n'; return 0; fi
  fi
  [ -n "$common" ] || { printf 'none\n'; return 0; }
  local detail attempt status head jobs jn jst
  detail=$(cr_run_detail "$repo" "$common" 2>/dev/null) || { printf 'none\n'; return 0; }
  attempt=$(printf '%s' "$detail" | jq -r '.attempt // 0')
  status=$(printf '%s' "$detail" | jq -r '.status // ""')
  head=$(printf '%s' "$detail" | jq -r '.headSha // ""')
  if [ -n "$head" ] && [ "$head" != "$sha" ]; then printf 'none\n'; return 0; fi
  [ "$status" != completed ] || { printf 'none\n'; return 0; }
  # Every job that is not already a success (or skipped/neutral) must be a test group.
  jobs=$(cr_run_jobs "$repo" "$common" 2>/dev/null) || { printf 'none\n'; return 0; }
  while IFS=$'\t' read -r jn jst; do
    [ -n "$jn" ] || continue
    case "$jst" in
      success|skipped|neutral) ;;
      cancelled) printf 'none\n'; return 0;;
      *) is_test_check "$jn" || { printf 'none\n'; return 0; };; esac
  done < <(printf '%s' "$jobs" | jq -r '.[] | [.name, (.conclusion // "")] | @tsv')
  # Record stopping entries for every unfinished check before the caller cancels the run.
  local at now entry_json e=0 chk
  now=$(_tr_now)
  while IFS= read -r chk; do
    [ -n "$chk" ] || continue
    entry_json=$(jq -cn --argjson r "$common" --argjson a "$attempt" --arg at "$now" \
      '{runId:$r, attempt:$a, phase:"stopping", at:$at, jobs:[], result:null, activeReset:true}')
    for k in $keys; do
      _tr_add_entry_new "$k" "$sha" "$chk" "$entry_json" || e=1
    done
  done <<< "$unfinished"
  [ "$e" = 0 ] || { printf 'none\n'; return 0; }
  # Confirm the head has not moved before the caller cancels.
  if [ "${TR_BATCH:-0}" != 1 ] && [ -n "${TR_HEAD_PR:-}" ]; then
    local cur_head
    cur_head=$(cr_view "$repo" "$TR_HEAD_PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || cur_head=""
    [ -n "$cur_head" ] && [ "$cur_head" = "$sha" ] || { printf 'none\n'; return 0; }
  fi
  printf 'stopping\t%s\t%s\n' "$common" "$(printf '%s' "$unfinished" | tr '\n' ',' | sed 's/,$//')"
}

# _tr_failing_required_names REPO PR: prints the currently failing required check names, or returns 1 when the checks
# cannot be read.
_tr_failing_required_names() { # REPO PR
  local repo=$1 pr=$2 raw lines
  raw=$(retry cr_checks "$repo" "$pr" 2>/dev/null) || return 1
  printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1 || return 1
  lines=$(printf '%s' "$raw" | checks_by_name 2>/dev/null) || return 1
  printf '%s\n' "$lines" | awk -F'\t' '$1=="fail"{print $2}'
  return 0
}

# test_rerun_resume KEY REPO SHA CTX PR: used by request_pre_merge_status when the status failed. Returns 0 when a
# rerun is already tracked unfinished or can still be requested on this head; returns 1 otherwise. Before any request
# it reads the failing required checks, so a failing lint, title, description or unidentified check beside the failed
# status means today's path and no rerun.
test_rerun_resume() { # KEY REPO SHA CTX PR
  local key=$1 repo=$2 sha=$3 ctx=$4 pr=$5 entry failing name
  [ "${FORGE:-github}" = github ] || return 1
  entry=$(_tr_get_entry "$key" "$sha" "$ctx" 2>/dev/null) || entry=""
  if [ -n "$entry" ]; then
    case "$(printf '%s' "$entry" | jq -r 'if (.result // null) == null then "open" elif .result == "pass" then "pass" else "done" end')" in
      open) return 0;;
      pass) : ;;
      *) return 1;;
    esac
  fi
  failing=$(_tr_failing_required_names "$repo" "$pr") || return 1
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    is_test_check "$name" || return 1
  done <<< "$failing"
  TR_PR=$pr
  TR_PRS_JSON="[$pr]"
  case "$(test_rerun_offer "$key" "$repo" "$sha" pm "$ctx" "$pr" "$ctx")" in
    requested|wait) return 0;;
    *) return 1;;
  esac
}

# test_rerun_entry_present KEY SHA NAMES: prints the names that have any testReruns entry for SHA.
test_rerun_entry_present() { # KEY SHA NAMES
  local key=$1 sha=$2 names=$3 st name
  st=$(_tr_state_json "$key") || return 0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if printf '%s' "$st" | jq -e --arg s "$sha" --arg c "$name" '.[$s][$c] != null' >/dev/null 2>&1; then
      printf '%s\n' "$name"
    fi
  done <<< "$(_tr_name_lines "$names")"
}

# test_rerun_active_names KEY SHA NAMES MAX_MINUTES: prints the names whose entry is unfinished (result null) and
# younger than MAX_MINUTES (or at is missing/unreadable, treated as current). A saved pass or fail is not active, so a
# later failure on the same commit follows today's path; stale entries are not printed either.
test_rerun_active_names() { # KEY SHA NAMES MAX_MINUTES
  local key=$1 sha=$2 names=$3 maxm=$4 st now name entry at ep age
  st=$(_tr_state_json "$key") || return 0
  now=$(now_epoch)
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    entry=$(printf '%s' "$st" | jq -c --arg s "$sha" --arg c "$name" '.[$s][$c] // empty' 2>/dev/null) || entry=""
    [ -n "$entry" ] || continue
    if ! printf '%s' "$entry" | jq -e '(.result // null) == null' >/dev/null 2>&1; then
      continue
    fi
    at=$(printf '%s' "$entry" | jq -r '.at // empty' 2>/dev/null) || at=""
    if [ -n "$at" ]; then
      ep=$(iso_to_epoch "$at" 2>/dev/null) || ep=""
      if [[ "$ep" =~ ^[0-9]+$ ]]; then
        age=$(( (now - ep) / 60 ))
        [ "$age" -le "$maxm" ] || continue
      fi
    fi
    printf '%s\n' "$name"
  done <<< "$(_tr_name_lines "$names")"
}

# test_rerun_precheck_live STATE_FILE REPO SHA FAILING_NAMES: read-only check used by precheck-health.sh. Returns 0 when
# every failing required check has an unfinished testReruns entry for SHA whose run is really still live; 1 otherwise.
# Uses only the forge layer and jq.
test_rerun_precheck_live() { # STATE_FILE REPO SHA FAILING_NAMES
  local sf=$1 repo=$2 sha=$3 names=$4 name entry run_ids="" rid detail status seen
  [ -f "$sf" ] || return 1
  jq -e '.testReruns | type == "object"' "$sf" >/dev/null 2>&1 || return 1
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    entry=$(jq -c --arg s "$sha" --arg c "$name" '.testReruns[$s][$c] // empty' "$sf" 2>/dev/null) || return 1
    [ -n "$entry" ] || return 1
    if ! printf '%s' "$entry" | jq -e '(.result // null) == null and ((.phase // "") == "requested" or (.phase // "") == "stopping") and ((.runId // 0) > 0)' >/dev/null 2>&1; then
      return 1
    fi
    rid=$(printf '%s' "$entry" | jq -r '.runId')
    case "
$run_ids
" in *"
$rid
"*) ;; *) run_ids="${run_ids}${run_ids:+
}$rid";; esac
  done <<< "$(_tr_name_lines "$names")"
  [ -n "$run_ids" ] || return 1
  while IFS= read -r rid; do
    [ -n "$rid" ] || continue
    detail=$(cr_run_detail "$repo" "$rid" 2>/dev/null) || return 1
    status=$(printf '%s' "$detail" | jq -r '.status // ""' 2>/dev/null) || return 1
    [ -n "$status" ] || return 1
    [ "$status" != completed ] || return 1
  done <<< "$run_ids"
  return 0
}
