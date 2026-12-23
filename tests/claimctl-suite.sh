#!/bin/bash
# tests/claimctl-suite.sh [REPO_DIR]
# Stub test for bin/claimctl.sh claim state: typed set-field values, fresh claims,
# re-claiming released or done claims in place, and refusing active claims.
# Uses a fake HOME, a local bare remote and stub gh and orca. Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-claimctl-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
state() { printf '%s\n' "$SFT/state/claims/test-app/$1/state.json"; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Claim state","description":"Test claim state writes."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

# A real checkout with a local bare origin so install and git checks need no network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# 3. Fresh claim keeps the existing behavior.
rc=0; "$SFT/bin/claimctl.sh" claim ENG-1 > "$T/log/claim-fresh" 2>&1 || rc=$?
ok "claim on a fresh key exits 0" "[ $rc = 0 ]"
ok "fresh claim records attempts 0 as a number and stage claimed" "jq -e '(.attempts|type)==\"number\" and .attempts==0 and .stage==\"claimed\"' '$(state ENG-1)' >/dev/null"

# 1. set-field stores integers as JSON numbers.
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
ok "set-field stores an integer as a JSON number" "jq -e '(.attempts|type)==\"number\" and .attempts==3' '$(state ENG-1)' >/dev/null"

# 2. set-field keeps strings and booleans typed, and supports null.
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-1 botSentAt "2026-12-14T10:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 flag true
"$SFT/bin/claimctl.sh" set-field ENG-1 note null
ok "set-field keeps a slug and an ISO timestamp as strings" "jq -e '(.reviewRoute|type)==\"string\" and .reviewRoute==\"bot\" and (.botSentAt|type)==\"string\" and .botSentAt==\"2026-12-14T10:00:00Z\"' '$(state ENG-1)' >/dev/null"
ok "set-field keeps true as a boolean" "jq -e '(.flag|type)==\"boolean\" and .flag==true' '$(state ENG-1)' >/dev/null"
ok "set-field stores null as null" "jq -e '.note==null and (has(\"note\"))' '$(state ENG-1)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-1 sha 0123
ok "set-field keeps a leading-zero digit string as a string" "jq -e '(.sha|type)==\"string\" and .sha==\"0123\"' '$(state ENG-1)' >/dev/null"

# 4. claim re-claims a released claim in place, keeping history.
"$SFT/bin/claimctl.sh" claim ENG-2 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-2 attempts 2
"$SFT/bin/claimctl.sh" set-field ENG-2 startedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-2 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-2 dispatchId disp-old
"$SFT/bin/claimctl.sh" set-field ENG-2 heartbeatAt "2026-01-02T03:04:06Z"
"$SFT/bin/claimctl.sh" release ENG-2 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-2 > "$T/log/claim-released" 2>&1 || rc=$?
ok "claim on a released claim succeeds" "[ $rc = 0 ]"
ok "re-claim sets stage claimed" "jq -e '.stage==\"claimed\"' '$(state ENG-2)' >/dev/null"
ok "re-claim keeps attempts as a number and startedAt" "jq -e '(.attempts|type)==\"number\" and .attempts==2 and .startedAt==\"2026-01-02T03:04:05Z\"' '$(state ENG-2)' >/dev/null"
ok "re-claim keeps issue, owner and repo history" "jq -e '.issue==\"ENG-2\" and .owner==\"factory-lead\" and .repo==\"acme/test-app\"' '$(state ENG-2)' >/dev/null"
ok "re-claim clears releasedAt, dispatchId and heartbeatAt" "jq -e '(has(\"releasedAt\")|not) and (has(\"dispatchId\")|not) and (has(\"heartbeatAt\")|not)' '$(state ENG-2)' >/dev/null"
ok "re-claim releases its claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-2' ]"

# 5. claim re-claims a done claim with the same history-keeping rules.
"$SFT/bin/claimctl.sh" claim ENG-3 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-3 attempts 1
"$SFT/bin/claimctl.sh" set-field ENG-3 startedAt "2026-02-03T04:05:06Z"
"$SFT/bin/claimctl.sh" set-field ENG-3 dispatchId disp-done
"$SFT/bin/claimctl.sh" set-field ENG-3 heartbeatAt "2026-02-03T04:05:07Z"
"$SFT/bin/claimctl.sh" release ENG-3 'done'
rc=0; "$SFT/bin/claimctl.sh" claim ENG-3 > "$T/log/claim-done" 2>&1 || rc=$?
ok "claim on a done claim succeeds" "[ $rc = 0 ]"
ok "done re-claim keeps attempts and startedAt and sets stage claimed" "jq -e '.stage==\"claimed\" and (.attempts|type)==\"number\" and .attempts==1 and .startedAt==\"2026-02-03T04:05:06Z\"' '$(state ENG-3)' >/dev/null"
ok "done re-claim clears releasedAt, dispatchId and heartbeatAt" "jq -e '(has(\"releasedAt\")|not) and (has(\"dispatchId\")|not) and (has(\"heartbeatAt\")|not)' '$(state ENG-3)' >/dev/null"

# 6. claim still refuses an active claim and leaves its state untouched.
"$SFT/bin/claimctl.sh" claim ENG-4 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-4 dev
cp "$(state ENG-4)" "$T/eng4-before"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-4 > "$T/log/claim-active" 2>&1 || rc=$?
ok "claim on an active claim exits 1" "[ $rc = 1 ]"
ok "claim on an active claim leaves state.json unchanged" "cmp -s '$(state ENG-4)' '$T/eng4-before'"

# 7. Re-claim is not a wipe: prior stage fields survive.
ok "re-claim keeps a prior stage-specific field" "jq -e '.reviewRoute==\"bot\"' '$(state ENG-2)' >/dev/null"

# 8. Re-claiming an idea-lane claim switches it to the implementation lane.
"$SFT/bin/idea-claim.sh" ENG-5 > "$T/log/idea-claim-released" 2>&1 || exit 1
ok "idea-claim creates a kind idea claim" "jq -e '.kind==\"idea\" and .stage==\"idea-design\"' '$(state ENG-5)' >/dev/null"
"$SFT/bin/claimctl.sh" release ENG-5 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-5 > "$T/log/claim-idea-released" 2>&1 || rc=$?
ok "claim on a released idea claim succeeds" "[ $rc = 0 ]"
ok "released idea re-claim sets kind impl and stage claimed" "jq -e '.kind==\"impl\" and .stage==\"claimed\"' '$(state ENG-5)' >/dev/null"
ok "released idea re-claim counts in implementation active claims" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-5"
ok "released idea re-claim is not in idea active claims" "! '$SFT/bin/claimctl.sh' active idea | grep -qx ENG-5"

"$SFT/bin/idea-claim.sh" ENG-6 > "$T/log/idea-claim-done" 2>&1 || exit 1
"$SFT/bin/claimctl.sh" release ENG-6 'done'
rc=0; "$SFT/bin/claimctl.sh" claim ENG-6 > "$T/log/claim-idea-done" 2>&1 || rc=$?
ok "claim on a done idea claim succeeds" "[ $rc = 0 ]"
ok "done idea re-claim sets kind impl and stage claimed" "jq -e '.kind==\"impl\" and .stage==\"claimed\"' '$(state ENG-6)' >/dev/null"
ok "done idea re-claim counts in implementation active claims" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-6"

# 9. Release and re-claim clear a stale onHold exemption.
"$SFT/bin/claimctl.sh" claim ENG-7 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-7 onHold true
"$SFT/bin/claimctl.sh" release ENG-7 released
ok "release clears onHold" "jq -e '.onHold != true' '$(state ENG-7)' >/dev/null"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-7 > "$T/log/claim-onhold-released" 2>&1 || rc=$?
ok "claim on a released onHold claim succeeds" "[ $rc = 0 ]"
ok "re-claim after release has onHold not true" "jq -e '.stage==\"claimed\" and (.onHold != true)' '$(state ENG-7)' >/dev/null"

"$SFT/bin/claimctl.sh" release ENG-7 'done'
jq '.onHold=true' "$(state ENG-7)" > "$T/eng7-held" && mv "$T/eng7-held" "$(state ENG-7)"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-7 > "$T/log/claim-onhold-done" 2>&1 || rc=$?
ok "re-claim of a done onHold claim clears onHold" "jq -e '.stage==\"claimed\" and (.onHold != true)' '$(state ENG-7)' >/dev/null"

# 9b. Release and re-claim clear stale overlap and blocker fields so a later owner hold stays owner.
"$SFT/bin/claimctl.sh" claim ENG-8 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-8 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-8 overlapPr 19
"$SFT/bin/claimctl.sh" set-field ENG-8 overlapIssue ENG-2
"$SFT/bin/claimctl.sh" set-field ENG-8 blockerIssue ENG-3
"$SFT/bin/claimctl.sh" release ENG-8 released
ok "release clears stale overlap and blocker fields" "jq -e '(.onHold != true) and (.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null' '$(state ENG-8)' >/dev/null"
jq '.onHold=true | .overlapPr=19 | .overlapIssue="ENG-2" | .blockerIssue="ENG-3"' "$(state ENG-8)" > "$T/eng8-stale" && mv "$T/eng8-stale" "$(state ENG-8)"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-8 > "$T/log/claim-stale-fields" 2>&1 || rc=$?
ok "re-claim clears stale overlap and blocker fields" "[ $rc = 0 ] && jq -e '(.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null' '$(state ENG-8)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-8 onHold true
hk=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-8)")
ok "a new hold after re-claim is classified as an owner hold" "[ \"$hk\" = owner ]"

# 9c. Setting onHold true starts a fresh hold: a stale overlapPr, overlapIssue or blockerIssue left by a
# direct onHold false (not a release or a re-claim) does not survive it, so a later owner hold is never
# misread as an overlap or blocker hold.
"$SFT/bin/claimctl.sh" claim ENG-9 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-9 overlapPr 30
"$SFT/bin/claimctl.sh" set-field ENG-9 overlapIssue ENG-2
"$SFT/bin/claimctl.sh" set-field ENG-9 blockerIssue ENG-3
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold false
ok "a direct onHold false leaves overlapPr, overlapIssue and blockerIssue stale" "jq -e '.overlapPr==30 and .overlapIssue==\"ENG-2\" and .blockerIssue==\"ENG-3\"' '$(state ENG-9)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold true
ok "setting onHold true again clears the stale fields before the new hold starts" "jq -e '(.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null and .onHold==true' '$(state ENG-9)' >/dev/null"
hk9=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-9)")
ok "the new hold is classified as an owner hold, not an overlap or blocker hold" "[ \"$hk9\" = owner ]"

# 10. Per-ticket claim lock subcommands: acquire, refuse while held, unlock.
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock exits 0 on a free claim" "[ $rc = 0 ] && [ -d '$SFT/state/locks/claim-test-app-ENG-7' ]"
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock exits 1 while the claim lock is held" "[ $rc = 1 ]"
rc=0; "$SFT/bin/claimctl.sh" unlock ENG-7 || rc=$?
ok "claimctl.sh unlock releases the claim lock" "[ $rc = 0 ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-7' ]"
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock can be acquired again after unlock" "[ $rc = 0 ]"
"$SFT/bin/claimctl.sh" unlock ENG-7

# 11. DEV-544: held claims do not count as active; active --summary and held report the split.
fresh_claims() { rm -rf "$SFT/state/claims/test-app"; mkdir -p "$SFT/state/claims/test-app"; }
mk_claim() { # KEY STAGE [ONHOLD]
  mkdir -p "$SFT/state/claims/test-app/$1"
  if [ "${3:-}" = true ]; then
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","onHold":true}\n' "$1" "$2" > "$(state "$1")"
  else
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"}\n' "$1" "$2" > "$(state "$1")"
  fi
}
fresh_claims
mk_claim ENG-11 dev true
mk_claim ENG-12 dev
mk_claim ENG-13 claimed
ok "active still lists a held claim" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-11"
ok "held lists only the held claim" "[ \"\$('$SFT/bin/claimctl.sh' held)\" = ENG-11 ]"
ok "active --summary prints 2 active, 1 held" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 1 held' ]"
ok "active all --summary accepts the filter and the flag together" "[ \"\$('$SFT/bin/claimctl.sh' active all --summary)\" = '2 active, 1 held' ]"

fresh_claims
mk_claim ENG-14 dev true
ok "one held claim alone is 0 active, 1 held" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '0 active, 1 held' ]"
"$SFT/bin/claimctl.sh" set-field ENG-14 onHold false
ok "clearing onHold moves the claim back into the active count at once" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
"$SFT/bin/claimctl.sh" set-field ENG-14 onHold true
ok "held lists the claim while it is parked" "[ \"\$('$SFT/bin/claimctl.sh' held)\" = ENG-14 ]"

fresh_claims
mk_claim ENG-15 "done" true
mk_claim ENG-16 released true
ok "done and released claims are in neither count, held or not" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '0 active, 0 held' ]"
ok "held with no held claim prints nothing and exits 0" "out=\$('$SFT/bin/claimctl.sh' held); rc=\$?; [ -z \"\$out\" ] && [ \$rc = 0 ]"

# 12. DEV-544: with two repositories and FACTORY_PROJECT unset, active --summary
# aggregates every repository into one global line; setting it keeps one project.
env PROJECT_NAME="Second App" GITHUB_REPO=acme/second-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build' "$D/setup/init.sh" add-repo > "$T/log/add-repo" 2>&1 || { cat "$T/log/add-repo"; exit 1; }
mk_repo_claim() { # SLUG KEY STAGE [ONHOLD]
  mkdir -p "$SFT/state/claims/$1/$2"
  if [ "${4:-}" = true ]; then
    printf '{"issue":"%s","repo":"acme/%s","stage":"%s","onHold":true}\n' "$2" "$1" "$3" > "$SFT/state/claims/$1/$2/state.json"
  else
    printf '{"issue":"%s","repo":"acme/%s","stage":"%s"}\n' "$2" "$1" "$3" > "$SFT/state/claims/$1/$2/state.json"
  fi
}
fresh_both() { rm -rf "$SFT/state/claims/test-app" "$SFT/state/claims/second-app"; mkdir -p "$SFT/state/claims/test-app" "$SFT/state/claims/second-app"; }

fresh_both
mk_repo_claim test-app ENG-21 dev
mk_repo_claim second-app ENG-22 claimed
ok "two repositories with one running claim each print one global summary" "[ \"\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 0 held' ]"
ok "FACTORY_PROJECT set keeps the per-project summary for Test App" "[ \"\$(FACTORY_PROJECT='Test App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
ok "FACTORY_PROJECT set keeps the per-project summary for Second App" "[ \"\$(FACTORY_PROJECT='Second App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
mk_repo_claim second-app ENG-23 spec true
ok "global summary sums held claims across repositories" "[ \"\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 1 held' ]"
ok "per-project summary keeps that project's held count" "[ \"\$(FACTORY_PROJECT='Second App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 1 held' ]"
ok "plain active output still lists claims from both repositories" "out=\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active); printf '%s\n' \"\$out\" | grep -qx ENG-21 && printf '%s\n' \"\$out\" | grep -qx ENG-22 && printf '%s\n' \"\$out\" | grep -qx ENG-23"

# 13. The factory release reason marker survives release only until a re-claim, set-stage or plain release.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-30 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage dev made no progress"
ok "release with a factory reason records the factoryReleaseReason marker" "jq -e '.factoryReleaseReason==\"stage dev made no progress\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-30 || exit 1
ok "re-claim clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage review stalled"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-30 review
ok "set-stage clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage review stalled"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released
ok "a plain release clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"

echo "--- 14: a re-claim resets attempts and clears the owner ask fields when the claim had been left with the owner"
export FACTORY_PROJECT="Test App"
for sig in ownerAskedAt ownerAskLabelPending factoryReleaseReason; do
  case "$sig" in
    ownerAskedAt) K=ENG-40;;
    ownerAskLabelPending) K=ENG-41;;
    factoryReleaseReason) K=ENG-42;;
  esac
  "$SFT/bin/claimctl.sh" claim "$K" || exit 1
  "$SFT/bin/claimctl.sh" set-field "$K" attempts 3
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt "2026-01-02T03:04:05Z"
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskBlocker "1 unresolved review thread(s)"
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskLabelPending true
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskCommentPending true
  case "$sig" in
    ownerAskedAt) ;;
    ownerAskLabelPending) "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt null; "$SFT/bin/claimctl.sh" set-field "$K" ownerAskLabelPending false;;
    factoryReleaseReason) "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt null;;
  esac
  "$SFT/bin/claimctl.sh" release "$K" released
  if [ "$sig" = factoryReleaseReason ]; then "$SFT/bin/claimctl.sh" set-field "$K" factoryReleaseReason "stage review made no progress"; fi
  rc=0; "$SFT/bin/claimctl.sh" claim "$K" > "$T/log/claim-$K" 2>&1 || rc=$?
  ok "re-claim with $sig exits 0 and resets attempts to 0" "[ $rc = 0 ] && jq -e '.stage==\"claimed\" and .attempts==0' '$(state "$K")' >/dev/null"
  ok "re-claim with $sig clears the four ownerAsk fields" "jq -e '(has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not)' '$(state "$K")' >/dev/null"
done

"$SFT/bin/claimctl.sh" claim ENG-43 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-43 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-43 ownerAskedAt "2026-01-02T03:04:05Z"
mkdir -p "$SFT/state/claims/test-app/ENG-43/pending-updates"
printf '{"attemptsDelta":1,"set":{"staleReviewPending":true,"pendingChangesRequested":"tok-old"}}\n' > "$SFT/state/claims/test-app/ENG-43/pending-updates/update-old.json"
"$SFT/bin/claimctl.sh" release ENG-43 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-43 > "$T/log/claim-ENG-43" 2>&1 || rc=$?
ok "a resetting re-claim folds the pending-updates journal before resetting attempts" "[ $rc = 0 ] && jq -e '.attempts==0 and .staleReviewPending==true and .pendingChangesRequested==\"tok-old\"' '$(state ENG-43)' >/dev/null"
ok "a resetting re-claim removes the folded pending-updates journal" "[ ! -d '$SFT/state/claims/test-app/ENG-43/pending-updates' ]"

"$SFT/bin/claimctl.sh" claim ENG-44 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-44 attempts 2
"$SFT/bin/claimctl.sh" release ENG-44 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-44 > "$T/log/claim-ENG-44" 2>&1 || rc=$?
ok "a re-claim with none of the owner signals keeps attempts" "[ $rc = 0 ] && jq -e '.attempts==2' '$(state ENG-44)' >/dev/null"
ok "a re-claim with none of the owner signals still clears the ownerAsk fields" "jq -e '(has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not)' '$(state ENG-44)' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
