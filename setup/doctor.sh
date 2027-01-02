#!/bin/bash
# setup/doctor.sh [--offline] [--sf DIR]
# Read-only health check of an installed factory (default DIR: ~/.orca/software-factory). Run it from the root of this clone after
# setup/init.sh, and again whenever something looks wrong. It changes NOTHING: it writes no file, creates no bot, automation, label
# or worktree, and sends no comment. It only reads, and every gh and orca call goes through an allow-list that refuses anything else.
# It never asks for or prints a token. Exit 0 = no FAIL (WARN is fine), 1 = at least one FAIL.
#   --offline   skip every call to GitHub, Linear and Orca (checks only the files on this machine)
#   --sf DIR    check an install in another folder (tests)
OFFLINE=0; SF="$HOME/.orca/software-factory"
while [ $# -gt 0 ]; do case "$1" in --offline) OFFLINE=1;; --sf) SF="$2"; shift;; -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0;; *) echo "unknown option: $1" >&2; exit 2;; esac; shift; done
HERE="$(cd "$(dirname "$0")" && pwd)"; P="$SF/intake-policy.json"
pass=0; warn=0; fail=0
ok()   { echo "PASS  $1"; pass=$((pass+1)); }
wrn()  { echo "WARN  $1"; warn=$((warn+1)); }
bad()  { echo "FAIL  $1"; fail=$((fail+1)); }
hint() { echo "      -> $1"; }
. "$HERE/lib-version.sh" || { echo "missing setup/lib-version.sh next to setup/doctor.sh" >&2; exit 1; }
# ---- read-only allow-lists: the only gh and orca calls this script can make. GitHub goes through bin/forge.sh's cr_*
# functions (read only: view, list, checks, repo info, auth check), which only forge-github.sh may turn into a gh call.
# FORGE_READONLY=1 also makes every forge write function refuse, in case a future edit calls one of them by mistake.
# shellcheck disable=SC2034  # read by bin/forge.sh, sourced below
FORGE_READONLY=1
[ -r "$SF/bin/forge.sh" ] && . "$SF/bin/forge.sh"
ro_orca() { case "$1 $2 $3" in "--version "*|"linear list-issues "*|"linear team "*|"repo list "*|"bot list "*|"automations list --json"|"automations list "*|"worktree list "*) orca "$@";; *) case "$1 $2" in "--version "*|"linear list-issues"|"linear team"|"repo list"|"bot list"|"automations list"|"worktree list") orca "$@";; *) echo "doctor: blocked orca call: $*" >&2; return 99;; esac;; esac; }
# Read a merge.batch config through the installed bin/lib.sh helper bin/merge-batch.sh also uses.
batch_size_info() { # CONFIG_JSON
  local out
  out=$(FACTORY_READONLY=1 FACTORY_DEFER_PROJECT=1 FACTORY_SF="$SF" FACTORY_POLICY="$P" \
    bash -c '. "$1/bin/lib.sh" >/dev/null 2>&1 || exit 1; batch_max_size "$2"' _ "$SF" "$1" 2>/dev/null) || out=""
  case "$out" in
    *" set"|*" missing"|*" invalid") printf '%s\n' "$out";;
    *) printf '? unreadable\n';;
  esac
}

command -v jq >/dev/null 2>&1 || { echo "doctor: jq not installed; cannot even read the policy to see which forges are in use. Stopping."; echo "RESULT: $pass passed, $warn warnings, $fail failed"; exit 1; }
# Which forges any repository actually uses, read before "== 1. Tools" so gh and glab are checked only when needed:
# never ask for gh when no repository uses GitHub, and the same for glab and GitLab.
ANY_GITHUB=0; ANY_GITLAB=0
if [ -f "$P" ] && jq -e . "$P" >/dev/null 2>&1; then
  jq -e '[.repositories[]|(.forge//"github")]|index("github")!=null' "$P" >/dev/null 2>&1 && ANY_GITHUB=1
  jq -e '[.repositories[]|(.forge//"github")]|index("gitlab")!=null' "$P" >/dev/null 2>&1 && ANY_GITLAB=1
else ANY_GITHUB=1; fi   # no readable policy yet: assume GitHub so the tool check still runs (matches the old behaviour)

echo "== 1. Tools"
for c in bash jq git; do
  if command -v "$c" >/dev/null 2>&1; then ok "$c is installed"; else
    case "$c" in
      bash) bad "bash is not installed";;
      jq) bad "jq is not installed";;
      git) bad "git is not installed";;
    esac
    hint "brew install $c"
  fi
done
if [ $OFFLINE = 0 ]; then
  if [ "$ANY_GITHUB" = 1 ]; then command -v gh >/dev/null 2>&1 && ok "gh is installed" || { bad "gh is not installed"; hint "brew install gh, then run gh auth login yourself"; }
  else wrn "no repository uses GitHub; skipping the gh check"; fi
  if [ "$ANY_GITLAB" = 1 ]; then command -v glab >/dev/null 2>&1 && ok "glab is installed" || { bad "glab is not installed"; hint "brew install glab, then run glab auth login yourself for each host"; }
  else wrn "no repository uses GitLab; skipping the glab check"; fi
  command -v orca >/dev/null 2>&1 && ok "orca is on PATH" || { bad "orca is not on PATH"; hint "open Orca once and make sure its command line tool is installed"; }
fi
DOK="$SF/bin/docker-ok.sh"; [ -x "$DOK" ] || DOK="$HERE/../bin/docker-ok.sh"
if [ -x "$DOK" ]; then
  DS=$("$DOK" 2>/dev/null)
  case "$DS" in
    usable) ok "docker is usable";;
    hung) wrn "docker is installed but its daemon is not answering (hung); workers are told to skip docker checks"; hint "quit and reopen Docker Desktop, then run this check again";;
    down) wrn "docker is installed but its daemon is not running (down)"; hint "start Docker Desktop, then run this check again";;
    *) wrn "docker is not installed (missing); workers are told to skip docker checks"; hint "install Docker Desktop if you want docker-based checks";;
  esac
else wrn "docker-ok.sh helper not found; cannot check whether docker is usable"; fi

echo "== 2. Install files in $SF"
if [ ! -d "$SF" ]; then bad "install folder does not exist"; hint "run setup/init.sh first"; echo "RESULT: $pass passed, $warn warnings, $fail failed"; exit 1; fi
SNAP="$SF/snapshot/manifest.json"
if [ ! -f "$SNAP" ] || ! jq -e . "$SNAP" >/dev/null 2>&1; then
  wrn "no install snapshot (snapshot/manifest.json missing or unreadable)"
  hint "re-run setup/init.sh --force from a current clone to record one"
else
  SC=$(jq -r '.templateCommit // empty' "$SNAP")
  CC=$(template_commit)
  if [ "$CC" = unknown ]; then CC=""; fi
  if [ -z "$CC" ]; then
    wrn "cannot read this clone's HEAD to compare against the install snapshot"
  elif [ -z "$SC" ]; then
    wrn "install snapshot has no recorded template commit"
    hint "re-run setup/init.sh --force from this clone to record one"
  elif [ "$SC" != "$CC" ]; then
    wrn "install snapshot's template commit differs from this clone's HEAD ($SC vs $CC)"
    hint "run setup/init.sh upgrade from this clone to update the install while keeping your policy"
  else
    ok "install snapshot matches this clone's template commit"
  fi
  IV=$(jq -r '.version // empty' "$SNAP")
  INCOMPLETE=$(jq -r '.incompleteVersion // empty' "$SNAP")
  TV=$(template_version)
  if [ -n "$INCOMPLETE" ]; then
    echo "      factory version: installed ${IV:-unknown}, upgrade to $INCOMPLETE not finished, this clone ${TV:-unknown}"
    wrn "factory upgrade to $INCOMPLETE was not finished (installed ${IV:-unknown})"
    hint "resolve the conflicts in the files listed by setup/init.sh upgrade, then run setup/init.sh upgrade from this clone again"
  else
    echo "      factory version: installed ${IV:-unknown}, this clone ${TV:-unknown}"
    if [ -z "$IV" ]; then
      wrn "install does not record a factory version (unknown)"
      hint "run setup/init.sh upgrade from this clone to record the version"
    elif [ -z "$TV" ]; then
      wrn "this clone has no readable VERSION file"
    elif [ "$IV" = "$TV" ]; then
      ok "installed factory version matches this clone ($IV)"
    else
      wrn "installed factory version $IV differs from this clone's $TV"
      hint "resolve any conflicts from the previous upgrade, then run setup/init.sh upgrade from this clone to record the new version"
    fi
  fi
fi
for f in bin/lib.sh bin/projects.sh bin/forge.sh bin/forge-github.sh bin/forge-gitlab.sh bin/diff-checks.sh bin/checks.sh bin/merge.sh bin/merge-verify.sh bin/merge-batch.sh bin/early-batch-lib.sh bin/early-batch.sh bin/claimctl.sh bin/run.sh bin/docker-ok.sh bin/watchdog.sh bin/recover.sh bin/approvals.sh bin/release-holds.sh bin/remediate.sh \
  bin/plan-size.sh bin/plan-split-post.sh \
  bin/blockers.sh bin/idea-plan-check.sh bin/idea-project-prepare.sh bin/idea-project-record.sh bin/idea-project-verify.sh \
  bin/sweep.sh bin/eligible.sh bin/intake-start.sh bin/handoffs.sh bin/sweep-report.sh \
  precheck-intake.sh precheck-health.sh precheck-ideas.sh precheck-approvals.sh PLAYBOOK.md intake-policy.json; do
  [ -f "$SF/$f" ] && ok "$f exists" || bad "$f is missing"
done
if ls "$SF"/playbook/*.md >/dev/null 2>&1; then ok "playbook/ holds topic files"; else bad "playbook/ is missing or holds no .md topic files"; hint "re-run setup/init.sh upgrade from this clone"; fi
nx=0; for f in "$SF"/bin/*.sh "$SF"/precheck-*.sh; do [ -x "$f" ] || { nx=$((nx+1)); bad "not executable: ${f#$SF/}"; hint "chmod +x $f"; }; done
[ $nx = 0 ] && ok "all scripts are executable"
for d in state/claims state/locks logs tmp; do [ -d "$SF/$d" ] && [ -w "$SF/$d" ] && ok "$d is a writable folder" || bad "$d is missing or not writable"; done
sy=0; for f in "$SF"/bin/*.sh "$SF"/precheck-*.sh; do bash -n "$f" 2>/dev/null || { sy=$((sy+1)); bad "syntax error: ${f#$SF/}"; }; done; [ $sy = 0 ] && ok "all scripts pass bash -n"
LEFT=$(grep -rhoE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' "$SF/bin" "$SF"/precheck-*.sh "$SF/PLAYBOOK.md" "$SF/playbook" "$SF/prompts" "$SF/scorers" "$SF/bots-rendered" 2>/dev/null | sort -u | tr '\n' ' ')
[ -z "$LEFT" ] && ok "no installer placeholder left in the installed files" || { bad "installer placeholders left: $LEFT"; hint "re-run setup/init.sh --force with all six values"; }
[ -d "$SF/shim" ] && ok "shim folder present" || wrn "shim folder missing (posted text will not be cleaned of em dashes)"

echo "== 3. Policy"
if [ -x "$HERE/validate-policy.sh" ]; then
  if [ "$OFFLINE" = 1 ]; then
    VP=$("$HERE/validate-policy.sh" "$P" --offline 2>&1); vrc=$?
  else
    VP=$("$HERE/validate-policy.sh" "$P" 2>&1); vrc=$?
  fi
  echo "$VP" | grep -E '^(FAIL|WARN)' | sed 's/^/  /'
  echo "$VP" | tail -1 | sed 's/^/  /'
  [ $vrc = 0 ] && ok "policy passes validate-policy.sh (see warnings above)" || bad "policy fails validate-policy.sh"
else wrn "setup/validate-policy.sh not found next to doctor.sh; skipping the policy check"; fi
if jq -e . "$P" >/dev/null 2>&1; then
  ENABLED=$(jq -r .enabled "$P"); [ "$ENABLED" = "true" ] && wrn "the factory is ENABLED (master switch on)" || ok "the master switch is off (enabled false)"
  PAUSE_F="$SF/state/intake-pause.json"
  if [ -f "$PAUSE_F" ]; then
    POWNER=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$PAUSE_F" 2>/dev/null)
    PEXP=$(jq -r 'if (.expiresAt|type)=="string" then .expiresAt else "" end' "$PAUSE_F" 2>/dev/null)
    PREASON=$(jq -r 'if (.reason|type)=="string" then .reason else "" end' "$PAUSE_F" 2>/dev/null)
    PEXP_EPOCH=""
    case "$PEXP" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z)
        PEXP_EPOCH=$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$PEXP" +%s 2>/dev/null || date -u -d "$PEXP" +%s 2>/dev/null);;
    esac
    if [ -z "$POWNER" ] || [ -z "$PEXP" ] || [ -z "$PEXP_EPOCH" ]; then
      wrn "intake pause file is unreadable or incomplete: $PAUSE_F"
    elif [ "$PEXP_EPOCH" -le "$(date -u +%s)" ]; then
      wrn "intake pause expired at $PEXP (will clear on next read)"
    else
      wrn "intake is paused by $POWNER until $PEXP ($PREASON)"
    fi
  else
    ok "intake is not paused"
  fi
  [ "$(jq -r .merge.allowBotMerge "$P")" = "false" ] && ok "bots cannot merge (allowBotMerge false)" || wrn "bots MAY merge (allowBotMerge true); make sure that is intended"
  OI=$(jq -r 'if (.overlap | type) == "object" then ([.overlap.ignore[]? | select(type == "string" and length > 0)] | join(", ")) else "" end' "$P" 2>/dev/null)
  echo "      overlap.ignore: ${OI:-none}"
  if [ -x "$SF/bin/claimctl.sh" ]; then
    MAXIMPL=$(jq -r '.limits.maxConcurrentImplementations // 5' "$P")
    MAXHELD=$(jq -r '.limits.maxHeldClaims // 10' "$P")
    SLOT_SUMMARY=$(FACTORY_READONLY=1 FACTORY_PROJECT='' FACTORY_SF="$SF" FACTORY_POLICY="$P" "$SF/bin/claimctl.sh" active --summary 2>/dev/null)
    if [ -n "$SLOT_SUMMARY" ]; then
      SLOT_COUNTS=$(printf '%s\n' "$SLOT_SUMMARY" | awk -F'[ ,]+' '{a+=$1; h+=$3} END {print a+0, h+0}')
      SLOT_ACTIVE=${SLOT_COUNTS% *}; SLOT_HELD=${SLOT_COUNTS#* }
      echo "      implementation slots: $SLOT_ACTIVE active, $SLOT_HELD held (limit $MAXIMPL, held cap $MAXHELD)"
      if [ "$SLOT_HELD" -ge "$MAXHELD" ]; then
        wrn "held claims reached limits.maxHeldClaims: $SLOT_HELD held (cap $MAXHELD)"
      fi
    fi
  fi
fi
if jq -e '.repositories | length > 1' "$P" >/dev/null 2>&1; then
  N=$(jq -r '.repositories | length' "$P")
  FOUND=0; MISSING=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if grep -rqFw -- "$name" "$SF/bots-rendered" "$SF/prompts" "$SF/PLAYBOOK.md" "$SF/playbook" "$SF/scorers" 2>/dev/null; then
      FOUND=$((FOUND+1))
    else
      MISSING="$MISSING $name"
    fi
  done < <(jq -r '.repositories[] | if (.forge//"github")=="gitlab" then (.project|split("/")[-1]) else (.github|split("/")[-1]) end' "$P")
  if [ "$FOUND" -lt "$N" ]; then
    wrn "installed instruction files still name a single repository while $N are configured"
    hint "these repositories are not named in the installed instruction files:$MISSING (edit or re-render so they do not hardcode one repo)"
  fi
fi
while IFS= read -r PROJ; do
  echo "== Project: $PROJ"
  SKIP=$(jq -r --arg p "$PROJ" '
    . as $policy |
    if ((.repositories[$p].stages // {}) | has("skip"))
    then .repositories[$p].stages.skip[]
    else .stages.skip[]?
    end |
    select(. == "triage" or . == "spec")
  ' "$P" 2>/dev/null)
  stage_state() { printf '%s\n' "$SKIP" | grep -qx "$1" && echo off || echo on; }
  echo "      stages: triage $(stage_state triage), spec $(stage_state spec)"
  SHOTS=$(jq -r --arg p "$PROJ" '. as $policy | .repositories[$p].prScreenshots // $policy.prScreenshots // "off"' "$P" 2>/dev/null)
  echo "      prScreenshots: $SHOTS"
  AM=$(jq -r --arg p "$PROJ" '
    if .merge.allowBotMerge != true then "off (global)"
    elif (.repositories[$p] | type) != "object" then "off (invalid value)"
    elif (.repositories[$p] | has("allowBotMerge") | not) then "on"
    elif .repositories[$p].allowBotMerge == true then "on"
    elif .repositories[$p].allowBotMerge == false then "off (repository)"
    else "off (invalid value)" end
  ' "$P" 2>/dev/null)
  echo "      allowBotMerge: $AM"
  OV=$(jq -r --arg p "$PROJ" '
    . as $policy
    | ($policy.repositories[$p] // {}) as $repo
    | ($repo.overlap // null) as $ro
    | ($policy.overlap // null) as $go
    | (if ($ro | type) == "object" then $ro else {} end) as $roo
    | (if ($go | type) == "object" then $go else {} end) as $goo
    | ([
        (($ro != null) and (($ro | type) != "object")),
        (($roo | has("enabled")) and (($roo.enabled | type) != "boolean")),
        (($go != null) and (($go | type) != "object")),
        (($goo | has("enabled")) and (($goo.enabled | type) != "boolean"))
      ] | any) as $invalid
    | if (($roo | has("enabled")) and (($roo.enabled | type) == "boolean")) then
        (if $roo.enabled then "on" else "off (repository)" end)
      elif (($goo | has("enabled")) and (($goo.enabled | type) == "boolean")) then
        (if $goo.enabled then (if $invalid then "on (invalid value)" else "on" end) else "off (global)" end)
      else
        (if $invalid then "on (invalid value)" else "on" end)
      end
  ' "$P" 2>/dev/null)
  echo "      overlap: $OV"
  field() { jq -r --arg p "$PROJ" ". as \$policy | .repositories[\$p] | $1" "$P"; }
  BATCH_CFG=$(jq -c --arg p "$PROJ" '(.repositories[$p].batch // .merge.batch // null)' "$P" 2>/dev/null)
  BATCH_FROM=$(jq -r --arg p "$PROJ" 'if ((.repositories[$p].batch // null) != null) then "repository" else "global" end' "$P" 2>/dev/null)
  BATCH_DISP=$(jq -rn --arg k "${BATCH_FROM:-global}" --argjson cfg "${BATCH_CFG:-null}" '
    if $cfg == null then "off (global)"
    elif ($cfg|type)!="object" then "off (invalid value)"
    elif ($cfg.enabled|type)!="boolean" then "off (invalid value)"
    elif ($cfg.enabled|not) then (if $k=="repository" then "off (repository)" else "off (global)" end)
    else "on" end' 2>/dev/null)
  if [ "$BATCH_DISP" = on ]; then
    BATCH_MAX=$(batch_size_info "$BATCH_CFG")
    case "$BATCH_MAX" in
      *" set") BATCH_DISP="on (maxSize ${BATCH_MAX%% *})";;
      *" missing") BATCH_DISP="on (maxSize ${BATCH_MAX%% *}, fallback)";;
      *" invalid") BATCH_DISP="on (maxSize ${BATCH_MAX%% *}, fallback; policy maxSize invalid and ignored)";;
      *) BATCH_DISP="on (maxSize could not be read)";;
    esac
    if printf '%s' "$BATCH_CFG" | jq -e '.testWhileWaiting==true' >/dev/null 2>&1; then
      BATCH_DISP="$BATCH_DISP, tests while waiting"
    fi
  fi
  echo "      batch: $BATCH_DISP"
  TEAM=$(field '.team // $policy.linear.teams[0]')
  CO=$(field '.path // empty'); BASE=$(field '.baseBranch // empty')
  CO="${CO/#\~/$HOME}"; REQN=$(field '.requiredCheckCount // $policy.merge.requiredCheckCount // 2')
  CRE=$(field '.checksRe // empty'); FORGE=$(field '.forge // "github"')
  RW=$(field '.reviewWait // $policy.merge.reviewWait // empty')
  if [ -n "$RW" ] && [ "$RW" != null ]; then
    RWC=$(printf '%s' "$RW" | jq -r '[.checks[]?] | join(", ")' 2>/dev/null)
    RWB=$(printf '%s' "$RW" | jq -r '[.bots[]?] | join(", ")' 2>/dev/null)
    RWM=$(printf '%s' "$RW" | jq -r '.maxMinutes // "?"' 2>/dev/null)
    echo "      reviewWait: checks [$RWC], bots [$RWB], maxMinutes $RWM"
  else
    echo "      reviewWait: not set"
  fi
  if [ "$FORGE" = gitlab ]; then
    GLHOST=$(field '.host // "gitlab.com"'); GLPROJECT=$(field '.project // empty')
    REPO="https://$GLHOST/$GLPROJECT"
  else
    REPO=$(field '.github // empty')
  fi
  if [ "$OFFLINE" = 1 ]; then
    BATCH_STRICT="unknown (offline)"
  elif [ "$FORGE" = github ] && [ -n "$REPO" ]; then
    BATCH_STRICT=$(cr_base_strict "$REPO" "$BASE" 2>/dev/null) || BATCH_STRICT=unknown
    [ -n "$BATCH_STRICT" ] || BATCH_STRICT=unknown
  else
    BATCH_STRICT=unknown
  fi
  echo "      base branch $BASE: up to date rule $BATCH_STRICT"
echo "== 4. Local checkout"
if [ -n "${CO:-}" ]; then
  [ -d "$CO" ] && ok "checkout folder exists: $CO" || bad "checkout folder not found: $CO"
  if [ -d "$CO" ]; then
    git -C "$CO" rev-parse --git-dir >/dev/null 2>&1 && ok "it is a git repository" || bad "it is not a git repository"
    URL=$(git -C "$CO" remote get-url origin 2>/dev/null)
    if [ "$FORGE" = gitlab ]; then REPOMATCH="$GLPROJECT"; else REPOMATCH="$REPO"; fi
    case "$URL" in *"$REPOMATCH"*|*"$REPOMATCH.git"*) ok "origin points at $REPO";; "") wrn "the checkout has no origin remote";; *) wrn "origin ($URL) does not look like $REPO";; esac
    git -C "$CO" diff --quiet 2>/dev/null && git -C "$CO" diff --cached --quiet 2>/dev/null && ok "checkout has no uncommitted changes" || wrn "checkout has uncommitted changes (workers use their own worktrees, but check it is the folder you mean)"
  fi
else bad "policy has no repository path"; fi

if [ $OFFLINE = 1 ]; then echo "== 5-8. Forge, Linear and Orca checks skipped (--offline)"; else
TOOL="gh"; FNAME="GitHub"; CRN="PR"; [ "$FORGE" = gitlab ] && { TOOL="glab"; FNAME="GitLab ($GLHOST)"; CRN="MR"; }
echo "== 5. $FNAME (read only)"
if cr_auth_check "$REPO" 2>/dev/null; then ok "$TOOL is signed in"; else bad "$TOOL is not signed in"; hint "run: $TOOL auth login (you do it; this script never handles a token)"; fi
if [ -n "${REPO:-}" ]; then
  # Round 9: cr_repo_info can now print a diagnostic to stderr (every error path in forge-gitlab.sh must, per item 4)
  # even while still succeeding overall, for instance when CI is on but its own extra pipelines read 403s; stdout and
  # stderr are kept apart here so that case's own clean JSON on stdout is never corrupted by text merged in from
  # stderr, which "echo "$RV" | jq ..." below would otherwise fail to parse.
  RVERR=$(mktemp "${TMPDIR:-/tmp}/doctor-cr-repo-info.XXXXXX")
  RV=$(cr_repo_info "$REPO" 2>"$RVERR"); rc=$?
  if [ $rc = 0 ]; then
    rm -f "$RVERR"
    ok "$TOOL can see $REPO"
    DB=$(echo "$RV" | jq -r '.defaultBranch // empty'); PERM=$(echo "$RV" | jq -r '.permission // empty')
    [ -z "$BASE" ] || [ "$DB" = "$BASE" ] && ok "baseBranch matches the default branch ($DB)" || wrn "baseBranch is $BASE but the default branch is $DB"
    PERMUP=$(printf '%s' "$PERM" | tr 'a-z' 'A-Z')
    case "$PERM" in admin|maintain|write) ok "your $TOOL account can push ($PERMUP)";; "") wrn "could not read your permission on the repo";; *) bad "your $TOOL account has only $PERMUP permission; the factory needs write access";; esac
    if [ "$FORGE" = gitlab ] && [ "$(echo "$RV" | jq -r '.mergePipelines // false')" = true ]; then
      wrn "this project uses merged-results pipelines or merge trains"
      hint "the pipeline GitLab attaches to a merge request runs against a synthetic merge commit, not the branch head; cr_checks only recognises a pipeline whose own sha matches the head sha exactly, so it may never see one here (see docs/guide/forge.md)"
    fi
    if [ "$FORGE" = gitlab ]; then
      [ "$(echo "$RV" | jq -r '.ciEnabled // false')" = true ] || wrn "CI is switched off in this project (builds_access_level is disabled)"
      LPFR=$(echo "$RV" | jq -r '.latestPipelineFailureReason // empty')
      case "$LPFR" in
        *"not being verified"*|*"not verified"*)
          bad "the newest pipeline failed because the GitLab account is not verified"
          hint "verify the account before CI can run at all; see https://$GLHOST (billing/verification), nothing in this layer can work around it";;
        "") : ;;
        *) wrn "the newest pipeline's status is $(echo "$RV" | jq -r '.latestPipelineStatus // "?"') with failureReason: $LPFR";;
      esac
    fi
  else bad "$TOOL cannot read $REPO: $(cat "$RVERR" 2>/dev/null | head -c 160)"; rm -f "$RVERR"; fi
  NUMS=$(cr_list "$REPO" number --state all --limit 5 2>/dev/null | jq -r '.[].number')
  if [ -n "$NUMS" ]; then
    NAMES=""; for n in $NUMS; do C=$(cr_checks "$REPO" "$n" 2>/dev/null | jq -r '.[].name'); [ -n "$C" ] && { NAMES="$C"; break; }; done
    if [ -n "$NAMES" ]; then
      M=$(echo "$NAMES" | jq -Rn --arg re "$CRE" '[inputs|select(test($re))]|length'); ALLN=$(echo "$NAMES" | wc -l | tr -d ' ')
      ok "found $ALLN CI checks on a recent $CRN; CHECKS_RE (${CRE:-?}) matches $M of them"
      [ "$M" -ge "$REQN" ] && ok "at least requiredCheckCount ($REQN) checks match" || bad "only $M checks match but requiredCheckCount is $REQN"; [ "$M" -ge "$REQN" ] || hint "check names seen: $(echo "$NAMES" | tr '\n' ';')"
      [ "$M" -lt "$ALLN" ] && hint "not matched (fine if optional): $(echo "$NAMES" | jq -Rr --arg re "$CRE" 'select(test($re)|not)' | tr '\n' ';')"
    else wrn "no CI checks found on the last 5 ${CRN}s, so CHECKS_RE could not be checked"; fi
  else wrn "no ${CRN}s found yet, so CHECKS_RE could not be checked against real check names"; fi
fi

echo "== 6. Linear (read only)"
if [ -n "${TEAM:-}" ]; then
  LO=$(ro_orca linear list-issues --team "$TEAM" --project "$PROJ" --limit 1 --json 2>&1); rc=$?
  if [ $rc = 0 ] && echo "$LO" | jq -e '.result.issues' >/dev/null 2>&1; then ok "orca can read Linear team $TEAM, project $PROJ"
  else bad "orca cannot read Linear team $TEAM project \"$PROJ\": $(echo "$LO" | head -c 160)"; hint "check the team key, the exact project name, and run: orca linear connect < keyfile"; fi
  LB=$(ro_orca linear team labels --team "$TEAM" --json 2>/dev/null | jq -r '.result.labels[]?.name' 2>/dev/null)
  if [ -n "$LB" ]; then
    miss=""; for l in agent-ready needs-human plan-approval-required aspirational security idea spec-ready needs-revision approve-split approve-project merge-approval-required auto-merge-ok install-approved install-approval-required; do echo "$LB" | grep -qxF "$l" || miss="$miss $l"; done
    [ -z "$miss" ] && ok "all fourteen factory labels exist in team $TEAM" || { bad "missing Linear labels:$miss"; hint "create them in Linear (Team settings, Labels); the factory never creates labels itself"; }
  else wrn "could not list the labels of team $TEAM"; fi
  ST=$(ro_orca linear team states --team "$TEAM" --json 2>/dev/null | jq -r '.result.states[]?.name' 2>/dev/null)
  if [ -n "$ST" ]; then
    for s in $(jq -r '.linear.eligibleStates[]' "$P" | tr ' ' '_') "$(jq -r .linear.claimState "$P" | tr ' ' '_')" Done; do s="${s//_/ }"; echo "$ST" | grep -qxF "$s" && ok "workflow state exists: $s" || bad "workflow state not found in team $TEAM: $s"; done
  else wrn "could not list the workflow states of team $TEAM"; fi
fi

echo "== 7. Orca"
RL=$(ro_orca repo list 2>/dev/null)
if [ -n "$RL" ]; then echo "$RL" | grep -qF "$CO" && ok "the checkout is a registered Orca repo" || wrn "the checkout is not in 'orca repo list'; add it in Orca so worktrees can be created"; else wrn "could not read 'orca repo list'"; fi
fi
done < <(jq -r '.repositories|keys_unsorted[]' "$P" 2>/dev/null)
if [ $OFFLINE = 0 ]; then
BL=$(ro_orca bot list 2>/dev/null)
if [ -n "$BL" ]; then
  miss=""; for b in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation" "Installer"; do echo "$BL" | grep -qE "^\"?bot:$b\"? \(" || miss="$miss [$b]"; done
  [ -z "$miss" ] && ok "all ten bots exist" || { wrn "bots not found:$miss"; hint "create them in the Orca app; see docs/INIT.md section 4"; }
else wrn "could not read 'orca bot list'"; fi
ALJ=$(ro_orca automations list --json 2>/dev/null)
if printf '%s' "$ALJ" | jq -e '(.result.automations? // .result // null) | type == "array"' >/dev/null 2>&1; then
  NAMESJ=$(printf '%s' "$ALJ" | jq -r '((.result.automations? // .result) // []) | .[]? | select(type=="object" and (.name|type)=="string") | [(.name), ((.precheck | if type == "object" then (.command // "") elif type == "string" then . else "" end) | tostring)] | @tsv' 2>/dev/null)
  miss=""
  for a in "Factory intake sweep" "Factory health sweep" "Factory idea sweep"; do printf '%s\n' "$NAMESJ" | cut -f1 | grep -qxF "$a" || miss="$miss [$a]"; done
  [ -z "$miss" ] && ok "the three scheduled sweeps exist" || { wrn "automations not found:$miss"; hint "run prompts/create-automations.sh from the install folder"; }
  old=""
  for pair in "Factory intake sweep:intake" "Factory health sweep:health" "Factory idea sweep:ideas" "Factory approval sweep:approvals" "Factory score summary:score-summary"; do
    a=${pair%%:*}; kind=${pair#*:}
    cmd=$(printf '%s\n' "$NAMESJ" | awk -F '\t' -v n="$a" '$1==n{print $2; exit}')
    if printf '%s\n' "$NAMESJ" | cut -f1 | grep -qxF "$a"; then
      case "$cmd" in
        *"sweep.sh $kind"*) ;;
        *) old="$old [$a:${cmd:-none}]";;
      esac
    fi
  done
  [ -z "$old" ] && ok "every scheduled sweep uses bin/sweep.sh" || { wrn "scheduled sweeps still use an old precheck:$old"; hint "move each one with the edit in automations/README.md"; }
else
  AL=$(ro_orca automations list 2>/dev/null)
  if [ -n "$AL" ]; then
    miss=""; for a in "Factory intake sweep" "Factory health sweep" "Factory idea sweep"; do echo "$AL" | grep -qF "$a" || miss="$miss [$a]"; done
    [ -z "$miss" ] && ok "the three scheduled sweeps exist" || { wrn "automations not found:$miss"; hint "run prompts/create-automations.sh from the install folder"; }
    wrn "could not read the precheck commands of the scheduled sweeps; run setup/doctor.sh with a current Orca CLI"
  else wrn "could not read 'orca automations list'"; fi
fi
fi
echo "== 8. Bot folders"
ls "$HOME"/.orca/bots/*/SOUL.md >/dev/null 2>&1 && { grep -ln '<factory-lead-bot-id>' "$HOME"/.orca/bots/*/SOUL.md >/dev/null 2>&1 && wrn "an installed SOUL.md still holds <factory-lead-bot-id>: $(grep -l '<factory-lead-bot-id>' "$HOME"/.orca/bots/*/SOUL.md | tr '\n' ' ')" || ok "no <factory-lead-bot-id> left in installed bot files"; } || wrn "no SOUL.md found under ~/.orca/bots yet (create the bots first)"
MSZ="$SF/bin/memory-size.sh"; [ -x "$MSZ" ] || MSZ="$HERE/../bin/memory-size.sh"
if [ -x "$MSZ" ]; then
  MS_ERRF=$(mktemp "${TMPDIR:-/tmp}/doctor-memory-size.XXXXXX")
  MS_OUT=$("$MSZ" 2>"$MS_ERRF"); mrc=$?
  MS_ERR=$(cat "$MS_ERRF" 2>/dev/null); rm -f "$MS_ERRF"
  case "$mrc" in
    0)
      while IFS= read -r line; do [ -n "$line" ] && ok "$line"; done <<< "$MS_OUT"
      while IFS= read -r line; do [ -n "$line" ] && wrn "$line"; done <<< "$MS_ERR"
      ;;
    1)
      while IFS= read -r line; do
        case "$line" in
          *"is over the 20 KB limit"*) wrn "$line";;
        esac
      done <<< "$MS_OUT"
      while IFS= read -r line; do [ -n "$line" ] && wrn "$line"; done <<< "$MS_ERR"
      ;;
    *)
      while IFS= read -r line; do
        case "$line" in
          *"is over the 20 KB limit"*) wrn "$line";;
        esac
      done <<< "$MS_OUT"
      while IFS= read -r line; do [ -n "$line" ] && wrn "$line"; done <<< "$MS_ERR"
      if [ -n "$MS_ERR" ]; then wrn "memory size check could not run: $(printf '%s' "$MS_ERR" | tr '\n' ' ')"; else wrn "memory size check could not run"; fi
      ;;
  esac
else wrn "memory-size.sh helper not found; cannot check Factory Lead memory size"; fi

echo; echo "RESULT: $pass passed, $warn warnings, $fail failed"
[ $fail = 0 ]
