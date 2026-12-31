#!/bin/bash
# tests/precheck-intake-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-intake.sh: an awaiting-approval claim wakes the intake
# only when the PR is merged or closed, or the owner sent an approval signal (label or /merge comment).
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-precheck-intake.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case " $* " in
    *" --json state "*)
      if [ "${STUB_STATE_FAIL:-0}" = 1 ]; then echo "gh: simulated state read failure" >&2; exit 1; fi
      echo '{"state":"'"${STUB_STATE:-open}"'"}'; exit 0;;
    *" --json labels "*)
      if [ "${STUB_LABELS_FAIL:-0}" = 1 ]; then echo "gh: simulated labels read failure" >&2; exit 1; fi
      echo '{"labels":'"${STUB_LABELS_JSON:-[]}"'}'; exit 0;;
  esac
fi
if [ "$1" = api ] && [ "$2" = user ]; then
  if [ "${STUB_WHOAMI_FAIL:-0}" = 1 ]; then echo "gh: simulated user read failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_WHOAMI-owner}"; exit 0
fi
if [ "$1" = api ] && [[ "$2" = repos/*/issues/*/comments ]]; then
  if [ "${STUB_COMMENTS_FAIL:-0}" = 1 ]; then echo "gh: simulated comments read failure" >&2; exit 1; fi
  printf '%s' "${STUB_COMMENTS_JSON:-[]}" | jq -c '.[]'
  exit 0
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[]}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .merge.allowBotMerge=true' "$P" > "$T/p" && mv "$T/p" "$P"

defaults() {
  unset STUB_STATE_FAIL STUB_LABELS_FAIL STUB_WHOAMI_FAIL STUB_COMMENTS_FAIL
  export STUB_STATE=open STUB_LABELS_JSON='[]' STUB_WHOAMI=owner STUB_COMMENTS_JSON='[]'
}
set_overlap() { jq "$1" "$P" > "$T/p" && mv "$T/p" "$P"; }
awaiting() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app/ENG-1"
  printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"awaiting-approval","prNumber":7,"awaitingSince":"2025-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
}
parked() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app/ENG-1"
  printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapPr":7,"overlapFiles":"bin/merge.sh"}' > "$SF/state/claims/test-app/ENG-1/state.json"
}
parked_issue() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app/ENG-1" "$SF/state/claims/test-app/ENG-2"
  printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapIssue":"ENG-2","overlapFiles":"bin/merge.sh"}' > "$SF/state/claims/test-app/ENG-1/state.json"
  printf '%s\n' '{"issue":"ENG-2","repo":"acme/test-app","stage":"dev"}' > "$SF/state/claims/test-app/ENG-2/state.json"
}
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-intake.sh" > "$T/out" 2> "$T/err" || rc=$?; wake_shape; }
# DEV-816: an exit 0 must print one wake reason on stdout, and any other exit must print nothing there.
WAKES=0; WAKE_BAD=""
wake_shape() {
  if [ "$rc" = 0 ]; then
    WAKES=$((WAKES+1))
    if [ "$(grep -c . "$T/out")" != 1 ]; then WAKE_BAD="$WAKE_BAD [exit 0 without exactly one reason line, run $WAKES]"; fi
  elif [ -s "$T/out" ]; then WAKE_BAD="$WAKE_BAD [exit $rc printed on stdout: $(head -n 1 "$T/out")]"; fi
}

defaults; awaiting
run
ok "open PR with no signal and no eligible ticket exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 7 -R acme/test-app --json state' '$STUB_LOG' && grep -q 'issues/7/comments' '$STUB_LOG'"

defaults; awaiting
run STUB_LABELS_JSON='["merge-approved"]'
ok "merge-approved label exits 0" "[ $rc = 0 ]"

defaults; awaiting
run STUB_COMMENTS_JSON='[{"author":"owner","body":"/merge","createdAt":"2026-01-01T00:00:00Z"}]'
ok "owner /merge comment after awaitingSince exits 0" "[ $rc = 0 ]"

defaults; awaiting
set_overlap '.merge.allowBotMerge=false'
run STUB_LABELS_JSON='["merge-approved"]'
ok "an approved awaiting claim with global allowBotMerge false exits 1 quietly and reads no approval signal" "[ $rc = 1 ] && [ ! -s '$T/out' ] && [ ! -s '$T/err' ] && ! grep -q 'issues/7/comments' '$STUB_LOG'"

defaults; awaiting
set_overlap '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=false'
run STUB_LABELS_JSON='["merge-approved"]'
ok "an approved awaiting claim with repository allowBotMerge false exits 1 quietly and reads no approval signal" "[ $rc = 1 ] && [ ! -s '$T/out' ] && [ ! -s '$T/err' ] && ! grep -q 'issues/7/comments' '$STUB_LOG'"
set_overlap '.repositories["Test App"].allowBotMerge=true | del(.repositories["Test App"].allowBotMerge)'

defaults; awaiting
run STUB_STATE=merged
ok "merged PR exits 0" "[ $rc = 0 ]"

defaults; awaiting
run STUB_STATE=closed
ok "closed PR exits 0" "[ $rc = 0 ]"

defaults; parked
run STUB_STATE=open
ok "parked overlap claim with its PR open exits 1 (no wake)" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 7 -R acme/test-app --json state' '$STUB_LOG'"

defaults; parked
run STUB_STATE=merged
ok "parked overlap claim wakes when its PR merged, naming the held key and project" "[ $rc = 0 ] && [ \"\$(cat '$T/out')\" = 'overlap-settled ENG-1 7 project=Test App' ]"

defaults; parked
run STUB_STATE=closed
ok "parked overlap claim wakes when its PR closed, naming the held key and project" "[ $rc = 0 ] && [ \"\$(cat '$T/out')\" = 'overlap-settled ENG-1 7 project=Test App' ]"

defaults; parked_issue
run
ok "parked overlap claim with its blocking ticket active exits 1 (no wake)" "[ $rc = 1 ]"

defaults; parked_issue
rm -rf "$SF/state/claims/test-app/ENG-2"
run
ok "parked overlap claim wakes when its blocking ticket is no longer active, naming the held key and project" "[ $rc = 0 ] && [ \"\$(cat '$T/out')\" = 'overlap-settled ENG-1 ENG-2 project=Test App' ]"

# DEV-551: with the overlap gate off for the repository the precheck wakes a parked
# claim at once so the lead reruns bin/overlap.sh and lifts the hold.
defaults; parked
jq '.overlap={enabled:false,ignore:[]}' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_STATE=open
ok "parked overlap claim exits 0 (wake) when overlap.enabled is false, naming the held key and project" "[ $rc = 0 ] && [ ! -s '$T/err' ] && [ \"\$(cat '$T/out')\" = 'overlap-disabled ENG-1 7 project=Test App' ]"
defaults; parked
jq '.overlap={enabled:true,ignore:[]}' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_STATE=open
ok "parked overlap claim still exits 1 when overlap.enabled is true" "[ $rc = 1 ] && [ ! -s '$T/err' ] && grep -q 'pr view 7 -R acme/test-app --json state' '$STUB_LOG'"

# DEV-551 review fix: ignore rules covering every recorded overlap path also wake a parked
# claim, and overlap.enabled false handles the overlapIssue branch the same way.
defaults; parked; set_overlap '.overlap={enabled:true,ignore:["bin/merge.sh"]}'
run STUB_STATE=open
ok "parked overlap PR claim wakes when ignore covers every recorded overlapFiles path, naming the held key and project" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'pr view' '$STUB_LOG' && [ \"\$(cat '$T/out')\" = 'overlap-ignored ENG-1 7 project=Test App' ]"

defaults; parked; set_overlap '.overlap={enabled:true,ignore:["bin/merge.sh"]}'
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapPr":7,"overlapFiles":"bin/merge.sh,docs/GUIDE.md"}' > "$SF/state/claims/test-app/ENG-1/state.json"
run STUB_STATE=open
ok "parked overlap PR claim still waits when ignore covers only part of overlapFiles" "[ $rc = 1 ] && grep -q 'pr view 7' '$STUB_LOG'"

defaults; parked; set_overlap '.overlap={enabled:true,ignore:["docs/*.md"]}'
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapPr":7,"overlapFiles":"docs/PLAYBOOK.md,docs/GUIDE.md"}' > "$SF/state/claims/test-app/ENG-1/state.json"
run STUB_STATE=open
ok "an ignore glob covering every recorded overlapFiles path wakes a parked PR claim" "[ $rc = 0 ] && [ ! -s '$T/err' ] && ! grep -q 'pr view' '$STUB_LOG'"

defaults; parked; set_overlap '.overlap={enabled:true,ignore:["bin/merge.sh"]}'
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapPr":7}' > "$SF/state/claims/test-app/ENG-1/state.json"
run STUB_STATE=open
ok "parked claim without recorded overlapFiles is not woken by ignore rules" "[ $rc = 1 ] && grep -q 'pr view 7' '$STUB_LOG'"

defaults; parked_issue; set_overlap '.overlap={enabled:true,ignore:["bin/merge.sh"]}'
run
ok "parked overlap issue claim wakes when ignore covers every recorded overlapFiles path, naming the held key and project" "[ $rc = 0 ] && [ ! -s '$T/err' ] && [ \"\$(cat '$T/out')\" = 'overlap-ignored ENG-1 ENG-2 project=Test App' ]"

defaults; parked_issue; set_overlap '.overlap={enabled:true,ignore:["bin/*.sh"]}'
run
ok "an ignore glob covering an overlap issue claim's overlapFiles wakes it" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; parked_issue; set_overlap '.overlap={enabled:true,ignore:["bin/merge.sh"]}'
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"spec","onHold":true,"overlapIssue":"ENG-2","overlapFiles":"bin/merge.sh,docs/GUIDE.md"}' > "$SF/state/claims/test-app/ENG-1/state.json"
run
ok "parked overlap issue claim still waits when ignore covers only part of overlapFiles" "[ $rc = 1 ]"

defaults; parked_issue; set_overlap '.overlap={enabled:false,ignore:[]}'
run
ok "parked overlap issue claim wakes when overlap.enabled is false, naming the held key and project" "[ $rc = 0 ] && [ ! -s '$T/err' ] && [ \"\$(cat '$T/out')\" = 'overlap-disabled ENG-1 ENG-2 project=Test App' ]"

defaults; parked_issue; set_overlap '.overlap={enabled:false,ignore:[]} | .repositories["Test App"].overlap={enabled:true}'
run
ok "parked overlap issue claim still waits when a repository override re-enables the gate" "[ $rc = 1 ]"
set_overlap '.overlap={enabled:true,ignore:[]} | del(.repositories["Test App"].overlap)'

defaults; awaiting
run STUB_STATE_FAIL=1
ok "failed PR state read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-intake.sh)' '$T/err'"

defaults; awaiting
run STUB_COMMENTS_FAIL=1
ok "failed approval-signal read exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-intake.sh)' '$T/err'"

defaults; awaiting
mkdir -p "$SF/state/claims/test-app/ENG-0"
printf '%s\n' '{"issue":"ENG-0","repo":"acme/test-app","stage":"claimed"}' > "$SF/state/claims/test-app/ENG-0/state.json"
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
run STUB_LABELS_JSON='["merge-approved"]'
ok "approval signal at the concurrency limit still exits 0" "[ $rc = 0 ]"

defaults; awaiting
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[{"identifier":"ENG-9","labels":[],"title":"x"}]}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
run
ok "waiting claim with no signal still occupies the slot, exits 1" "[ $rc = 1 ]"

# DEV-544: held claims do not count toward the implementation slots and have their own cap.
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[{"identifier":"ENG-9","labels":[],"title":"x"}]}}'; exit 0;;
  "linear issue") echo '{"result":{"issue":{"identifier":"'"$3"'","title":"x"},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
fixture_claims() { # KEY:STAGE[:held] ...
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app"
  local spec key rest stage
  for spec in "$@"; do
    key=${spec%%:*}; rest=${spec#*:}; stage=${rest%%:*}
    mkdir -p "$SF/state/claims/test-app/$key"
    if [ "$rest" != "$stage" ]; then
      printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","onHold":true}\n' "$key" "$stage" > "$SF/state/claims/test-app/$key/state.json"
    else
      printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"}\n' "$key" "$stage" > "$SF/state/claims/test-app/$key/state.json"
    fi
  done
}
set_limits() { jq ".limits.maxConcurrentImplementations=$1 | .limits.maxHeldClaims=$2" "$P" > "$T/p" && mv "$T/p" "$P"; }

defaults; fixture_claims ENG-1:spec:held ENG-2:dev:held ENG-3:qa:held ENG-4:dev ENG-5:claimed; set_limits 5 10
run
ok "five claims with three held leave room to claim up to three more (exits 0)" "[ $rc = 0 ]"

defaults; fixture_claims ENG-1:spec ENG-2:dev ENG-3:qa ENG-4:dev ENG-5:claimed; set_limits 5 10
run
ok "five non-held claims at the limit block claiming, exits 1 with no stderr" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; fixture_claims ENG-1:spec:held ENG-2:dev:held ENG-3:qa:held ENG-4:dev ENG-5:claimed; set_limits 2 10
run
ok "three held and two non-held claims fill a limit of 2: exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; fixture_claims ENG-1:spec:held; set_limits 1 10
run
ok "one held claim with maxConcurrentImplementations=1 exits 0" "[ $rc = 0 ]"
"$SF/bin/claimctl.sh" set-field ENG-1 onHold false
run
ok "the same claim leaving hold counts again at once and exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; fixture_claims ENG-1:spec:held ENG-2:dev:held; set_limits 5 2
run
ok "held count at maxHeldClaims with a free slot exits 1 and names the cap on stderr" "[ $rc = 1 ] && grep -q 'maxHeldClaims' '$T/err' && grep -q '(2)' '$T/err'"
set_limits 5 3
run
ok "held count below maxHeldClaims with a free slot exits 0" "[ $rc = 0 ]"

defaults; fixture_claims ENG-1:spec:held ENG-2:dev:held ENG-3:qa:held ENG-4:dev ENG-5:claimed; set_limits 5 10
SUMMARY=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active --summary)
run
ok "precheck and claimctl.sh active --summary agree when a free slot remains" "[ \"$SUMMARY\" = '2 active, 3 held' ] && [ $rc = 0 ]"

defaults; fixture_claims ENG-1:spec ENG-2:dev ENG-3:qa ENG-4:dev ENG-5:claimed; set_limits 5 10
SUMMARY=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active --summary)
run
ok "precheck and claimctl.sh active --summary agree when the limit is full" "[ \"$SUMMARY\" = '5 active, 0 held' ] && [ $rc = 1 ]"

echo "--- DEV-533: claim-aware intake only counts eligible unclaimed unblocked work"
mkdir -p "$T/rel"
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues")
    if [ -n "${STUB_ISSUES_FILE:-}" ] && [ -f "$STUB_ISSUES_FILE" ]; then cat "$STUB_ISSUES_FILE"; else echo '{"result":{"issues":[]}}'; fi
    exit 0;;
  "linear issue")
    if [ "$4" = "--relations" ]; then cat "$STUB_REL_DIR/$3.json"; exit 0; fi
    exit 99;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
export STUB_ISSUES_FILE="$T/issues.json" STUB_REL_DIR="$T/rel"
list_ticket() { # KEY...
  local arr='[]' k
  for k in "$@"; do arr=$(jq -c --arg k "$k" '. + [{identifier:$k,labels:[],title:"Work"}]' <<< "$arr"); done
  jq -n --argjson issues "$arr" '{result:{issues:$issues}}' > "$STUB_ISSUES_FILE"
}
rel_clear() { # KEY
  jq -n --arg k "$1" '{result:{issue:{identifier:$k},relations:[],meta:{partial:false,includeErrors:[],sections:{relations:{returned:0,cap:100,capReached:false,hasMore:false}}}}}' > "$T/rel/$1.json"
}
rel_blocked() { # KEY BLOCKER STATE
  jq -n --arg k "$1" --arg b "$2" --arg st "$3" '{result:{issue:{identifier:$k},relations:[{direction:"inbound",type:"blocks",relatedIssue:{identifier:$b,state:{name:$st}}}],meta:{partial:false,includeErrors:[],sections:{relations:{returned:1,cap:100,capReached:false,hasMore:false}}}}}' > "$T/rel/$1.json"
}
fresh() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app"
  set_overlap '.overlap={enabled:true,ignore:[]} | del(.repositories["Test App"].overlap)'
  set_limits 5 10
}
put_claim() { # KEY JSON
  mkdir -p "$SF/state/claims/test-app/$1"
  printf '%s\n' "$2" > "$SF/state/claims/test-app/$1/state.json"
}

defaults; fresh; list_ticket ENG-10; rel_clear ENG-10
run
ok "eligible agent-ready ticket with no claim exits 0" "[ $rc = 0 ] && grep -q 'linear issue ENG-10 --relations --json' '$STUB_LOG'"

defaults; fresh; list_ticket ENG-10; rel_clear ENG-10
put_claim ENG-10 '{"issue":"ENG-10","repo":"acme/test-app","stage":"claimed","stageStartedAt":"2026-01-01T00:00:00Z"}'
run
ok "active claim on the only eligible ticket exits 1 with no relations call" "[ $rc = 1 ] && ! grep -q 'linear issue ENG-10 --relations' '$STUB_LOG'"

defaults; fresh; list_ticket ENG-10; rel_clear ENG-10
put_claim ENG-10 '{"issue":"ENG-10","repo":"acme/test-app","stage":"spec","onHold":true,"stageStartedAt":"2026-01-01T00:00:00Z"}'
run
ok "onHold claim on the only eligible ticket exits 1 with no relations call" "[ $rc = 1 ] && ! grep -q 'linear issue ENG-10 --relations' '$STUB_LOG'"

defaults; fresh; list_ticket ENG-10; rel_clear ENG-10
put_claim ENG-10 '{"issue":"ENG-10","repo":"acme/test-app","kind":"idea","stage":"idea-design","stageStartedAt":"2026-01-01T00:00:00Z"}'
run
ok "idea-kind claim on the only eligible ticket exits 1 with no relations call" "[ $rc = 1 ] && ! grep -q 'linear issue ENG-10 --relations' '$STUB_LOG'"

defaults; fresh; list_ticket ENG-11 ENG-12; rel_blocked ENG-11 ENG-166 "In Progress"; rel_clear ENG-12
run
ok "blocked ticket and unblocked sibling exits 0" "[ $rc = 0 ] && grep -q 'linear issue ENG-11 --relations' '$STUB_LOG' && grep -q 'linear issue ENG-12 --relations' '$STUB_LOG'"

defaults; fresh; list_ticket ENG-11; rel_blocked ENG-11 ENG-166 "In Progress"
run
ok "blocked ticket alone exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; fresh; list_ticket ENG-10; rel_clear ENG-10
cp "$SF/bin/claimctl.sh" "$T/claimctl.real"
printf '#!/bin/bash\necho "simulated claim read failure" >&2\nexit 2\n' > "$SF/bin/claimctl.sh"; chmod +x "$SF/bin/claimctl.sh"
run
mv "$T/claimctl.real" "$SF/bin/claimctl.sh"
ok "a failing claimctl.sh active exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-intake.sh)' '$T/err' && grep -q 'simulated claim read failure' '$T/err'"


# DEV-535: an eligible ticket that already has an active claim is not new work.
defaults; awaiting; set_limits 5 10
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[{"identifier":"ENG-1","labels":[],"title":"x"}]}}'; exit 0;;
  "linear issue") echo '{"result":{"issue":{"identifier":"'"$3"'","title":"x"},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
run
ok "eligible ticket with an awaiting-approval claim and no signal exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; awaiting; set_limits 5 10
"$SF/bin/claimctl.sh" release ENG-1 released
run
ok "the same ticket with its claim released exits 0" "[ $rc = 0 ] && [ ! -s '$T/err' ]"

defaults; fixture_claims ENG-1:spec:held; set_limits 5 10
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[{"identifier":"ENG-9","labels":[],"title":"x"}]}}'; exit 0;;
  "linear issue") echo '{"result":{"issue":{"identifier":"'"$3"'","title":"x"},"relations":[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-1","state":{"name":"In Progress"}}}],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":1,"cap":100,"capReached":false,"hasMore":false}}}}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
run
ok "an eligible ticket blocked while the only claim is on hold exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults; fixture_claims ENG-1:spec:held; set_limits 5 10
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear list-issues") echo '{"result":{"issues":[{"identifier":"ENG-1","labels":[],"title":"x"}]}}'; exit 0;;
  "linear issue") echo '{"result":{"issue":{"identifier":"'"$3"'","title":"x"},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/orca"
run
ok "eligible ticket whose only claim is on hold exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"



echo "--- DEV-588: the intake precheck obeys the intake pause"
defaults; fresh
"$SF/bin/intake-pause.sh" set suite-owner "pausing intake" 60 >/dev/null 2>&1
run
ok "paused intake exits 1 with the pause note on stderr" "[ $rc = 1 ] && grep -q 'intake is paused by suite-owner until' '$T/err' && grep -q '(pausing intake)' '$T/err'"
ok "paused intake makes no orca call" "! grep -q '^orca ' '$STUB_LOG'"
past=$(utc_ago 5 M)
printf '{"owner":"suite-owner","reason":"expired","setAt":"%s","expiresAt":"%s"}\n' "$past" "$past" > "$SF/state/intake-pause.json"
run
ok "once the pause expires the precheck clears it and returns its normal result" "[ $rc = 0 ] && [ ! -e '$SF/state/intake-pause.json' ] && [ ! -s '$T/err' ]"
rm -f "$SF/state/intake-pause.json"; mkdir "$SF/state/intake-pause.json"
run
ok "unreadable pause state exits 2 and makes no orca call" "[ $rc = 2 ] && grep -q 'cannot read intake pause state' '$T/err' && ! grep -q '^orca ' '$STUB_LOG'"
rmdir "$SF/state/intake-pause.json"

# DEV-816: bin/sweep.sh reads the wake reason, so every exit 0 prints one and a quiet or failed run prints none.
defaults; awaiting
run STUB_LABELS_JSON='["merge-approved"]'
ok "an approved awaiting claim prints the reason with its ticket and pull request" "[ $rc = 0 ] && grep -qx 'awaiting-approval ENG-1 [0-9][0-9]*' '$T/out' && [ \$(wc -l < '$T/out' | tr -d ' ') = 1 ]"

ok "every exit 0 in this suite printed exactly one wake reason and no other exit printed on stdout (DEV-816)" "[ \"\$WAKES\" -gt 5 ] && [ -z \"\$WAKE_BAD\" ] || { echo \"\$WAKE_BAD\"; false; }"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
