#!/bin/bash
# setup/report.sh [--sf DIR] [--out FILE] [--online]
# Write one local markdown report about this machine and this factory install for a bug report.
# It uploads nothing and sends nothing: the only outside calls are version reads, gh auth status and
# the read-only calls setup/doctor.sh makes. Every value comes from the emit allowlist below, and the
# draft is refused when setup/lib-secret.sh matches it or when a private value from the policy matches.
# It exits 0 when the install is half finished or the policy is broken; only a missing jq stops it.
#   --sf DIR    report on an install in another folder (default ~/.orca/software-factory)
#   --out FILE  write to FILE and refuse to overwrite an existing file
#   --online    run setup/doctor.sh with online checks (default is --offline)
#   -h, --help  show this help
SF="$HOME/.orca/software-factory"; OUT=""; ONLINE=0
while [ $# -gt 0 ]; do case "$1" in
  --sf) [ $# -ge 2 ] || { echo "report: --sf needs a directory" >&2; exit 2; }; SF="$2"; shift;;
  --out) [ $# -ge 2 ] || { echo "report: --out needs a file" >&2; exit 2; }; OUT="$2"; shift;;
  --online) ONLINE=1;;
  -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
  *) echo "unknown option: $1" >&2; exit 2;;
esac; shift; done

HERE="$(cd "$(dirname "$0")" && pwd)"
command -v jq >/dev/null 2>&1 || { echo "report: jq not installed; cannot build a report. Stopping." >&2; exit 1; }
. "$HERE/lib-version.sh" || { echo "missing setup/lib-version.sh next to setup/report.sh" >&2; exit 1; }
. "$HERE/lib-secret.sh" || { echo "missing setup/lib-secret.sh next to setup/report.sh" >&2; exit 1; }

POLICY="$SF/intake-policy.json"
DRAFT=""; GATE=""; LINKSRC=""; UNKNOWN_POLICY=0
trap '[ -n "$DRAFT" ] && [ -f "$DRAFT" ] && rm -f "$DRAFT"; [ -n "$GATE" ] && [ -f "$GATE" ] && rm -f "$GATE"; [ -n "$LINKSRC" ] && [ -f "$LINKSRC" ] && rm -f "$LINKSRC"' EXIT

if [ -n "$OUT" ]; then
  case "$OUT" in /*) ;; *) OUT="$PWD/$OUT";; esac
  if [ -e "$OUT" ]; then echo "report: refusing to overwrite existing file: $OUT" >&2; exit 1; fi
fi

# Fixed messages from setup/doctor.sh that carry no variable data. Test 10 keeps this list in step with doctor.sh.
DOCTOR_STATIC_MESSAGES=(
  "bash is not installed"
  "jq is not installed"
  "git is not installed"
  "gh is not installed"
  "glab is not installed"
  "orca is not on PATH"
  "install folder does not exist"
  "no install snapshot (snapshot/manifest.json missing or unreadable)"
  "install snapshot has no recorded template commit"
  "install does not record a factory version (unknown)"
  "this clone has no readable VERSION file"
  "no repository uses GitHub; skipping the gh check"
  "no repository uses GitLab; skipping the glab check"
  "shim folder missing (posted text will not be cleaned of em dashes)"
  "docker-ok.sh helper not found; cannot check whether docker is usable"
  "docker is installed but its daemon is not answering (hung); workers are told to skip docker checks"
  "docker is installed but its daemon is not running (down)"
  "docker is not installed (missing); workers are told to skip docker checks"
)

is_ver() { [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; }
is_int() { [[ "$1" =~ ^[0-9]+$ ]]; }
is_num() { [[ "$1" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; }
is_bool() { case "$1" in true|false) return 0;; *) return 1;; esac; }
is_stage_item() { [[ "$1" =~ ^([a-z][a-z0-9-]*|<unknown>)$ ]]; }
is_stage_list() {
  case "$1" in none) return 0;; esac
  # Runs the word split in a subshell so "set -f" (needed because an unquoted $val would otherwise
  # glob-expand a literal * or [ against files in the current folder) never leaks past this call,
  # even when an item fails and the loop exits early.
  local val="$1"
  (
    local IFS=',' item first=1
    set -f
    for item in $val; do
      item="${item# }"
      is_stage_item "$item" || exit 1
      first=0
    done
    [ "$first" = 0 ]
  )
}

# The only limits.* and reconciliation.* keys this command names, taken from policy/intake-policy.example.json,
# docs/GLOSSARY.md and the scripts that read them (bin/findings.sh reads limits.maxReviewRounds, which the example
# policy omits). Any other key under limits or reconciliation is never printed by name (F1).
policy_known_limit() {
  case "$1" in
    limits.autoExtraReviewRounds|limits.ciWaitMaxMinutes|limits.hours|limits.maxClashRounds|limits.maxConcurrentChecks|limits.maxConcurrentImplementations|limits.maxContextTokens|limits.maxHeldClaims|\
    limits.maxRemediationAttempts|limits.maxReviewRounds|limits.planSplitLines|limits.stageTimeoutMinutes|\
    limits.workerHardCapMinutes|limits.workerSilenceMinutes|\
    reconciliation.healthEveryMinutes|reconciliation.intakeEveryMinutes) return 0;;
    *) return 1;;
  esac
}

doctor_message_allowed() {
  local m
  for m in "${DOCTOR_STATIC_MESSAGES[@]}"; do [ "$m" = "$1" ] && return 0; done
  return 1
}

# Values from the install that could carry private data. The private gate checks only these, so the
# report's own fixed words (title, headings, field names and stage/category vocabularies) never refuse.
gate_add() { [ -n "${1:-}" ] && printf '%s\n' "$1" >> "$GATE"; }

emit() { # FIELD VALUE: the one writer for every dynamic value in the draft
  local field="$1" value="${2-}" key val out msg lvl k a1 a2 a3 a4 m oldifs
  case "$value" in *$'\n'*|*$'\r'*) value="<unknown>";; esac
  case "$field" in
    factory_version)
      if is_ver "$value"; then out="$value"; else out="<unknown>"; fi
      printf 'factory version: %s\n' "$out" >> "$DRAFT";;
    factory_template_commit)
      if [[ "$value" =~ ^[0-9a-f]{40}$ || "$value" == unknown ]]; then out="$value"; else out="<unknown>"; fi
      printf 'factory template commit: %s\n' "$out" >> "$DRAFT";;
    installed_version)
      case "$value" in missing|unreadable|unknown|"not installed") out="$value";; *) if is_ver "$value"; then out="$value"; else out="<unknown>"; fi;; esac
      printf 'installed version: %s\n' "$out" >> "$DRAFT";;
    installed_template_commit)
      case "$value" in missing|unreadable|unknown) out="$value";; *) if [[ "$value" =~ ^[0-9a-f]{40}$ ]]; then out="$value"; else out="<unknown>"; fi;; esac
      printf 'installed template commit: %s\n' "$out" >> "$DRAFT";;
    snapshot)
      case "$value" in missing|unreadable|ok) out="$value";; *) out="<unknown>";; esac
      printf 'snapshot: %s\n' "$out" >> "$DRAFT";;
    os)
      case "$value" in "not installed"|unreadable) out="$value";; *) if is_ver "$value"; then out="$value"; else out="<unknown>"; fi;; esac
      printf 'macOS: %s\n' "$out" >> "$DRAFT";;
    arch)
      case "$value" in x86_64|arm64|aarch64|i386|i686|unreadable|"not installed") out="$value";; *) out="<unknown>";; esac
      printf 'architecture: %s\n' "$out" >> "$DRAFT";;
    tool_orca|tool_gh|tool_jq|tool_bash)
      case "$value" in "not installed"|unreadable|unknown) out="$value";; *) if is_ver "$value"; then out="$value"; else out="<unknown>"; fi;; esac
      case "$field" in tool_orca) key="orca";; tool_gh) key="gh";; tool_jq) key="jq";; *) key="bash";; esac
      printf '%s: %s\n' "$key" "$out" >> "$DRAFT";;
    gh_signin)
      case "$value" in "signed in"|"signed out"|"not installed"|unknown) out="$value";; *) out="<unknown>";; esac
      printf 'gh sign-in: %s\n' "$out" >> "$DRAFT";;
    linear_signin)
      case "$value" in "signed in"|"signed out"|"not checked") out="$value";; *) out="<unknown>";; esac
      printf 'linear sign-in: %s\n' "$out" >> "$DRAFT";;
    doctor_mode)
      case "$value" in offline|online) out="$value";; *) out="<unknown>";; esac
      printf 'doctor mode: %s\n' "$out" >> "$DRAFT";;
    doctor_exit)
      if is_int "$value" || [ "$value" = unknown ]; then out="$value"; else out="<unknown>"; fi
      printf 'doctor exit code: %s\n' "$out" >> "$DRAFT";;
    doctor_result)
      if [[ "$value" =~ ^[0-9]+\ passed,\ [0-9]+\ warnings,\ [0-9]+\ failed$ ]] || [ "$value" = unknown ]; then out="$value"; else out="<unknown>"; fi
      printf 'RESULT: %s\n' "$out" >> "$DRAFT";;
    doctor_section)
      if [[ "$value" =~ ^[0-9A-Za-z][0-9A-Za-z\ .,()_-]*:\ [0-9]+\ pass,\ [0-9]+\ warn,\ [0-9]+\ fail$ ]]; then out="$value"; else out="<unknown>"; fi
      printf -- '- %s\n' "$out" >> "$DRAFT";;
    doctor_finding)
      out="<unknown>"
      case "$value" in
        "WARN  "*) lvl="WARN"; msg="${value#WARN  }";;
        "FAIL  "*) lvl="FAIL"; msg="${value#FAIL  }";;
        *) lvl=""; msg="";;
      esac
      if [ -n "$lvl" ] && doctor_message_allowed "$msg"; then out="$value"; fi
      printf -- '- %s\n' "$out" >> "$DRAFT";;
    doctor_other)
      if [[ "$value" =~ ^[0-9]+\ other\ findings?\ in\ [0-9A-Za-z][0-9A-Za-z\ .,()_-]*$ ]]; then out="$value"; else out="<unknown>"; fi
      printf -- '- %s\n' "$out" >> "$DRAFT";;
    policy)
      case "$value" in missing|unreadable|ok) out="$value";; *) out="<unknown>";; esac
      printf 'policy: %s\n' "$out" >> "$DRAFT";;
    policy_scalar)
      key="${value%%=*}"; val="${value#*=}"; out="<unknown>"; k="$key"
      case "$key" in
        limits.*|reconciliation.*)
          if ! policy_known_limit "$key"; then
            UNKNOWN_POLICY=$((UNKNOWN_POLICY+1)); k="<unknown>"
          elif [ "$val" = __UNSET__ ]; then out="unset"
          elif is_num "$val"; then out="$val"
          elif is_bool "$val"; then out="$val"
          else out="<set>"; fi;;
        *)
          if [ "$val" = __UNSET__ ]; then
            out="unset"
          else
            case "$key" in
              version|merge.requiredCheckCount|stageRouting.botReplyTimeoutMinutes)
                if is_int "$val"; then out="$val"; fi;;
              enabled|overlap.enabled|watch.enabled|ideas.enabled|scoring.enabled|merge.humanApprovalRequired|merge.allowBotMerge|prComments.noEmDashes)
                if is_bool "$val"; then out="$val"; fi;;
              mode) if [ "$val" = hybrid ]; then out="$val"; fi;;
              prScreenshots) case "$val" in off|ui-only|always) out="$val";; esac;;
              merge.method) if [ "$val" = squash ]; then out="$val"; fi;;
              merge.mode) case "$val" in auto|onApproval) out="$val";; esac;;
              stageRouting.codeReviewer) case "$val" in worker|bot) out="$val";; esac;;
              *) k="<unknown>";;
            esac
          fi;;
      esac
      [ "$k" = "<unknown>" ] || printf '%s: %s\n' "$k" "$out" >> "$DRAFT";;
    policy_count)
      key="${value%%=*}"; val="${value#*=}"
      case "$key" in repositories|linear.teams|linear.projects|stages.skip|"stages.skip count") ;; *) key="<unknown>";; esac
      if is_int "$val"; then out="$val"; else out="<unknown>"; fi
      printf '%s: %s\n' "$key" "$out" >> "$DRAFT";;
    stage_list)
      key="${value%%=*}"; val="${value#*=}"
      case "$key" in
        stages.skip|repository\ [0-9]*\ stages.skip) ;;
        *) key="<unknown>";;
      esac
      if is_stage_list "$val"; then out="$val"; else out="<unknown>"; fi
      printf '%s: %s\n' "$key" "$out" >> "$DRAFT";;
    model_list)
      key="${value%%=*}"; val="${value#*=}"
      if [[ "$key" =~ ^models\.([A-Za-z][A-Za-z0-9_-]*)$ ]] && model_role_known "${BASH_REMATCH[1]}"; then :
      elif [[ "$key" =~ ^ideas\.models\.([A-Za-z][A-Za-z0-9_-]*)$ ]] && idea_model_role_known "${BASH_REMATCH[1]}"; then :
      else
        UNKNOWN_POLICY=$((UNKNOWN_POLICY+1)); return 0
      fi
      if [ "$val" = none ] || [[ "$val" =~ ^([A-Za-z0-9][A-Za-z0-9._/-]*|<model>)(,\ ([A-Za-z0-9][A-Za-z0-9._/-]*|<model>))*$ ]]; then out="$val"; else out="<unknown>"; fi
      if [ "$out" != none ] && [ "$out" != "<unknown>" ]; then
        oldifs="$IFS"; IFS=','
        for m in $out; do
          m="${m# }"
          case "$m" in "<model>"|"") ;; *) gate_add "$m";; esac
        done
        IFS="$oldifs"
      fi
      printf '%s: %s\n' "$key" "$out" >> "$DRAFT";;
    repo_field)
      k="${value%% *}"; val="${value#* }"
      field="${val%% *}"; val="${val#* }"
      case "$field" in forge|allowBotMerge|requiredCheckCount|preMergeStatus|stages.skip) ;; *) field="<unknown>";; esac
      out="<unknown>"
      case "$field" in
        forge) case "$val" in github|gitlab|"<unknown>") out="$val";; esac;;
        allowBotMerge) case "$val" in true|false|"not set"|"<unknown>") out="$val";; esac;;
        requiredCheckCount) if is_int "$val" || [ "$val" = "not set" ] || [ "$val" = "<unknown>" ]; then out="$val"; fi;;
        preMergeStatus) case "$val" in set|unset) out="$val";; esac;;
        stages.skip) if is_stage_list "$val"; then out="$val"; fi;;
      esac
      if is_int "$k"; then idx="$k"; else idx=0; fi
      if [ "$idx" -gt 0 ] 2>/dev/null; then printf 'repository %s %s: %s\n' "$idx" "$field" "$out" >> "$DRAFT"; else printf 'repository <unknown> %s: %s\n' "$field" "$out" >> "$DRAFT"; fi;;
    claim_row)
      if [[ "$value" =~ ^([a-z][a-z0-9-]*|other|<unknown>)\ (impl|idea)\ [0-9]+\ [0-9]+$ ]]; then out="$value"; else out="other impl 0 0"; fi
      read -r a1 a2 a3 a4 <<< "$out"
      printf '| %s | %s | %s | %s |\n' "$a1" "$a2" "$a3" "$a4" >> "$DRAFT";;
    hold_count)
      k="${value%% *}"; val="${value#* }"
      case "$k" in overlap-pr|overlap-issue|blocker|waiting-pr|waiting-issue|owner) ;; *) k="<unknown>";; esac
      if is_int "$val"; then out="$val"; else out="<unknown>"; fi
      printf 'hold kind %s: %s\n' "$k" "$out" >> "$DRAFT";;
    claims)
      case "$value" in missing|unreadable|ok) out="$value";; *) out="<unknown>";; esac
      printf 'claims: %s\n' "$out" >> "$DRAFT";;
    claim_total)
      if is_int "$value"; then out="$value"; else out="<unknown>"; fi
      printf 'live claims: %s\n' "$out" >> "$DRAFT";;
    logs)
      case "$value" in missing|empty|unreadable|ok) out="$value";; *) out="<unknown>";; esac
      printf 'logs: %s\n' "$out" >> "$DRAFT";;
    log_lines|error_total|errors_shown)
      if is_int "$value"; then out="$value"; else out="<unknown>"; fi
      case "$field" in log_lines) key="log lines";; error_total) key="error entries in window";; *) key="errors shown";; esac
      printf '%s: %s\n' "$key" "$out" >> "$DRAFT";;
    error_row)
      k="${value%% *}"; val="${value#* }"; field="${val%% *}"; val="${val#* }"
      if [[ "$k" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then :; else k="<unknown>"; fi
      log_stage_known "$field" || field="other"
      case "$val" in worker-start-failed|claim-busy|stage-timeout|needs-human|removal-failed|merge-blocked|unreadable-state|model-failed|stop|other) ;; *) val="other";; esac
      printf '| %s | %s | %s |\n' "$k" "$field" "$val" >> "$DRAFT";;
    *) printf '<unknown>: <unknown>\n' >> "$DRAFT";;
  esac
}

version_token() { printf '%s' "$1" | tr '\n' ' ' | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)*' | head -n 1 || true; }
tool_version() { # COMMAND FIELD
  local cmd="$1" field="$2" out rc tok
  if ! command -v "$cmd" >/dev/null 2>&1; then emit "$field" "not installed"; return; fi
  out=$("$cmd" --version 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ]; then emit "$field" unreadable; return; fi
  tok=$(version_token "$out")
  if [ -n "$tok" ]; then emit "$field" "$tok"; else emit "$field" unreadable; fi
}

STAGE_VOCAB=""
for f in "$HERE"/../ofs/stages/*.md; do
  [ -f "$f" ] || continue
  b=$(basename "$f" .md)
  case " $STAGE_VOCAB " in *" $b "*) ;; *) STAGE_VOCAB="$STAGE_VOCAB $b";; esac
done
if [ -z "$STAGE_VOCAB" ]; then STAGE_VOCAB=" architect claim code-review develop escalate finish idea-claim idea-criteria idea-design idea-post idea-split install-fix merge-gate open-pr qa remediate spec-check triage"; fi
for extra_stage in spec claimed awaiting-approval merge-queue merging ci-wait review fix dev score root-cause; do
  case " $STAGE_VOCAB " in *" $extra_stage "*) ;; *) STAGE_VOCAB="$STAGE_VOCAB $extra_stage";; esac
done
STAGE_VOCAB="${STAGE_VOCAB# }"
KNOWN_LOG_STAGES="approvals backup cleanup clear-approval finish fix handback idea-claim idea-criteria idea-design idea-list idea-post idea-project idea-split intake intake-pause lock merge mergeability overlap pr recover release-holds remediate resolve-threads review review-comment score skip watch watchdog worker"
# A log line's stage is printed only when it is a claim stage or one of the stage names bin/ and prechecks/ log
# writers use; anything else (an agent-written value, a stray ticket key, no stage at all) prints as "other" (F2).
log_stage_known() { stage_known "$1" && return 0; case " $KNOWN_LOG_STAGES " in *" $1 "*) return 0;; *) return 1;; esac; }
# The model roles the installed policy template defines under models and ideas.models. A role outside this
# vocabulary is counted as an unknown policy setting instead of being printed by name (F1).
MODEL_ROLES=" factory-lead architect spec-validator developer qa-validator code-reviewer pr-maintenance triage escalation "
IDEA_MODEL_ROLES=" design criteria "
model_role_known() { case "$MODEL_ROLES" in *" $1 "*) return 0;; *) return 1;; esac; }
idea_model_role_known() { case "$IDEA_MODEL_ROLES" in *" $1 "*) return 0;; *) return 1;; esac; }
STAGES_JSON=$(printf '%s' "$STAGE_VOCAB" | tr ' ' '\n' | jq -Rsc 'split("\n") | map(select(length>0))')
stage_norm() { case " $STAGE_VOCAB " in *" $1 "*) printf '%s' "$1";; *) printf '<unknown>';; esac; }
stage_known() { case " $STAGE_VOCAB " in *" $1 "*) return 0;; *) return 1;; esac; }
norm_stage_text() {
  local input="$1" out="" ln n
  while IFS= read -r ln; do
    [ -n "$ln" ] || continue
    n=$(stage_norm "$ln")
    if [ -z "$out" ]; then out="$n"; else out="$out, $n"; fi
  done <<< "$input"
  [ -n "$out" ] || out="none"
  printf '%s' "$out"
}

DRAFT=$(mktemp "${TMPDIR:-/tmp}/factory-report.XXXXXX") || { echo "report: cannot create a temporary draft" >&2; exit 1; }
GATE=$(mktemp "${TMPDIR:-/tmp}/factory-report.XXXXXX") || { rm -f "$DRAFT"; DRAFT=""; echo "report: cannot create a temporary draft" >&2; exit 1; }
chmod 600 "$DRAFT" "$GATE" 2>/dev/null || true

# Values read from the install that could carry private data, collected into the deny list used by
# the private-value gate near the end of the script. Declared here, ahead of the Policy section,
# so the model id gate below can tell whether this harvest actually succeeded.
PRIV_VALUES=""
priv_add() {
  local v="$1"
  [ -n "$v" ] || return 0
  [ "${#v}" -ge 2 ] || return 0
  case "$v" in "/"|"~"|".") return 0;; esac
  PRIV_VALUES="$PRIV_VALUES$v"$'\n'
}
priv_add "$HOME"
priv_add "$(id -un 2>/dev/null)"

# Run setup/doctor.sh once, before any section is written, so its Linear read (online only) can back the
# linear sign-in line next to gh sign-in below; its own counts are emitted later, under "## Doctor".
DOC_OUT=""; DOC_RC=unknown
if [ -f "$HERE/doctor.sh" ]; then
  if [ "$ONLINE" = 1 ]; then DOC_OUT=$(bash "$HERE/doctor.sh" --sf "$SF" 2>&1); DOC_RC=$?
  else DOC_OUT=$(bash "$HERE/doctor.sh" --offline --sf "$SF" 2>&1); DOC_RC=$?; fi
fi
LINEAR_SIGNIN="not checked"
if [ "$ONLINE" = 1 ]; then
  if printf '%s\n' "$DOC_OUT" | grep -qE '^PASS  orca can read Linear team '; then LINEAR_SIGNIN="signed in"
  elif printf '%s\n' "$DOC_OUT" | grep -qE '^FAIL  orca cannot read Linear team '; then LINEAR_SIGNIN="signed out"
  fi
fi

printf '%s\n' "# Orca Software Factory report" "" "This file is written for sharing. It was not uploaded or sent anywhere. Read it before sharing it." "" "## Versions" >> "$DRAFT"

# 1. Versions
emit factory_version "$(template_version)"
emit factory_template_commit "$(template_commit)"
SNAP="$SF/snapshot/manifest.json"
if [ ! -f "$SNAP" ]; then
  emit snapshot missing
  emit installed_version missing
  emit installed_template_commit missing
elif ! jq -e . "$SNAP" >/dev/null 2>&1; then
  emit snapshot unreadable
  emit installed_version unreadable
  emit installed_template_commit unreadable
else
  emit snapshot ok
  emit installed_version "$(jq -r '.version // empty' "$SNAP" 2>/dev/null)"
  emit installed_template_commit "$(jq -r '.templateCommit // empty' "$SNAP" 2>/dev/null)"
fi
if command -v sw_vers >/dev/null 2>&1; then
  OS_RAW=$(sw_vers -productVersion 2>/dev/null); OS_RC=$?
  if [ "$OS_RC" -ne 0 ]; then emit os unreadable; else emit os "$(version_token "$OS_RAW")"; fi
else emit os "not installed"; fi
if command -v uname >/dev/null 2>&1; then
  ARCH_RAW=$(uname -m 2>/dev/null); ARCH_RC=$?
  if [ "$ARCH_RC" -ne 0 ]; then emit arch unreadable; else emit arch "$ARCH_RAW"; fi
else emit arch "not installed"; fi
tool_version orca tool_orca
tool_version gh tool_gh
tool_version jq tool_jq
emit tool_bash "$(version_token "$BASH_VERSION")"
if command -v gh >/dev/null 2>&1; then
  if gh auth status >/dev/null 2>&1; then emit gh_signin "signed in"; else emit gh_signin "signed out"; fi
else emit gh_signin "not installed"; fi
emit linear_signin "$LINEAR_SIGNIN"

# 2. Doctor result
printf '%s\n' "" "## Doctor" >> "$DRAFT"
if [ "$ONLINE" = 1 ]; then emit doctor_mode online; else emit doctor_mode offline; fi
emit doctor_exit "$DOC_RC"
DOC_RESULT=$(printf '%s\n' "$DOC_OUT" | sed -nE 's/^RESULT: ([0-9]+ passed, [0-9]+ warnings, [0-9]+ failed)$/\1/p' | tail -n 1)
emit doctor_result "${DOC_RESULT:-unknown}"
SEC_NAMES=(); SEC_P=(); SEC_W=(); SEC_F=(); SEC_O=()
sec_index() { local n="$1" i=0; while [ "$i" -lt "${#SEC_NAMES[@]}" ]; do if [ "${SEC_NAMES[$i]}" = "$n" ]; then printf '%s\n' "$i"; return 0; fi; i=$((i+1)); done; return 1; }
sec_touch() { local idx; idx=$(sec_index "$1") || { idx=${#SEC_NAMES[@]}; SEC_NAMES[$idx]="$1"; SEC_P[$idx]=0; SEC_W[$idx]=0; SEC_F[$idx]=0; SEC_O[$idx]=0; }; }
sec_inc() { local idx; idx=$(sec_index "$1"); case "$2" in p) SEC_P[$idx]=$((SEC_P[$idx]+1));; w) SEC_W[$idx]=$((SEC_W[$idx]+1));; f) SEC_F[$idx]=$((SEC_F[$idx]+1));; esac; }
sec_other() { local idx; idx=$(sec_index "$1"); SEC_O[$idx]=$((SEC_O[$idx]+1)); }
FINDINGS=""
if [ -n "$DOC_OUT" ]; then
  CUR=""
  while IFS= read -r line; do
    case "$line" in
      "== "*)
        case "$line" in
          "== 1. Tools") CUR="1. Tools";;
          "== 2. Install files in "*) CUR="2. Install files";;
          "== 3. Policy") CUR="3. Policy";;
          "== Project: "*) CUR="Project";;
          "== 4. Local checkout") CUR="4. Local checkout";;
          "== 5-8. "*) CUR="5. Forge, Linear and Orca (skipped)";;
          "== 5. "*) CUR="5. Forge (read only)";;
          "== 6. "*) CUR="6. Linear (read only)";;
          "== 7. Orca") CUR="7. Orca";;
          "== 8. Bot folders") CUR="8. Bot folders";;
          *) CUR="Other";;
        esac
        sec_touch "$CUR"; continue;;
      "PASS  "*) [ -n "$CUR" ] && sec_inc "$CUR" p; continue;;
      "WARN  "*|"FAIL  "*)
        lvl="${line%% *}"
        if [ "$lvl" = WARN ]; then msg="${line#WARN  }"; else msg="${line#FAIL  }"; fi
        if [ -z "$CUR" ]; then CUR="Other"; sec_touch "$CUR"; fi
        if [ "$lvl" = WARN ]; then sec_inc "$CUR" w; else sec_inc "$CUR" f; fi
        if doctor_message_allowed "$msg"; then
          FINDINGS="${FINDINGS}${lvl}  ${msg}"$'\n'
        else
          sec_other "$CUR"
        fi
        continue;;
    esac
  done <<< "$DOC_OUT"
fi
if [ "${#SEC_NAMES[@]}" -gt 0 ]; then
  i=0
  while [ "$i" -lt "${#SEC_NAMES[@]}" ]; do
    emit doctor_section "${SEC_NAMES[$i]}: ${SEC_P[$i]} pass, ${SEC_W[$i]} warn, ${SEC_F[$i]} fail"
    i=$((i+1))
  done
fi
if [ -n "$FINDINGS" ]; then
  while IFS= read -r line; do [ -n "$line" ] && emit doctor_finding "$line"; done <<< "$FINDINGS"
fi
i=0
while [ "$i" -lt "${#SEC_NAMES[@]}" ]; do
  if [ "${SEC_O[$i]}" -gt 0 ]; then
    if [ "${SEC_O[$i]}" = 1 ]; then emit doctor_other "1 other finding in ${SEC_NAMES[$i]}"
    else emit doctor_other "${SEC_O[$i]} other findings in ${SEC_NAMES[$i]}"; fi
  fi
  i=$((i+1))
done
printf '%s\n' "Run orca-factory doctor for the full detail." >> "$DRAFT"

# 3. Policy
printf '%s\n' "" "## Policy" >> "$DRAFT"
# try/catch keeps a parent block of the wrong type (limits.* as text, overlap as a number, and so
# on) from throwing a jq index error: it is simply treated as though the child key were absent.
pol_scalar() { jq -r "(try ($1) catch null) as \$v | if (\$v|type) == \"null\" then \"__UNSET__\" elif (\$v|type) == \"boolean\" or (\$v|type) == \"number\" then (\$v|tostring) elif (\$v|type) == \"string\" then \$v else \"\" end" "$POLICY" 2>/dev/null || true; }
if [ ! -e "$POLICY" ]; then
  emit policy missing
elif ! jq -e . "$POLICY" >/dev/null 2>&1; then
  emit policy unreadable
else
  emit policy ok
  # Harvest the install's own private values before anything that depends on them (the model id
  # gate below) is decided. A wrongly typed block here (repositories as a list, linear or overlap
  # as a scalar, a null) is already guarded field by field, but if this read ever fails anyway,
  # the safer choice that still lets the report finish is to leave the model ids out rather than
  # print them against an incomplete deny list (part 3 of the claims/logs/policy robustness fix).
  PRIV_READABLE=1
  PRIV_RAW=$(jq -r '
    (.repositories // {} | if type=="object" then . else {} end) as $repos |
    ($repos | keys[]),
    ($repos | .[] | if type=="object" then (.github, .gitlab, .project, .host, .path, .checksRe, .slug) else empty end),
    # Each "/"-separated part of github, gitlab and project (the account or group name, any
    # subgroup, and the repository basename) is added on its own, not only as the whole value,
    # so a model id naming just the basename or just the account still hits the deny list (F1
    # continued: PRRT_kwDOWSLb787I5ADm).
    ($repos | .[] | if type=="object" then ((.github // "") | select(length>0) | splits("/")) else empty end),
    ($repos | .[] | if type=="object" then ((.gitlab // "") | select(length>0) | splits("/")) else empty end),
    ($repos | .[] | if type=="object" then ((.project // "") | select(length>0) | splits("/")) else empty end),
    ((.linear // {} | if type=="object" then . else {} end)) as $lin |
    ($lin.workspace // empty),
    (($lin.teams // [] | if type=="array" then . else [] end)[]?),
    (($lin.projects // [] | if type=="array" then . else [] end)[]?),
    (($lin.excludedTitlePrefixes // [] | if type=="array" then . else [] end)[]?),
    (($lin.excludedProjects // [] | if type=="array" then . else [] end)[]?),
    ((.overlap // {} | if type=="object" then . else {} end)) as $ov |
    (($ov.ignore // [] | if type=="array" then . else [] end)[]?),
    ($repos | .[] | if type=="object" then ((.overlap // {} | if type=="object" then . else {} end).ignore // [] | if type=="array" then . else [] end)[]? else empty end)
  ' "$POLICY" 2>/dev/null)
  if [ $? -ne 0 ]; then PRIV_READABLE=0; else
    while IFS= read -r v; do priv_add "$v"; done <<< "$PRIV_RAW"
  fi
  emit policy_scalar "version=$(pol_scalar '.version')"
  emit policy_scalar "enabled=$(pol_scalar '.enabled')"
  emit policy_scalar "mode=$(pol_scalar '.mode')"
  emit policy_scalar "prScreenshots=$(pol_scalar '.prScreenshots')"
  emit policy_scalar "overlap.enabled=$(pol_scalar '.overlap.enabled')"
  emit policy_scalar "watch.enabled=$(pol_scalar '.watch.enabled')"
  emit policy_scalar "ideas.enabled=$(pol_scalar '.ideas.enabled')"
  emit policy_scalar "scoring.enabled=$(pol_scalar '.scoring.enabled')"
  emit policy_scalar "merge.humanApprovalRequired=$(pol_scalar '.merge.humanApprovalRequired')"
  emit policy_scalar "merge.allowBotMerge=$(pol_scalar '.merge.allowBotMerge')"
  emit policy_scalar "merge.method=$(pol_scalar '.merge.method')"
  emit policy_scalar "merge.mode=$(pol_scalar '.merge.mode')"
  emit policy_scalar "merge.requiredCheckCount=$(pol_scalar '.merge.requiredCheckCount')"
  emit policy_scalar "stageRouting.codeReviewer=$(pol_scalar '.stageRouting.codeReviewer')"
  emit policy_scalar "stageRouting.botReplyTimeoutMinutes=$(pol_scalar '.stageRouting.botReplyTimeoutMinutes')"
  emit policy_scalar "prComments.noEmDashes=$(pol_scalar '.prComments.noEmDashes')"
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    emit policy_scalar "limits.$k=$v"
  done <<< "$(jq -r '.limits // {} | if type=="object" then to_entries[] | select(.value != null and (.value|type)!="object" and (.value|type)!="array") | [(.key|tostring), (.value|tostring)] | @tsv else empty end' "$POLICY" 2>/dev/null)"
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    emit policy_scalar "reconciliation.$k=$v"
  done <<< "$(jq -r '.reconciliation // {} | if type=="object" then to_entries[] | select(.value != null and (.value|type)!="object" and (.value|type)!="array") | [(.key|tostring), (.value|tostring)] | @tsv else empty end' "$POLICY" 2>/dev/null)"
  emit policy_count "repositories=$(jq -r '(.repositories // {}) | if type=="object" then length else 0 end' "$POLICY" 2>/dev/null)"
  emit policy_count "linear.teams=$(jq -r '((.linear // {} | if type=="object" then . else {} end).teams // []) | if type=="array" then length else 0 end' "$POLICY" 2>/dev/null)"
  emit policy_count "linear.projects=$(jq -r '((.linear // {} | if type=="object" then . else {} end).projects // []) | if type=="array" then length else 0 end' "$POLICY" 2>/dev/null)"
  emit policy_count "stages.skip count=$(jq -r '((.stages // {} | if type=="object" then . else {} end).skip // []) | if type=="array" then length else 0 end' "$POLICY" 2>/dev/null)"

  emit stage_list "stages.skip=$(norm_stage_text "$(jq -r '(.stages // {} | if type=="object" then . else {} end).skip // [] | if type=="array" then .[] else empty end | tostring' "$POLICY" 2>/dev/null)")"

  repo_idx=0
  while IFS= read -r repo_name; do
    [ -n "$repo_name" ] || continue
    repo_idx=$((repo_idx+1))
    rf=$(jq -r --arg k "$repo_name" '
      (((.repositories // {})[$k]) | if type=="object" then . else {} end) as $r |
      [
        ($r.forge // "github" | if . == "github" or . == "gitlab" then . else "<unknown>" end),
        (if ($r | has("allowBotMerge")) then ($r.allowBotMerge | if type == "boolean" then tostring else "<unknown>" end) else "not set" end),
        (if ($r | has("requiredCheckCount")) then ($r.requiredCheckCount | if type == "number" and . == floor then tostring else "<unknown>" end) else "not set" end),
        (if (($r.preMergeStatus // null) | type) == "string" and (($r.preMergeStatus // "") | length) > 0 then "set" else "unset" end)
      ] | @tsv
    ' "$POLICY" 2>/dev/null)
    rforge="${rf%%$'\t'*}"; rest="${rf#*$'\t'}"
    rallow="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
    rcount="${rest%%$'\t'*}"; rpre="${rest#*$'\t'}"
    [ -n "$rforge" ] || rforge="<unknown>"; [ -n "$rallow" ] || rallow="<unknown>"; [ -n "$rcount" ] || rcount="<unknown>"; [ -n "$rpre" ] || rpre="unset"
    emit repo_field "$repo_idx forge $rforge"
    emit repo_field "$repo_idx allowBotMerge $rallow"
    emit repo_field "$repo_idx requiredCheckCount $rcount"
    emit repo_field "$repo_idx preMergeStatus $rpre"
    emit repo_field "$repo_idx stages.skip $(norm_stage_text "$(jq -r --arg k "$repo_name" '(((.repositories // {})[$k]) | if type=="object" then . else {} end) as $r | ((($r.stages // {}) | if type=="object" then . else {} end).skip // []) | if type=="array" then .[] else empty end | tostring' "$POLICY" 2>/dev/null)")"
  done <<< "$(jq -r '(.repositories // {}) | if type=="object" then keys_unsorted[] else empty end' "$POLICY" 2>/dev/null)"

  if [ "$PRIV_READABLE" -eq 1 ]; then
    while IFS=$'\t' read -r root role vals; do
      [ -n "$role" ] || continue
      if [ "$root" = "ideas" ]; then emit model_list "ideas.models.$role=$vals"; else emit model_list "models.$role=$vals"; fi
    done <<< "$(jq -r '
      (.models // {} | if type=="object" then . else {} end) as $m |
      ((.ideas // {} | if type=="object" then . else {} end).models // {} | if type=="object" then . else {} end) as $im |
      ([($m | to_entries[] | ["models", .key]),
        ($im | to_entries[] | ["ideas", .key])])[] |
      .[0] as $root | .[1] as $key |
      select(($key|type)=="string" and ($key|test("^[A-Za-z][A-Za-z0-9_-]*$"))) |
      (if $root == "models" then $m[$key] else $im[$key] end) as $raw |
      ($raw | if type=="array" then . else [.] end |
        map(if (type=="string") and test("^[A-Za-z0-9][A-Za-z0-9._/-]*$") then . else "<model>" end)) as $vals |
      [$root, $key, (if ($vals|length)==0 then "none" else ($vals|join(", ")) end)] | @tsv
    ' "$POLICY" 2>/dev/null)"
  else
    printf 'model ids: withheld (could not read the install'"'"'s private values to check them safely)\n' >> "$DRAFT"
  fi
fi
if [ "$UNKNOWN_POLICY" -gt 0 ]; then
  printf 'unknown policy settings: %s\n' "$UNKNOWN_POLICY" >> "$DRAFT"
fi

# 4. Claim counts by step
printf '%s\n' "" "## Claims" >> "$DRAFT"
CLAIMS_DIR="$SF/state/claims"
if [ ! -d "$CLAIMS_DIR" ]; then
  emit claims missing
else
  # Which repository (project slug) a legacy flat claim belongs to, mirroring bin/lib.sh's
  # claim_dir(): the repository whose REPO_GH equals the claim's own "repo" field, or, when
  # "repo" is empty, the first repository named in linear.projects. Best effort only: a missing
  # or unreadable policy, or an unreadable repositories block, simply means no legacy claim
  # resolves to a repository here, so none is counted, the same as it never writing a scoped
  # claim without a readable policy.
  POLICY_PROJECT_ROWS=""; POLICY_DEFAULT_PROJECT=""
  if [ -f "$POLICY" ] && jq -e . "$POLICY" >/dev/null 2>&1; then
    POLICY_DEFAULT_PROJECT=$(jq -r '.linear.projects[0] // empty' "$POLICY" 2>/dev/null)
    POLICY_PROJECT_ROWS=$(jq -r '
      (.repositories // {}) as $repos |
      ($repos | if type=="object" then keys_unsorted[] else empty end) as $pname |
      (($repos[$pname]) | if type=="object" then . else {} end) as $r |
      ($r.forge // "github") as $forge |
      (if $forge == "gitlab" then
         (($r.host // "gitlab.com") as $h | ($r.project // "") as $p |
          if ($h|length)>0 and ($p|length)>0 then "https://\($h)/\($p)" else "" end)
       else ($r.github // "") end) as $rg |
      ($r.slug // (
         if $forge == "gitlab" then (($r.project // "") | if length>0 then (split("/") | last | ascii_downcase) else "" end)
         else (($r.github // "") | if length>0 then (split("/") | last | ascii_downcase) else "" end) end
      )) as $slug |
      select(($rg|length)>0 and ($slug|length)>0) |
      [$rg, $slug, $pname] | @tsv
    ' "$POLICY" 2>/dev/null)
  fi
  legacy_claim_owning_slug() { # REPO_FIELD (may be empty) -> prints the owning project slug, fails when none
    local owner="$1" rg slug pname
    if [ -n "$owner" ]; then
      while IFS=$'\t' read -r rg slug pname; do
        [ -n "$rg" ] || continue
        [ "$rg" = "$owner" ] && { printf '%s\n' "$slug"; return 0; }
      done <<< "$POLICY_PROJECT_ROWS"
      return 1
    fi
    [ -n "$POLICY_DEFAULT_PROJECT" ] || return 1
    while IFS=$'\t' read -r rg slug pname; do
      [ -n "$rg" ] || continue
      [ "$pname" = "$POLICY_DEFAULT_PROJECT" ] && { printf '%s\n' "$slug"; return 0; }
    done <<< "$POLICY_PROJECT_ROWS"
    return 1
  }
  # One record per claim file, every field coerced to a safe, known type regardless of what the
  # file actually holds, so a single malformed record (a non-string stage such as 42, a null, a
  # list) can never abort the aggregation jq below for every other claim. A present-but-unusable
  # stage still counts as one live claim, shown as "<unknown>"; a genuinely absent stage keeps the
  # existing "not yet claimed" exclusion. claim_record prints nothing and fails for a file that is
  # not valid JSON or whose top level is not an object, so the caller can count it as unreadable.
  claim_record() {
    local out rc
    out=$(jq -c '
      if type != "object" then empty else {
        stage: (if (has("stage")|not) then "" elif (.stage|type)=="string" then .stage else "<unknown>" end),
        kind: (if (.kind|type)=="string" then .kind else "" end),
        onHold: (if (.onHold|type)=="boolean" then .onHold else false end),
        overlapPr: (.overlapPr // null),
        overlapIssue: (.overlapIssue // null),
        blockerIssue: (.blockerIssue // null),
        waitingForPr: (.waitingForPr // null),
        waitingForIssue: (.waitingForIssue // null),
        repo: (if (.repo|type)=="string" then .repo else "" end)
      } end
    ' "$1" 2>/dev/null)
    rc=$?
    [ "$rc" -eq 0 ] && [ -n "$out" ] || return 1
    printf '%s\n' "$out"
  }
  CLAIM_RECORDS=""; CLAIM_BAD=0
  for cf in "$CLAIMS_DIR"/*/*/state.json; do
    [ -f "$cf" ] || continue
    if rec=$(claim_record "$cf"); then
      CLAIM_RECORDS="$CLAIM_RECORDS$rec"$'\n'
    else
      CLAIM_BAD=$((CLAIM_BAD+1))
    fi
  done
  # A legacy flat claim (state/claims/<KEY>/state.json) is counted only when its owning repository
  # has no scoped claim of its own for the same key; once that repository's scoped claim exists,
  # bin/lib.sh's claim_dir() always uses it instead, and bin/claimctl.sh's claim_rows() never
  # counts the legacy one in its place. A key with no owning repository is never counted, same as
  # claim_rows(). The same key scoped under two different repositories still counts twice: this
  # loop only ever drops a legacy entry, never a scoped one.
  for cf in "$CLAIMS_DIR"/*/state.json; do
    [ -f "$cf" ] || continue
    cdir=${cf%/*}; ckey=${cdir##*/}
    if ! rec=$(claim_record "$cf"); then
      CLAIM_BAD=$((CLAIM_BAD+1))
      continue
    fi
    cowner=$(jq -r 'if (.repo|type)=="string" then .repo else empty end' "$cf" 2>/dev/null)
    cslug=$(legacy_claim_owning_slug "$cowner") || continue
    [ -d "$CLAIMS_DIR/$cslug/$ckey" ] && continue
    CLAIM_RECORDS="$CLAIM_RECORDS$rec"$'\n'
  done
  # $st is always a string by construction of claim_record above (either a real stage, "" for a
  # genuinely unclaimed record, or the literal "<unknown>" for a present-but-unusable stage), so
  # startswith() below can never throw; "<unknown>" is kept distinct from "other" (a recognised
  # type whose value is simply outside the known stage vocabulary).
  CLAIM_OUT=$(printf '%s' "$CLAIM_RECORDS" | jq -rn --argjson stages "$STAGES_JSON" '
    def holdkind: if .onHold != true then "none"
      elif .overlapPr != null then "overlap-pr"
      elif .overlapIssue != null then "overlap-issue"
      elif .blockerIssue != null then "blocker"
      elif .waitingForPr != null then "waiting-pr"
      elif .waitingForIssue != null then "waiting-issue"
      else "owner" end;
    [ inputs | select(type=="object") |
      (.stage // "") as $st |
      select($st != "" and $st != "done" and $st != "released") |
      { stage: (if $st == "<unknown>" then "<unknown>" elif ($stages | index($st)) != null then $st else "other" end),
        kind: (if .kind == "idea" or ($st | startswith("idea-")) then "idea" else "impl" end),
        held: (.onHold == true),
        hold: holdkind } ] as $live |
    (($live | length | tostring) as $total | "TOTAL\t\($total)"),
    ($live | group_by([.stage, .kind]) | .[] |
      "ROW\t\(.[0].stage)\t\(.[0].kind)\t\(map(select(.held|not))|length)\t\(map(select(.held))|length)"),
    ($live | map(select(.held)) | group_by(.hold) | .[] | "HOLD\t\(.[0].hold)\t\(length)")
  ' 2>/dev/null)
  CLAIM_RC=$?
  if [ "$CLAIM_RC" -ne 0 ]; then
    emit claims unreadable
  else
    emit claims ok
    printf '%s\n' "| stage | kind | active | held |" "| --- | --- | --- | --- |" >> "$DRAFT"
    h_overlap_pr=0; h_overlap_issue=0; h_blocker=0; h_waiting_pr=0; h_waiting_issue=0; h_owner=0; claim_total_val=0
    # TOTAL is deferred to after every ROW line instead of emitted as soon as it is read, so
    # "live claims: N" never lands between the table header and its first row (layout fix).
    while IFS=$'\t' read -r tag a b c d; do
      case "$tag" in
        TOTAL) claim_total_val="$a";;
        ROW) emit claim_row "$a $b $c $d";;
        HOLD)
          case "$a" in
            overlap-pr) h_overlap_pr="$b";;
            overlap-issue) h_overlap_issue="$b";;
            blocker) h_blocker="$b";;
            waiting-pr) h_waiting_pr="$b";;
            waiting-issue) h_waiting_issue="$b";;
            owner) h_owner="$b";;
          esac;;
      esac
    done <<< "$CLAIM_OUT"
    emit claim_total "$claim_total_val"
    emit hold_count "overlap-pr $h_overlap_pr"
    emit hold_count "overlap-issue $h_overlap_issue"
    emit hold_count "blocker $h_blocker"
    emit hold_count "waiting-pr $h_waiting_pr"
    emit hold_count "waiting-issue $h_waiting_issue"
    emit hold_count "owner $h_owner"
  fi
  if [ "$CLAIM_BAD" -gt 0 ]; then printf 'unreadable claims: %s\n' "$CLAIM_BAD" >> "$DRAFT"; fi
fi

# 5. Recent errors
printf '%s\n' "" "## Recent errors" >> "$DRAFT"
LOG="$SF/logs/factory.jsonl"
if [ ! -e "$LOG" ]; then
  emit logs missing
  emit log_lines 0
  emit error_total 0
  emit errors_shown 0
elif [ ! -f "$LOG" ] || [ ! -r "$LOG" ]; then
  emit logs unreadable
  emit log_lines 0
  emit error_total 0
  emit errors_shown 0
else
  LOG_LINES=$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')
  is_int "${LOG_LINES:-}" || LOG_LINES=0
  emit log_lines "$LOG_LINES"
  if [ "$LOG_LINES" -eq 0 ]; then
    emit logs empty
    emit error_total 0
    emit errors_shown 0
  else
    # Every line in the window is either valid JSON holding an object or it is not: fromjson? and
    # the type=="object" check already keep a malformed line (not JSON, or JSON but an array,
    # string or number) from crashing the whole pipeline, and $badcount below counts those lines
    # instead of letting them vanish without a trace. .time, .stage and .result already fall back
    # to a safe placeholder per field when their type is wrong, so one record with a bad field can
    # never empty the rest of the table the way an untyped claim stage once could.
    ERR_OUT=$(tail -n 400 "$LOG" 2>/dev/null | jq -Rrs '
      def ordinary_result:
        test("^[[:space:]]*\"?(Intake|Health|Idea|Approval|Score) sweep:"; "i")
        or test("^cleanup: removed [0-9]+ workspace\\(s\\), [0-9]+ scoring folder\\(s\\), held [0-9]+, failed 0$"; "i")
        or test("^score failure reported for PR [0-9]+$"; "i")
        or test("^project plan skipped: missing or invalid$"; "i")
        or test("^skip: blocked by [A-Za-z0-9]+-[0-9]+ \\([^()]*\\)$"; "i")
        or test("^claim busy$"; "i")
        or test("^claim busy: install is running or another worker start is in progress$"; "i")
        or test("^skip: capacity lock busy for PR [0-9]+$"; "i")
        or test("^waiting for reviews: "; "i")
        or test("^rechecking automated reviews, rerunning merge for PR [0-9]+ \\(deadline [0-9]+ pinned on the claim\\)$"; "i")
        or test("^review wait window passed, rerunning merge for PR [0-9]+ \\(park on timeout, no release\\)$"; "i")
        or test("^late bot reply ignored: "; "i")
        or test("^resumed: handed back by the owner \\(needs-human removed\\), attempts reset to 0$"; "i")
        or test("^restored [A-Za-z0-9_-]+ on PR [0-9]+ after an earlier failed add$"; "i")
        or test("^TRIAGE: PROCEED\\b"; "i")
        or test("^bot review APPROVED\\b"; "i")
        or test("^fix worker started for PR [0-9]+(: blocker .*, round [0-9]+ of [0-9]+(, [a-z-]+ round, limit limits\\.[A-Za-z]+)?| \\(round [0-9]+ of [0-9]+\\): .*)$"; "i")
        or test("^fix worker [A-Za-z0-9_.-]+ finished( ok| cleanly)?$"; "i")
        or test("^owner-only topic(s)? matched; claim released needs-human; blocked until the owner replies$"; "i")
        or test("^PR opened https?://\\S+$"; "i");
      def errlike:
        (test("fail|error|unreadable|timeout|timed out|time limit|removal[ _-]*failed|blocked|busy|stop:|could not|cannot|warning|invalid|refused|denied"; "i")
         or test("result unknown|mergeability unknown|outcome_unknown|status (is )?unknown"; "i")
         or (test("needs[-_ ]human"; "i") and (test("needs[-_ ]human label"; "i") | not)))
        and (ordinary_result | not);
      # A scoring run that bin/score-pr.sh:score_fail or score_stopped recorded always carries the
      # structured event:"score_failed" field, even when its own result text (for example
      # "STOPPED: scorer killed by SIGTERM for PR 12") holds no word errlike above matches
      # (PRRT_kwDOWSLb787I5ADq); checking the event directly, instead of only the text, also
      # keeps working if score-pr.sh ever rewords either message.
      def score_failed_event: (.event? // "") == "score_failed";
      def cat:
        . as $entry | ($entry.result // "") as $r |
        if ($entry | score_failed_event) then
          (if ($r | test("^STOPPED\\b"; "i")) then "stop" else "other" end)
        elif ($r | test("removal[ _-]*failed"; "i")
            or ($r | test("^cleanup: removed [0-9]+ workspace\\(s\\), [0-9]+ scoring folder\\(s\\), held [0-9]+, failed [1-9][0-9]*$"; "i"))) then "removal-failed"
        elif ($r | test("claim[ _-]*busy|lock[ _-]*busy|\\bbusy\\b"; "i")) then "claim-busy"
        elif ($r | test("model[^;]*(failed|fail)|failed to start"; "i")) then "model-failed"
        elif ($r | test("worker[ _-]*start[^;]*(fail|unknown)|worker-start-failed"; "i")) then "worker-start-failed"
        elif ($r | test("timeout|timed out|time limit"; "i")) then "stage-timeout"
        elif ($r | test("merge[^;]*(did not complete|blocked|failed)|merge-blocked"; "i")) then "merge-blocked"
        elif ($r | test("needs[-_ ]human"; "i")) then "needs-human"
        elif ($r | test("unreadable|result unknown|could not read|cannot read|invalid|malformed"; "i")) then "unreadable-state"
        elif ($r | test("(^|[^a-z])stop(ped|ping)?([^a-z]|$)|stop:"; "i")) then "stop"
        else "other" end;
      (split("\n") | map(select(length>0))) as $rawlines |
      ($rawlines | map(fromjson? // null)) as $parsed0 |
      ($parsed0 | map(select(type=="object"))) as $entries |
      (($rawlines | length) - ($entries | length)) as $badcount |
      ($entries | map(select((.result | type) == "string" and ((.result | errlike) or score_failed_event)))) as $errs |
      ($errs | length | tostring) as $total |
      "TOTAL\t\($total)",
      "BADCOUNT\t\($badcount)",
      ($errs | reverse | .[:20] | .[] |
        [(.time | if type=="string" then . else "<none>" end),
         (.stage | if (type=="string" and length>0) then . else "<none>" end),
         (. | cat)] | @tsv)
    ' 2>/dev/null)
    ERR_RC=$?
    if [ "$ERR_RC" -ne 0 ]; then
      emit logs unreadable
      emit error_total 0
      emit errors_shown 0
    else
      emit logs ok
      printf '%s\n' "| time | stage | category |" "| --- | --- | --- |" >> "$DRAFT"
      shown=0
      while IFS=$'\t' read -r a b c; do
        case "$a" in
          ""|TOTAL|BADCOUNT) continue;;
          *)
            shown=$((shown+1))
            t=$(printf '%s' "$a" | tr -d '\r')
            st=$(printf '%s' "${b:-}" | tr -d '\r')
            emit error_row "$t $st ${c:-other}";;
        esac
      done <<< "$ERR_OUT"
      ERR_TOTAL=$(printf '%s\n' "$ERR_OUT" | sed -n 's/^TOTAL\t//p' | head -n 1)
      emit error_total "${ERR_TOTAL:-0}"
      emit errors_shown "$shown"
      LOG_BAD=$(printf '%s\n' "$ERR_OUT" | sed -n 's/^BADCOUNT\t//p' | head -n 1)
      is_int "${LOG_BAD:-}" || LOG_BAD=0
      if [ "$LOG_BAD" -gt 0 ]; then printf 'unreadable log lines: %s\n' "$LOG_BAD" >> "$DRAFT"; fi
    fi
  fi
fi

# Privacy gates on the finished draft, before it leaves the temporary file.
if looks_like_secret "$(cat "$DRAFT")"; then
  match_line=$(grep -nE "$SECRET_RE" "$DRAFT" | head -n 1 | cut -d: -f1)
  sec=""
  [ -n "$match_line" ] && sec=$(head -n "$match_line" "$DRAFT" | grep '^## ' | tail -n 1 | sed 's/^## //')
  echo "report: refusing to write: a value in section '${sec:-unknown}' looks like a secret; nothing was written" >&2
  rm -f "$DRAFT"; DRAFT=""; exit 1
fi

priv_section_at_line() { head -n "$1" "$DRAFT" | grep '^## ' | tail -n 1 | sed 's/^## //'; }
# Common provider and model-family words. A private value that matches a model id only through one of these
# whole parts (or, for a value of several parts, where every part is one of these words or a plain number)
# names no person or repository, so it must not refuse the report (F4); a private value that is a whole
# / - . _ : run in a model id for any other reason still does.
KNOWN_MODEL_TOKENS=" anthropic claude openai gpt chatgpt o1 o3 o4 google gemini deepseek meta llama mistral mixtral grok xai cohere command qwen alibaba glm zhipu kimi moonshot perplexity sonar groq bedrock vertex azure opencode sonnet opus haiku instant turbo flash pro mini nano agent go "
is_model_id_sep() { case "$1" in /|-|.|_|:) return 0;; *) return 1;; esac; }
is_known_model_word_or_number() {
  case "$1" in *[!0-9]*) ;; *) [ -n "$1" ] && return 0;; esac
  case "$KNOWN_MODEL_TOKENS" in *" $1 "*) return 0;; esac
  return 1
}
model_id_private_hit() { # MODEL_ID PRIV_VALUE: 0 only when PRIV_VALUE is a whole / - . _ : run in MODEL_ID
  # (case-insensitive, matched literally, never as a pattern) that is not exempt as a known model word, or,
  # for a value of several / - . _ : parts, as a compound where every part is a known model word or a number.
  local id="$1" priv="$2" id_lc priv_lc idlen privlen i sub bc ac before after found=1
  [ -n "$priv" ] || return 1
  id_lc=$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')
  priv_lc=$(printf '%s' "$priv" | tr '[:upper:]' '[:lower:]')
  idlen=${#id_lc}; privlen=${#priv_lc}
  [ "$privlen" -gt 0 ] && [ "$privlen" -le "$idlen" ] || return 1
  i=0
  while [ "$i" -le "$((idlen - privlen))" ]; do
    sub=${id_lc:i:privlen}
    if [ "$sub" = "$priv_lc" ]; then
      before=0
      if [ "$i" -gt 0 ]; then bc=${id_lc:$((i-1)):1}; is_model_id_sep "$bc" || before=1; fi
      if [ "$before" = 0 ]; then
        after=0
        if [ "$((i+privlen))" -lt "$idlen" ]; then ac=${id_lc:$((i+privlen)):1}; is_model_id_sep "$ac" || after=1; fi
        if [ "$after" = 0 ]; then found=0; break; fi
      fi
    fi
    i=$((i+1))
  done
  [ "$found" = 0 ] || return 1
  local part all_known=1 parts=0
  local IFS='/-._:'
  # set -f (noglob) stops bash from pathname-expanding priv_lc against files in the current folder
  # when it holds a literal * or [...]; it is always re-enabled right below, before any return.
  set -f
  for part in $priv_lc; do
    parts=$((parts+1))
    is_known_model_word_or_number "$part" || all_known=0
  done
  set +f
  if [ "$parts" -le 1 ]; then
    case "$KNOWN_MODEL_TOKENS" in *" $priv_lc "*) return 1;; esac
    return 0
  fi
  [ "$all_known" = 1 ] && return 1
  return 0
}
PRIV_HIT=0; PRIV_SEC=""
if [ -n "$PRIV_VALUES" ] && [ -s "$GATE" ]; then
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      if model_id_private_hit "$g" "$v"; then
        ln=$(grep -nF -- "$g" "$DRAFT" | tail -n 1 | cut -d: -f1)
        PRIV_SEC=$(priv_section_at_line "$ln"); PRIV_HIT=1; break 2
      fi
    done < "$GATE"
  done <<< "$PRIV_VALUES"
fi
if [ "$PRIV_HIT" = 0 ] && grep -Eq '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$DRAFT"; then
  ln=$(grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$DRAFT" | head -n 1 | cut -d: -f1)
  PRIV_SEC=$(priv_section_at_line "$ln"); PRIV_HIT=1
fi
if [ "$PRIV_HIT" = 0 ] && grep -Eq 'https?://' "$DRAFT"; then
  ln=$(grep -nE 'https?://' "$DRAFT" | head -n 1 | cut -d: -f1)
  PRIV_SEC=$(priv_section_at_line "$ln"); PRIV_HIT=1
fi
if [ "$PRIV_HIT" = 1 ]; then
  echo "report: refusing to write: a private value was found in section '${PRIV_SEC:-unknown}'; this is a bug, nothing was written" >&2
  rm -f "$DRAFT"; DRAFT=""; exit 1
fi

STAMP=$(date -u +%Y%m%d-%H%M%SZ)
if [ -n "$OUT" ]; then
  OUT_PATH="$OUT"
else
  if [ -d "$SF" ] && [ -w "$SF" ] && { [ ! -d "$SF/reports" ] || [ -w "$SF/reports" ]; }; then
    OUT_DIR="$SF/reports"
  else
    OUT_DIR="${TMPDIR:-/tmp}"
    OUT_DIR="${OUT_DIR%/}"
    [ -n "$OUT_DIR" ] || OUT_DIR="/"
  fi
  case "$OUT_DIR" in /*) ;; *) OUT_DIR="$PWD/$OUT_DIR";; esac
  OUT_PATH="$OUT_DIR/factory-report-$STAMP.md"
fi
OUT_PARENT=$(dirname "$OUT_PATH")
mkdir -p "$OUT_PARENT" 2>/dev/null || { echo "report: cannot create folder: $OUT_PARENT" >&2; rm -f "$DRAFT"; DRAFT=""; exit 1; }

# Move the draft next to its final name, then link it into place with ln, which fails atomically
# when the destination name already exists. A separate "does it exist" check followed by a plain
# mv can both be beaten by a file created in between, which mv then overwrites (the review's
# finding on this last step); ln never overwrites an existing target on macOS or Linux.
LINKSRC=$(mktemp "$OUT_PARENT/.factory-report.XXXXXX" 2>/dev/null) || { echo "report: cannot create a temporary file in $OUT_PARENT" >&2; rm -f "$DRAFT"; DRAFT=""; exit 1; }
chmod 600 "$LINKSRC" 2>/dev/null || true
if ! mv "$DRAFT" "$LINKSRC"; then
  echo "report: cannot write report file: $OUT_PATH" >&2; rm -f "$DRAFT" "$LINKSRC"; DRAFT=""; LINKSRC=""; exit 1
fi
DRAFT=""
if [ -n "$OUT" ]; then
  if ! ln "$LINKSRC" "$OUT_PATH" 2>/dev/null; then
    echo "report: refusing to overwrite existing file: $OUT_PATH" >&2
    rm -f "$LINKSRC"; LINKSRC=""
    exit 1
  fi
else
  n=1
  while ! ln "$LINKSRC" "$OUT_PATH" 2>/dev/null; do
    n=$((n+1))
    [ "$n" -le 1000 ] || { echo "report: cannot find a free report file name in $OUT_DIR" >&2; rm -f "$LINKSRC"; LINKSRC=""; exit 1; }
    STAMP=$(date -u +%Y%m%d-%H%M%SZ)
    OUT_PATH="$OUT_DIR/factory-report-$STAMP-$n.md"
  done
fi
rm -f "$LINKSRC"; LINKSRC=""
printf '%s\n' "$OUT_PATH"
printf '%s\n' "Read the report file before sharing it. It was not uploaded anywhere."
exit 0
