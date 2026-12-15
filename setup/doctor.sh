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
# ---- read-only allow-lists: the only gh and orca commands this script can run ----
ro_gh()   { case "$1 $2" in "auth status"|"repo view"|"pr list"|"pr checks") gh "$@";; *) echo "doctor: blocked gh call: $*" >&2; return 99;; esac; }
ro_orca() { case "$1 $2" in "--version "*|"linear list-issues"|"linear team"|"repo list"|"bot list"|"automations list"|"worktree list") orca "$@";; *) echo "doctor: blocked orca call: $*" >&2; return 99;; esac; }

echo "== 1. Tools"
for c in bash jq git; do command -v "$c" >/dev/null 2>&1 && ok "$c is installed" || { bad "$c is not installed"; hint "brew install $c"; }; done
if [ $OFFLINE = 0 ]; then
  command -v gh >/dev/null 2>&1 && ok "gh is installed" || { bad "gh is not installed"; hint "brew install gh, then run gh auth login yourself"; }
  command -v orca >/dev/null 2>&1 && ok "orca is on PATH" || { bad "orca is not on PATH"; hint "open Orca once and make sure its command line tool is installed"; }
fi
command -v jq >/dev/null 2>&1 || { echo "doctor: jq is required for the rest. Stopping."; echo "RESULT: $pass passed, $warn warnings, $fail failed"; exit 1; }

echo "== 2. Install files in $SF"
if [ ! -d "$SF" ]; then bad "install folder does not exist"; hint "run setup/init.sh first"; echo "RESULT: $pass passed, $warn warnings, $fail failed"; exit 1; fi
for f in bin/lib.sh bin/projects.sh bin/merge.sh bin/claimctl.sh bin/run.sh bin/watchdog.sh bin/recover.sh bin/approvals.sh \
  bin/blockers.sh bin/idea-plan-check.sh bin/idea-project-prepare.sh bin/idea-project-record.sh bin/idea-project-verify.sh \
  precheck-intake.sh precheck-health.sh precheck-ideas.sh PLAYBOOK.md intake-policy.json; do
  [ -f "$SF/$f" ] && ok "$f exists" || bad "$f is missing"
done
nx=0; for f in "$SF"/bin/*.sh "$SF"/precheck-*.sh; do [ -x "$f" ] || { nx=$((nx+1)); bad "not executable: ${f#$SF/}"; hint "chmod +x $f"; }; done
[ $nx = 0 ] && ok "all scripts are executable"
for d in state/claims state/locks logs tmp; do [ -d "$SF/$d" ] && [ -w "$SF/$d" ] && ok "$d is a writable folder" || bad "$d is missing or not writable"; done
sy=0; for f in "$SF"/bin/*.sh "$SF"/precheck-*.sh; do bash -n "$f" 2>/dev/null || { sy=$((sy+1)); bad "syntax error: ${f#$SF/}"; }; done; [ $sy = 0 ] && ok "all scripts pass bash -n"
LEFT=$(grep -rhoE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' "$SF/bin" "$SF"/precheck-*.sh "$SF/PLAYBOOK.md" "$SF/prompts" "$SF/scorers" "$SF/bots-rendered" 2>/dev/null | sort -u | tr '\n' ' ')
[ -z "$LEFT" ] && ok "no installer placeholder left in the installed files" || { bad "installer placeholders left: $LEFT"; hint "re-run setup/init.sh --force with all six values"; }
[ -d "$SF/shim" ] && ok "shim folder present" || wrn "shim folder missing (posted text will not be cleaned of em dashes)"

echo "== 3. Policy"
if [ -x "$HERE/validate-policy.sh" ]; then
  VP=$("$HERE/validate-policy.sh" "$P" 2>&1); vrc=$?
  echo "$VP" | grep -E '^(FAIL|WARN)' | sed 's/^/  /'
  echo "$VP" | tail -1 | sed 's/^/  /'
  [ $vrc = 0 ] && ok "policy passes validate-policy.sh (see warnings above)" || bad "policy fails validate-policy.sh"
else wrn "setup/validate-policy.sh not found next to doctor.sh; skipping the policy check"; fi
if jq -e . "$P" >/dev/null 2>&1; then
  ENABLED=$(jq -r .enabled "$P"); [ "$ENABLED" = "true" ] && wrn "the factory is ENABLED (master switch on)" || ok "the master switch is off (enabled false)"
  [ "$(jq -r .merge.allowBotMerge "$P")" = "false" ] && ok "bots cannot merge (allowBotMerge false)" || wrn "bots MAY merge (allowBotMerge true); make sure that is intended"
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
  field() { jq -r --arg p "$PROJ" ". as \$policy | .repositories[\$p] | $1" "$P"; }
  TEAM=$(field '.team // $policy.linear.teams[0]')
  REPO=$(field '.github // empty'); CO=$(field '.path // empty'); BASE=$(field '.baseBranch // empty')
  CO="${CO/#\~/$HOME}"; REQN=$(field '.requiredCheckCount // $policy.merge.requiredCheckCount // 2')
  CRE=$(field '.checksRe // empty')
echo "== 4. Local checkout"
if [ -n "${CO:-}" ]; then
  [ -d "$CO" ] && ok "checkout folder exists: $CO" || bad "checkout folder not found: $CO"
  if [ -d "$CO" ]; then
    git -C "$CO" rev-parse --git-dir >/dev/null 2>&1 && ok "it is a git repository" || bad "it is not a git repository"
    URL=$(git -C "$CO" remote get-url origin 2>/dev/null)
    case "$URL" in *"$REPO"*|*"$REPO.git"*) ok "origin points at $REPO";; "") wrn "the checkout has no origin remote";; *) wrn "origin ($URL) does not look like $REPO";; esac
    git -C "$CO" diff --quiet 2>/dev/null && git -C "$CO" diff --cached --quiet 2>/dev/null && ok "checkout has no uncommitted changes" || wrn "checkout has uncommitted changes (workers use their own worktrees, but check it is the folder you mean)"
  fi
else bad "policy has no repository path"; fi

if [ $OFFLINE = 1 ]; then echo "== 5-8. GitHub, Linear and Orca checks skipped (--offline)"; else
echo "== 5. GitHub (read only)"
if ro_gh auth status >/dev/null 2>&1; then ok "gh is signed in"; else bad "gh is not signed in"; hint "run: gh auth login (you do it; this script never handles a token)"; fi
if [ -n "${REPO:-}" ]; then
  RV=$(ro_gh repo view "$REPO" --json defaultBranchRef,viewerPermission 2>&1); rc=$?
  if [ $rc = 0 ]; then
    ok "gh can see $REPO"
    DB=$(echo "$RV" | jq -r '.defaultBranchRef.name // empty'); PERM=$(echo "$RV" | jq -r '.viewerPermission // empty')
    [ -z "$BASE" ] || [ "$DB" = "$BASE" ] && ok "baseBranch matches the default branch ($DB)" || wrn "baseBranch is $BASE but the default branch is $DB"
    case "$PERM" in ADMIN|MAINTAIN|WRITE) ok "your gh account can push ($PERM)";; "") wrn "could not read your permission on the repo";; *) bad "your gh account has only $PERM permission; the factory needs write access";; esac
  else bad "gh cannot read $REPO: $(echo "$RV" | head -c 160)"; fi
  NUMS=$(ro_gh pr list --repo "$REPO" --state all --limit 5 --json number --jq '.[].number' 2>/dev/null)
  if [ -n "$NUMS" ]; then
    NAMES=""; for n in $NUMS; do C=$(ro_gh pr checks "$n" --repo "$REPO" --json name --jq '.[].name' 2>/dev/null); [ -n "$C" ] && { NAMES="$C"; break; }; done
    if [ -n "$NAMES" ]; then
      M=$(echo "$NAMES" | jq -Rn --arg re "$CRE" '[inputs|select(test($re))]|length'); ALLN=$(echo "$NAMES" | wc -l | tr -d ' ')
      ok "found $ALLN CI checks on a recent PR; CHECKS_RE (${CRE:-?}) matches $M of them"
      [ "$M" -ge "$REQN" ] && ok "at least requiredCheckCount ($REQN) checks match" || bad "only $M checks match but requiredCheckCount is $REQN"; [ "$M" -ge "$REQN" ] || hint "check names seen: $(echo "$NAMES" | tr '\n' ';')"
      [ "$M" -lt "$ALLN" ] && hint "not matched (fine if optional): $(echo "$NAMES" | jq -Rr --arg re "$CRE" 'select(test($re)|not)' | tr '\n' ';')"
    else wrn "no CI checks found on the last 5 PRs, so CHECKS_RE could not be checked"; fi
  else wrn "no PRs found yet, so CHECKS_RE could not be checked against real check names"; fi
fi

echo "== 6. Linear (read only)"
if [ -n "${TEAM:-}" ]; then
  LO=$(ro_orca linear list-issues --team "$TEAM" --project "$PROJ" --limit 1 --json 2>&1); rc=$?
  if [ $rc = 0 ] && echo "$LO" | jq -e '.result.issues' >/dev/null 2>&1; then ok "orca can read Linear team $TEAM, project $PROJ"
  else bad "orca cannot read Linear team $TEAM project \"$PROJ\": $(echo "$LO" | head -c 160)"; hint "check the team key, the exact project name, and run: orca linear connect < keyfile"; fi
  LB=$(ro_orca linear team labels --team "$TEAM" --json 2>/dev/null | jq -r '.result.labels[]?.name' 2>/dev/null)
  if [ -n "$LB" ]; then
    miss=""; for l in agent-ready needs-human plan-approval-required aspirational security idea spec-ready approve-split approve-project merge-approval-required auto-merge-ok; do echo "$LB" | grep -qxF "$l" || miss="$miss $l"; done
    [ -z "$miss" ] && ok "all eleven factory labels exist in team $TEAM" || { bad "missing Linear labels:$miss"; hint "create them in Linear (Team settings, Labels); the factory never creates labels itself"; }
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
  miss=""; for b in "Factory Lead" "Architect" "Spec Validator" "Developer" "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation"; do echo "$BL" | grep -qE "^\"?bot:$b\"? \(" || miss="$miss [$b]"; done
  [ -z "$miss" ] && ok "all nine bots exist" || { wrn "bots not found:$miss"; hint "create them in the Orca app; see docs/INIT.md section 4"; }
else wrn "could not read 'orca bot list'"; fi
AL=$(ro_orca automations list 2>/dev/null)
if [ -n "$AL" ]; then
  miss=""; for a in "Factory intake sweep" "Factory health sweep" "Factory idea sweep"; do echo "$AL" | grep -qF "$a" || miss="$miss [$a]"; done
  [ -z "$miss" ] && ok "the three scheduled sweeps exist" || { wrn "automations not found:$miss"; hint "run prompts/create-automations.sh from the install folder"; }
else wrn "could not read 'orca automations list'"; fi
fi
echo "== 8. Bot folders"
ls "$HOME"/.orca/bots/*/SOUL.md >/dev/null 2>&1 && { grep -ln '<factory-lead-bot-id>' "$HOME"/.orca/bots/*/SOUL.md >/dev/null 2>&1 && wrn "an installed SOUL.md still holds <factory-lead-bot-id>: $(grep -l '<factory-lead-bot-id>' "$HOME"/.orca/bots/*/SOUL.md | tr '\n' ' ')" || ok "no <factory-lead-bot-id> left in installed bot files"; } || wrn "no SOUL.md found under ~/.orca/bots yet (create the bots first)"

echo; echo "RESULT: $pass passed, $warn warnings, $fail failed"
[ $fail = 0 ]
