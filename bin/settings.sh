#!/bin/bash
# settings.sh show --json
# settings.sh set --json --key KEY [--repo SLUG] --old VALUE --new VALUE
# Reads and changes the four allowed settings in intake-policy.json. KEY is one of
# limits.maxConcurrentImplementations, limits.maxRemediationAttempts, allowBotMerge or prScreenshots.
# The answer is one JSON object on stdout; free text goes to stderr. See docs/SETTINGS-JSON.md.
# shellcheck disable=SC2034 # read by bin/lib.sh when sourced
FACTORY_DEFER_PROJECT=1
export FACTORY_DEFER_PROJECT
# Record this running script for installs and check the replacement marker once. A live replacement is
# reported as the documented busy JSON error after the command and --json are checked. Children must
# never inherit record-only: keep this variable unexported even when the parent exported it.
FACTORY_RUNNING_RECORD=record-only
export -n FACTORY_RUNNING_RECORD 2>/dev/null || true
HERE=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"
CHECK="$HERE/validate-policy.sh"
TMPFILE=""
LOCK_HELD=0
LOCK_OWNER="settings-$$"

usage() {
  cat >&2 <<'EOF'
Usage:
  settings.sh show --json
  settings.sh set --json --key KEY [--repo SLUG] --old VALUE --new VALUE
EOF
}

emit_error() { # EXIT CODE MESSAGE [KEY] [REPOSITORY_JSON] [CURRENT_JSON] [EFFECTIVE_JSON]
  local ec=$1 code=$2 msg=$3 key=${4:-__NONE__} repo=${5:-__NONE__} current=${6:-__NONE__} effective=${7:-__NONE__}
  jq -nc --arg code "$code" --arg msg "$msg" --arg key "$key" --arg repo "$repo" \
    --arg current "$current" --arg effective "$effective" '
    {schemaVersion:1,ok:false,changed:false,code:$code,message:$msg}
    + (if $key != "__NONE__" then {key:$key} else {} end)
    + (if $repo != "__NONE__" then {repository:($repo|fromjson)} else {} end)
    + (if $current != "__NONE__" then {current:($current|fromjson)} else {} end)
    + (if $effective != "__NONE__" then {effective:($effective|fromjson)} else {} end)
  '
  exit "$ec"
}

emit_success() { # CHANGED KEY REPOSITORY_JSON OLD_JSON NEW_JSON EFFECTIVE_JSON MORE_FREEDOM NOTES_JSON
  jq -nc --argjson changed "$1" --arg key "$2" --argjson repo "$3" \
    --argjson old "$4" --argjson new "$5" --argjson effective "$6" \
    --argjson more "$7" --argjson notes "$8" '
    {schemaVersion:1,ok:true,changed:$changed,key:$key,repository:$repo,
     old:$old,new:$new,effective:$effective,moreFreedom:$more,notes:$notes}
  '
}

policy_readable() {
  [ -f "$POL" ] && [ -r "$POL" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  jq -e 'type == "object"' "$POL" >/dev/null 2>&1
}

repo_slug_jq() {
  cat <<'EOF'
def repo_slug($v):
  ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
    | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
  | if (type == "string") and length > 0 and test("^[a-z0-9_][a-z0-9_.-]*$") then . else null end;
EOF
}

resolve_repo() { # SLUG -> prints the repository policy key, or nothing
  local filter
  filter="$(repo_slug_jq)"'
    (.repositories | if type == "object" then to_entries else [] end)
    | map(select((.value | type) == "object") | {name:.key, slug:repo_slug(.value)})
    | map(select(.slug == $slug)) | .[0].name // empty
  '
  jq -r --arg slug "$1" "$filter" "$POL" 2>/dev/null
}

replacement_busy_error() { # COMMAND ARGS...
  local cmd=$1 key="" repo_arg="" repo_name="" repo_out="null" have_key=0 have_repo=0
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --key)
        if [ $# -ge 2 ] && [ "$have_key" = 0 ]; then key=$2; have_key=1; fi
        [ $# -gt 0 ] && shift; [ $# -gt 0 ] && shift;;
      --repo)
        if [ $# -ge 2 ] && [ "$have_repo" = 0 ]; then repo_arg=$2; have_repo=1; fi
        [ $# -gt 0 ] && shift; [ $# -gt 0 ] && shift;;
      *) shift;;
    esac
  done
  if [ "$cmd" = set ] && [ "$have_key" = 1 ] && [ -n "$key" ]; then
    if [ "$have_repo" = 1 ] && [ -n "$repo_arg" ] && policy_readable; then
      repo_name=$(resolve_repo "$repo_arg")
      if [ -n "$repo_name" ]; then
        repo_out=$(jq -cn --arg slug "$repo_arg" --arg name "$repo_name" '{slug:$slug,name:$name}')
      fi
    fi
    emit_error 3 busy "An install is running. Try again in a minute." "$key" "$repo_out"
  fi
  emit_error 3 busy "An install is running. Try again in a minute."
}

LOCK_SH=""
if [ -x "$SF/bin/lock.sh" ]; then LOCK_SH="$SF/bin/lock.sh"; fi
if [ -z "$LOCK_SH" ] && [ -x "$HERE/lock.sh" ]; then LOCK_SH="$HERE/lock.sh"; fi

lock_run() {
  FACTORY_SF="$SF" FACTORY_POLICY="$POL" FACTORY_DEFER_PROJECT=1 "$LOCK_SH" "$@"
}

cleanup() {
  _factory_running_cleanup
  if [ -n "$TMPFILE" ]; then rm -f "$TMPFILE" 2>/dev/null || true; fi
  if [ "$LOCK_HELD" = 1 ]; then lock_run release settings "$LOCK_OWNER" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

acquire_settings_lock() {
  local i=0
  [ -n "$LOCK_SH" ] || return 1
  while [ "$i" -lt 10 ]; do
    if lock_run show install >/dev/null 2>&1; then return 1; fi
    if lock_run acquire settings "$LOCK_OWNER" 5 >/dev/null 2>&1; then
      if lock_run show install >/dev/null 2>&1; then
        lock_run release settings "$LOCK_OWNER" >/dev/null 2>&1 || true
        return 1
      fi
      LOCK_HELD=1
      return 0
    fi
    i=$((i+1))
    if [ "$i" -lt 10 ]; then sleep 0.1 2>/dev/null || sleep 1; fi
  done
  return 1
}

actions_enabled() {
  jq -e 'if (.dashboard | type) == "object" then
      if (.dashboard.actions | type) == "object" then (.dashboard.actions.settings == true) else false end
    else false end' "$POL" >/dev/null 2>&1
}

show_settings() {
  local filter out
  filter='
def repo_slug($v):
  ($v.slug // ((if (($v.forge // "github") == "gitlab") then ($v.project // "") else ($v.github // "") end)
    | if type == "string" then (split("/") | last // "" | ascii_downcase) else "" end))
  | if (type == "string") and length > 0 and test("^[a-z0-9_][a-z0-9_.-]*$") then . else null end;
def valid_limit($v): (($v | type) == "number") and $v >= 1 and $v == ($v | floor);
def valid_shots($v): ($v == "off" or $v == "ui-only" or $v == "always");
def actions_on($root):
  if ($root.dashboard | type) == "object" then
    if ($root.dashboard.actions | type) == "object" then ($root.dashboard.actions.settings == true) else false end
  else false end;
def locked($v): (($v | type) == "object") and ($v | has("allowBotMergeLocked")) and ($v.allowBotMergeLocked != false);
def global_merge_on($root): (($root.merge | type) == "object") and ($root.merge.allowBotMerge == true);
def can_allow_true($root; $r):
  if global_merge_on($root) then
    ((if ($r | has("mergeMode")) then $r.mergeMode else $root.merge.mode end) == "onApproval")
  else false end;
def limit_row($root; $on; $key; $field; $min; $max; $default):
  (if ($root.limits | type) == "object" and ($root.limits | has($field)) then $root.limits[$field] else null end) as $val
  | ((($root.limits | type) == "object") and ($root.limits | has($field))
     and (($val | type) == "number") and $val >= 0 and $val == ($val | floor)) as $usable
  | (if valid_limit($val) then $val else $default end) as $eff
  | {key:$key, repository:null, type:"integer", min:$min, max:$max,
     value:$val, effective:$eff,
     source:(if valid_limit($val) then "policy" else "default" end),
     editable:($on and $usable),
     notEditableReason:(if ($usable | not) then "missing" elif ($on | not) then "switch-off" else null end),
     moreFreedomWhen:"increase"};
. as $root
| actions_on($root) as $on
| ([limit_row($root; $on; "limits.maxConcurrentImplementations"; "maxConcurrentImplementations"; 1; 20; 5),
    limit_row($root; $on; "limits.maxRemediationAttempts"; "maxRemediationAttempts"; 1; 5; 3)]) as $limits
| ((if ($root.repositories | type) == "object" then ($root.repositories | to_entries | sort_by(.key)) else [] end)
  | map(
      .key as $name
      | (if (.value | type) == "object" then .value else {} end) as $r
      | repo_slug($r) as $slug
      | (if ($r | has("allowBotMerge")) then $r.allowBotMerge else null end) as $merge_val
      | (if ($r | has("allowBotMerge")) then (($merge_val | type) == "boolean") else true end) as $merge_usable
      | locked($r) as $is_locked
      | can_allow_true($root; $r) as $can_true
      | (if global_merge_on($root) then
           (if ($r | has("allowBotMerge")) then
              (if $merge_val == true then {effective:true, source:"repository"} else {effective:false, source:"repository"} end)
            else {effective:true, source:"policy"} end)
         else {effective:false, source:"policy"} end) as $merge_eff
      | (if ($r | has("prScreenshots")) then $r.prScreenshots else null end) as $rv
      | (if ($r | has("prScreenshots")) then valid_shots($rv) else true end) as $shots_usable
      | (if ($root | has("prScreenshots")) then $root.prScreenshots else null end) as $gv
      | (if $rv != null then $rv elif $gv != null then $gv else "off" end) as $cand
      | (if valid_shots($cand) then
           (if $rv != null then {effective:$cand, source:"repository"}
            elif $gv != null then {effective:$cand, source:"policy"}
            else {effective:$cand, source:"default"} end)
         else {effective:"off", source:"default"} end) as $shots_eff
      | [{key:"allowBotMerge", repository:{slug:$slug, name:$name}, type:"boolean",
          options:(if $can_true then [true,false] else [false] end),
          value:$merge_val, effective:$merge_eff.effective, source:$merge_eff.source,
          locked:$is_locked,
          editable:($on and ($is_locked | not) and $merge_usable),
          notEditableReason:(if $is_locked then "locked" elif ($merge_usable | not) then "missing" elif ($on | not) then "switch-off" else null end),
          moreFreedomWhen:true},
         {key:"prScreenshots", repository:{slug:$slug, name:$name}, type:"string",
          options:["off","ui-only","always"],
          value:$rv, effective:$shots_eff.effective, source:$shots_eff.source,
          editable:($on and $shots_usable),
          notEditableReason:(if ($shots_usable | not) then "missing" elif ($on | not) then "switch-off" else null end),
          moreFreedomWhen:null}]
    ) | add // []) as $repos
| {schemaVersion:1, ok:true, actionsEnabled:$on, settings:($limits + $repos)}
'
  out=$(jq "$filter" "$POL" 2>/dev/null) || emit_error 3 policy-unreadable "The policy file cannot be read or is not valid JSON."
  printf '%s\n' "$out"
  exit 0
}

run_show() {
  local a json_count=0
  for a in "$@"; do
    case "$a" in
      --json) json_count=$((json_count+1));;
      *) emit_error 2 bad-arguments "The show command takes only --json.";;
    esac
  done
  if [ "$json_count" != 1 ]; then
    emit_error 2 bad-arguments "Pass --json once."
  fi
  policy_readable || emit_error 3 policy-unreadable "The policy file cannot be read or is not valid JSON."
  show_settings
}

normalize_uint() {
  printf '%s' "$1" | sed -E 's/^0+([0-9])/\1/'
}

effective_now() {
  case "$key" in
    limits.maxConcurrentImplementations|limits.maxRemediationAttempts)
      jq -c --arg k "$field" --argjson d "$def" '
        if (.limits | type) == "object" then
          (.limits[$k] as $v | if ($v | type) == "number" and $v >= 1 and $v == ($v | floor) then $v else $d end)
        else $d end' "$POL" 2>/dev/null || printf '%s' "$def";;
    allowBotMerge)
      jq -c --arg p "$repo_name" '
        if (.merge | type) == "object" and .merge.allowBotMerge == true then
          (.repositories[$p] as $r | if ($r | has("allowBotMerge")) then ($r.allowBotMerge == true) else true end)
        else false end' "$POL" 2>/dev/null || printf 'false';;
    prScreenshots)
      jq -c --arg p "$repo_name" '
        def valid_shots($v): ($v == "off" or $v == "ui-only" or $v == "always");
        (.repositories[$p]) as $r
        | (if ($r | has("prScreenshots")) then $r.prScreenshots else null end) as $rv
        | (if has("prScreenshots") then .prScreenshots else null end) as $gv
        | (if $rv != null then $rv elif $gv != null then $gv else "off" end) as $cand
        | if valid_shots($cand) then $cand else "off" end' "$POL" 2>/dev/null || printf '"off"';;
  esac
}

run_set() {
  local key="" repo_arg="" old_input="" new_input="" have_key=0 have_repo=0 have_old=0 have_new=0 json_count=0
  local is_limit=0 field="" min max def old_norm new_norm old_json="" new_json=""
  local stored_present=0 stored_json="null" old_matches=0 old_effective
  local repo_name="" repo_out="null" more=false notes='[]'
  local stamp backup_dir n pol_dir tmp_base val_out vrc old_display new_display extra
  while [ $# -gt 0 ]; do
    case "$1" in
      --json)
        json_count=$((json_count+1)); shift;;
      --key)
        if [ "$have_key" = 1 ] || [ $# -lt 2 ]; then emit_error 2 bad-arguments "--key needs one value."; fi
        key=$2; have_key=1; shift 2;;
      --repo)
        if [ "$have_repo" = 1 ] || [ $# -lt 2 ]; then emit_error 2 bad-arguments "--repo needs one value."; fi
        repo_arg=$2; have_repo=1; shift 2;;
      --old)
        if [ "$have_old" = 1 ] || [ $# -lt 2 ]; then emit_error 2 bad-arguments "--old needs one value."; fi
        old_input=$2; have_old=1; shift 2;;
      --new)
        if [ "$have_new" = 1 ] || [ $# -lt 2 ]; then emit_error 2 bad-arguments "--new needs one value."; fi
        new_input=$2; have_new=1; shift 2;;
      *)
        emit_error 2 bad-arguments "Unknown argument or unexpected value.";;
    esac
  done
  if [ "$json_count" != 1 ]; then emit_error 2 bad-arguments "Pass --json once."; fi
  if [ "$have_key" != 1 ] || [ "$have_old" != 1 ] || [ "$have_new" != 1 ]; then
    emit_error 2 bad-arguments "--key, --old and --new are required."
  fi
  case "$key" in
    limits.maxConcurrentImplementations)
      is_limit=1; field=maxConcurrentImplementations; min=1; max=20; def=5;;
    limits.maxRemediationAttempts)
      is_limit=1; field=maxRemediationAttempts; min=1; max=5; def=3;;
    allowBotMerge)
      is_limit=0; field=allowBotMerge;;
    prScreenshots)
      is_limit=0; field=prScreenshots;;
    *)
      emit_error 2 unknown-key "Unknown setting key.";;
  esac
  if [ "$is_limit" = 1 ]; then
    if [ "$have_repo" = 1 ]; then emit_error 2 bad-arguments "--repo is not allowed for a factory limit."; fi
  else
    if [ "$have_repo" != 1 ] || [ -z "$repo_arg" ]; then emit_error 2 bad-arguments "--repo is required for a repository setting."; fi
  fi
  if [ "$is_limit" = 1 ]; then
    case "$old_input" in ''|*[!0-9]*) emit_error 2 bad-value "The old value must be a whole number.";; esac
    case "$new_input" in ''|*[!0-9]*) emit_error 2 bad-value "The new value must be a whole number.";; esac
    old_norm=$(normalize_uint "$old_input")
    new_norm=$(normalize_uint "$new_input")
    if [ "${#new_norm}" -gt 2 ] || [ "$new_norm" -lt "$min" ] || [ "$new_norm" -gt "$max" ]; then
      emit_error 2 bad-value "The new value is outside the allowed range."
    fi
    old_json=$old_norm
    new_json=$new_norm
  elif [ "$field" = allowBotMerge ]; then
    case "$new_input" in true|false) ;; *) emit_error 2 bad-value "The new value must be true or false.";; esac
    case "$old_input" in true|false|unset) ;; *) emit_error 2 bad-value "The old value must be true, false or unset.";; esac
    if [ "$old_input" != unset ]; then old_json=$old_input; fi
    new_json=$new_input
  else
    case "$new_input" in off|ui-only|always) ;; *) emit_error 2 bad-value "The new value must be off, ui-only or always.";; esac
    case "$old_input" in off|ui-only|always|unset) ;; *) emit_error 2 bad-value "The old value must be off, ui-only, always or unset.";; esac
    if [ "$old_input" != unset ]; then old_json=$(jq -cn --arg v "$old_input" '$v'); fi
    new_json=$(jq -cn --arg v "$new_input" '$v')
  fi
  policy_readable || emit_error 3 policy-unreadable "The policy file cannot be read or is not valid JSON."
  if [ "$is_limit" = 0 ]; then
    repo_name=$(resolve_repo "$repo_arg")
    if [ -z "$repo_name" ]; then emit_error 2 unknown-repository "Unknown repository." "$key" null; fi
    repo_out=$(jq -cn --arg slug "$repo_arg" --arg name "$repo_name" '{slug:$slug,name:$name}')
  fi
  if ! acquire_settings_lock; then
    emit_error 3 busy "Another change or an install is running." "$key" "$repo_out"
  fi
  policy_readable || emit_error 3 policy-unreadable "The policy file cannot be read or is not valid JSON."
  if [ "$is_limit" = 0 ]; then
    repo_name=$(resolve_repo "$repo_arg")
    if [ -z "$repo_name" ]; then emit_error 2 unknown-repository "Unknown repository." "$key" "$repo_out"; fi
  fi
  if ! actions_enabled; then
    emit_error 1 switch-off "Changing settings is off." "$key" "$repo_out"
  fi
  if [ "$is_limit" = 0 ] && [ "$field" = allowBotMerge ]; then
    if jq -e --arg p "$repo_name" '
        (.repositories[$p] | has("allowBotMergeLocked")) and (.repositories[$p].allowBotMergeLocked != false)
      ' "$POL" >/dev/null 2>&1; then
      emit_error 1 locked "Merging for this repository is locked." "$key" "$repo_out"
    fi
  fi
  if [ "$is_limit" = 0 ] && [ "$field" = allowBotMerge ] && [ "$new_input" = true ]; then
    if ! jq -e --arg p "$repo_name" '
        if (.merge | type) == "object" then
          (.merge.allowBotMerge == true) and
          ((if (.repositories[$p] | has("mergeMode")) then .repositories[$p].mergeMode else .merge.mode end) == "onApproval")
        else false end
      ' "$POL" >/dev/null 2>&1; then
      emit_error 1 approval-not-required "Turning on bot merging needs global bot merging and onApproval mode." "$key" "$repo_out"
    fi
  fi
  if [ "$is_limit" = 1 ]; then
    if jq -e --arg k "$field" '(.limits | type) == "object" and (.limits | has($k))' "$POL" >/dev/null 2>&1; then
      stored_present=1
    fi
    stored_json=$(jq -c --arg k "$field" '
      if (.limits | type) == "object" and (.limits | has($k)) then .limits[$k] else null end
    ' "$POL" 2>/dev/null) || stored_json="null"
  else
    if jq -e --arg p "$repo_name" --arg k "$field" '.repositories[$p] | has($k)' "$POL" >/dev/null 2>&1; then
      stored_present=1
    fi
    stored_json=$(jq -c --arg p "$repo_name" --arg k "$field" '
      .repositories[$p] | if has($k) then .[$k] else null end
    ' "$POL" 2>/dev/null) || stored_json="null"
  fi
  old_effective=$(effective_now)
  if [ "$old_input" = "unset" ]; then
    if [ "$is_limit" = 0 ] && [ "$stored_present" = 0 ]; then old_matches=1; fi
  elif [ "$stored_present" = 1 ] && [ -n "$old_json" ]; then
    if jq -e -n --argjson s "$stored_json" --argjson o "$old_json" '$s == $o' >/dev/null 2>&1; then
      old_matches=1
    fi
  fi
  if [ "$old_matches" != 1 ]; then
    emit_error 1 value-changed "The setting has changed since it was read." "$key" "$repo_out" "$stored_json" "$old_effective"
  fi
  if [ "$stored_present" = 1 ] && jq -e -n --argjson s "$stored_json" --argjson n "$new_json" '$s == $n' >/dev/null 2>&1; then
    emit_success false "$key" "$repo_out" "$stored_json" "$new_json" "$new_json" false '[]'
    exit 0
  fi
  more=false
  notes='[]'
  if [ "$is_limit" = 1 ]; then
    if jq -e -n --argjson n "$new_json" --argjson o "$old_effective" '$n > $o' >/dev/null 2>&1; then more=true; fi
    if jq -e -n --argjson n "$new_json" --argjson o "$old_effective" '$n < $o' >/dev/null 2>&1; then notes='["running-work-continues"]'; fi
  elif [ "$field" = allowBotMerge ]; then
    if [ "$stored_present" = 1 ] && jq -e -n --argjson s "$stored_json" --argjson n "$new_json" '$s == false and $n == true' >/dev/null 2>&1; then
      more=true
    fi
  fi
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  backup_dir="$SF/backups/settings-$stamp"
  n=1
  while [ -e "$backup_dir" ]; do
    backup_dir="$SF/backups/settings-$stamp-$n"
    n=$((n+1))
  done
  if ! mkdir -p "$backup_dir" 2>/dev/null || ! cp -p "$POL" "$backup_dir/intake-policy.json" 2>/dev/null; then
    echo "settings: could not back up the policy file" >&2
    emit_error 3 write-failed "Could not back up the policy file." "$key" "$repo_out"
  fi
  pol_dir=$(dirname "$POL")
  tmp_base="$pol_dir/.intake-policy.json.tmp.$$"
  TMPFILE="$tmp_base"
  n=1
  while [ -e "$TMPFILE" ]; do
    TMPFILE="$tmp_base.$n"
    n=$((n+1))
  done
  if ! cp -p "$POL" "$TMPFILE" 2>/dev/null; then
    echo "settings: could not create the new policy file" >&2
    emit_error 3 write-failed "Could not create the new policy file." "$key" "$repo_out"
  fi
  if [ "$is_limit" = 1 ]; then
    if ! jq --arg k "$field" --argjson v "$new_json" '
      if (.limits | type) == "object" then .limits[$k] = $v else .limits = {($k): $v} end
    ' "$POL" > "$TMPFILE" 2>/dev/null; then
      echo "settings: could not write the new policy file" >&2
      emit_error 3 write-failed "Could not write the new policy file." "$key" "$repo_out"
    fi
  else
    if ! jq --arg p "$repo_name" --arg k "$field" --argjson v "$new_json" '
      if (.repositories | type) == "object" and (.repositories | has($p)) and (.repositories[$p] | type) == "object" then
        .repositories[$p][$k] = $v
      else error("missing repository") end
    ' "$POL" > "$TMPFILE" 2>/dev/null; then
      echo "settings: could not write the new policy file" >&2
      emit_error 3 write-failed "Could not write the new policy file." "$key" "$repo_out"
    fi
  fi
  if [ ! -x "$CHECK" ]; then
    echo "settings: the policy check is missing or not executable" >&2
    emit_error 3 policy-check-failed "The policy check is missing or not executable." "$key" "$repo_out"
  fi
  vrc=0
  val_out=$("$CHECK" "$TMPFILE" 2>&1) || vrc=$?
  if [ "$vrc" != 0 ]; then
    printf '%s\n' "$val_out" | sed "s|$TMPFILE|intake-policy.json|g" >&2
    emit_error 3 policy-check-failed "The policy check failed on the new file." "$key" "$repo_out"
  fi
  if ! mv -f "$TMPFILE" "$POL" 2>/dev/null; then
    echo "settings: could not replace the policy file" >&2
    emit_error 3 write-failed "Could not replace the policy file." "$key" "$repo_out"
  fi
  TMPFILE=""
  old_display=$(printf '%s' "$stored_json" | jq -r 'if . == null then "unset" else tostring end' 2>/dev/null) || old_display=$stored_json
  new_display=$(printf '%s' "$new_json" | jq -r 'tostring' 2>/dev/null) || new_display=$new_json
  extra=$(jq -nc --arg key "$key" --arg repo "$repo_arg" --argjson old "$stored_json" --argjson new "$new_json" --argjson more "$more" '
    {event:"settings",key:$key,repository:(if $repo == "" then null else $repo end),old:$old,new:$new,moreFreedom:$more}
  ') || extra=""
  log "" settings "key=$key repository=${repo_arg:-global} old=$old_display new=$new_display moreFreedom=$more" "$extra" || true
  emit_success true "$key" "$repo_out" "$stored_json" "$new_json" "$new_json" "$more" "$notes"
  exit 0
}

if [ $# -lt 1 ]; then
  usage
  exit 2
fi
CMD=$1
shift
JSON_MODE=0
for arg in "$@"; do
  if [ "$arg" = "--json" ]; then JSON_MODE=1; fi
done
case "$CMD" in
  show)
    if [ "$JSON_MODE" != 1 ]; then usage; exit 2; fi
    if [ "${_FACTORY_UPDATE_RUNNING:-0}" = 1 ]; then replacement_busy_error show; fi
    run_show "$@";;
  set)
    if [ "$JSON_MODE" != 1 ]; then usage; exit 2; fi
    if [ "${_FACTORY_UPDATE_RUNNING:-0}" = 1 ]; then replacement_busy_error set "$@"; fi
    run_set "$@";;
  -h|--help)
    usage
    exit 0;;
  *)
    if [ "$JSON_MODE" = 1 ]; then
      emit_error 2 bad-arguments "Unknown command."
    fi
    usage
    exit 2;;
esac
