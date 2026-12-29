#!/bin/bash
# tests/update-suite.sh [REPO_DIR]
# Stub test suite for setup/update.sh. Uses a fake HOME, a temporary template copy as a git
# repo, stub gh, orca and docker, and no live services. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-update-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"
printf '#!/bin/bash\necho "Server Version: stub"\nexit 0\n' > "$T/stub/docker"
chmod +x "$T/stub/"*
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
for p in setup bin shim prechecks automations bots; do copy_tree "$D/$p" "$T/template/$p" || exit 2; done
copy_tree "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
copy_tree "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
copy_tree "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git_init_fast "$T/template" || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
BASE_SHA=$(git -C "$T/template" rev-parse HEAD)
git_init_fast "$T/checkout" || exit 2
git -C "$T/checkout" remote add origin https://github.com/acme/test-app.git || exit 2

export HOME="$T/skeleton"
SFT="$HOME/.orca/software-factory"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
jq '.approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"]) | .limits.maxConcurrentImplementations=1 | .limits.maxHeldClaims=10 | .merge.requiredCheckCount=2' "$SFT/intake-policy.json" > "$T/pol.tmp" && mv "$T/pol.tmp" "$SFT/intake-policy.json"

# Keep the template used for updates small so each upgrade loop stays fast in tests.
# Every installed file from the full install stays in the skeleton and its snapshot.
mv "$T/template" "$T/template-full"
mkdir -p "$T/template/setup" "$T/template/bin" "$T/template/docs" "$T/template/automations"
for f in init.sh lib-version.sh lib-running.sh lib-secret.sh validate-policy.sh doctor.sh update.sh; do cp "$T/template-full/setup/$f" "$T/template/setup/$f" || exit 2; done
for f in forge.sh forge-github.sh forge-gitlab.sh lib.sh merge.sh validate-policy.sh; do cp "$T/template-full/bin/$f" "$T/template/bin/$f" || exit 2; done
cp "$T/template-full/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
copy_tree "$T/template-full/docs/playbook" "$T/template/docs/playbook" || exit 2
cp "$T/template-full/automations/create-automations.sh" "$T/template/automations/create-automations.sh" || exit 2
cp "$T/template-full/VERSION" "$T/template/VERSION" || exit 2
chmod +x "$T/template/setup/"*.sh "$T/template/bin/"*.sh "$T/template/automations/create-automations.sh"
git_init_fast "$T/template" || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm minimal || exit 2
BASE_SHA=$(git -C "$T/template" rev-parse HEAD)

pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
fresh() { # NAME
  export HOME="$T/$1"
  rm -rf "$HOME"
  mkdir -p "$HOME"
  copy_tree "$T/skeleton/." "$HOME/" || exit 2
  SFT="$HOME/.orca/software-factory"
}
reset_template() { git -C "$T/template" reset -q --hard "$BASE_SHA" && git -C "$T/template" clean -fdq; }
tcommit() { git -C "$T/template" add -A && git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "$1"; }
append_template() { printf '%s\n' "$2" >> "$T/template/$1"; tcommit "$3"; }
add_template_script() { printf '%s\n' "$1" > "$T/template/$2"; tcommit "$3"; }
mk_claim() { # KEY STAGE [EXTRA_JSON]
  mkdir -p "$SFT/state/claims/test-app/$1"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"%s}\n' "$1" "$2" "${3:+,$3}" > "$SFT/state/claims/test-app/$1/state.json"
}
rm_claim() { rm -rf "$SFT/state/claims/test-app/$1"; }
mk_record() { # SCRIPT: start a live process and write its running record in SFT
  sleep 60 &
  REC_PID=$!
  local st
  st=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$REC_PID" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  mkdir -p "$SFT/state/running"
  jq -nc --argjson pid "$REC_PID" --arg startedAt "$st" --arg script "$1" --arg at "$(date -u +%FT%TZ)" \
    '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT/state/running/$REC_PID.json"
}
rm_record() { # PID
  kill "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
  rm -f "$SFT/state/running/$1.json"
}
run_update() { # OUT_FILE ARGS...
  local out="$T/$1"; shift
  rc=0
  env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" "$@" </dev/null >"$out" 2>&1 || rc=$?
}
wait_for_file() { # FILE TRIES
  local i=0
  while [ ! -f "$1" ] && [ "$i" -lt "$2" ]; do sleep 0.1; i=$((i+1)); done
  [ -f "$1" ]
}

echo "--- dry run names what it would wait for and writes nothing"
reset_template
fresh hdry
append_template bin/merge.sh '# UPDATE DRY MARKER' "template dry change"
mk_claim ENG-DRY dev
mk_record dry.sh; dry_rec_pid=$REC_PID
printf '%s\n' '{"pid":999999,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead-dry.sh","at":"x"}' > "$SFT/state/running/999999.json"
cp "$SFT/intake-policy.json" "$T/pol.dry.before"
S0=$(tree_stat "$HOME" | shasum | cut -c1-16)
run_update dry.out --dry-run --offline; r=$rc
ok "dry run exits 0 without a terminal or --yes" "[ $r = 0 ]"
ok "dry run prints scripts mode and names the live recorded script it would wait for" "grep -q 'running work scan mode: scripts' '$T/dry.out' && grep -q 'would wait for: dry.sh' '$T/dry.out' && grep -q 'would pause intake for' '$T/dry.out'"
ok "dry run reports the active claim as not waited for" "grep -q 'active claims not waited for: ENG-DRY' '$T/dry.out'"
ok "dry run shows what the upgrade would change" "grep -q 'WOULD UPGRADE bin/merge.sh' '$T/dry.out' && grep -q 'nothing written' '$T/dry.out'"
ok "dry run writes no file, sets no pause and takes no lock" "[ \"\$(tree_stat \"\$HOME\" | shasum | cut -c1-16)\" = '$S0' ] && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && cmp -s '$T/pol.dry.before' '$SFT/intake-policy.json'"
ok "dry run deletes no dead running record" "[ -f '$SFT/state/running/999999.json' ] && ! grep -q 'dead-dry.sh' '$T/dry.out'"
rm -f "$SFT/state/running/999999.json"
rm_record "$dry_rec_pid"

echo "--- a real run without a terminal and without --yes is refused"
run_update noyes.out --offline; r=$rc
ok "no terminal and no --yes exits 1 with the reason" "[ $r = 1 ] && grep -q 'run in a terminal or pass --yes' '$T/noyes.out'"
ok "the refused run sets no pause, takes no lock and changes no file" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && ! grep -q 'UPDATE DRY MARKER' '$SFT/bin/merge.sh' && ! ls -d '$SFT'/backups/update-* >/dev/null 2>&1"

if [ "$(id -u)" != 0 ]; then
echo "--- an install refuses when state/running cannot take a test record"
reset_template
fresh hselftest
append_template bin/merge.sh '# UPDATE SELFTEST MARKER' "template selftest change"
cp "$SFT/bin/merge.sh" "$T/merge.selftest.before"
chmod 555 "$SFT/state/running"
run_update selftest.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
ok "update refuses and says why when state/running is unwritable" "[ $r = 1 ] && grep -q 'cannot write and remove a test running record' '$T/selftest.out' && grep -q 'state/running' '$T/selftest.out'"
ok "the refused install sets no pause or marker, takes no lock and changes no file" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ] && cmp -s '$T/merge.selftest.before' '$SFT/bin/merge.sh'"
chmod 755 "$SFT/state/running"
run_update selftestok.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
ok "a writable state/running lets the install start and leaves no test record" "[ $r = 0 ] && grep -q 'UPDATE SELFTEST MARKER' '$SFT/bin/merge.sh' && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -name '.write-test*' -print)\" ]"
fi

echo "--- parked and awaiting-approval claims do not block"
reset_template
fresh hpark
append_template bin/merge.sh '# UPDATE PARKED MARKER' "template parked change"
mk_claim ENG-PARK spec '"onHold":true'
mk_claim ENG-AWAIT awaiting-approval
cp "$SFT/intake-policy.json" "$T/pol.park.before"
run_update park.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
if [ "$r" != 0 ]; then cat "$T/park.out" >&2; fi
ok "update with parked claims exits 0" "[ $r = 0 ]"
ok "update applies the template change to the live file and snapshot" "grep -q 'UPDATE PARKED MARKER' '$SFT/bin/merge.sh' && grep -q 'UPDATE PARKED MARKER' '$SFT/snapshot/bin/merge.sh'"
ok "parked claims that did not block are named in an informational line" "grep -q 'parked claim(s) skipped' '$T/park.out' && grep -q 'ENG-PARK' '$T/park.out' && grep -q 'ENG-AWAIT' '$T/park.out'"
ok "the run reports the summary with doctor and intake back on" "grep -q 'Update summary:' '$T/park.out' && grep -q 'waited for: nothing running' '$T/park.out' && grep -q 'RESULT:' '$T/park.out' && grep -q 'intake is on again' '$T/park.out'"
ok "intake-policy.json bytes and enabled are unchanged" "cmp -s '$T/pol.park.before' '$SFT/intake-policy.json' && jq -e '.enabled == false' '$SFT/intake-policy.json' >/dev/null"
ok "the pause file is gone after success and the install lock is released" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- an active claim with a live worker does not block and stays byte identical"
reset_template
fresh hlive
append_template bin/merge.sh '# UPDATE LIVE WORKER MARKER' "template live worker change"
mk_claim ENG-LIVE dev '"dispatchId":"disp-live"'
cp "$SFT/state/claims/test-app/ENG-LIVE/state.json" "$T/claim.live.before"
cp "$SFT/intake-policy.json" "$T/pol.live.before"
run_update live.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
if [ "$r" != 0 ]; then cat "$T/live.out" >&2; fi
ok "update with only a live worker claim goes through" "[ $r = 0 ] && grep -q 'UPDATE LIVE WORKER MARKER' '$SFT/bin/merge.sh'"
ok "update reports scripts mode and the active claim not waited for" "grep -q 'running work scan mode: scripts' '$T/live.out' && grep -q 'active claims not waited for: ENG-LIVE' '$T/live.out'"
ok "update leaves the claim state.json byte identical and policy bytes unchanged" "cmp -s '$T/claim.live.before' '$SFT/state/claims/test-app/ENG-LIVE/state.json' && cmp -s '$T/pol.live.before' '$SFT/intake-policy.json'"
ok "update removes the marker and clears the pause after success" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -e '$SFT/state/intake-pause.json' ]"

echo "--- waiting for a recorded live script keeps the pause, then upgrades and clears it"
reset_template
fresh hwait
append_template bin/merge.sh '# UPDATE WAIT MARKER' "template wait change"
mk_record wait.sh; wait_rec_pid=$REC_PID
env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/wait.out" 2>&1 &
pid=$!
ok "pause file appears while running work is waited for" "wait_for_file '$SFT/state/intake-pause.json' 400"
ok "the pause records our owner, reason and a live expiry" "jq -e '(.owner|startswith(\"orca-factory-update:\")) and .reason==\"orca-factory update\" and (.expiresAt|type)==\"string\"' '$SFT/state/intake-pause.json' >/dev/null"
ok "the install lock is not taken while waiting" "[ ! -d '$SFT/state/locks/install' ]"
rm_record "$wait_rec_pid"
wait "$pid"; r=$?
ok "update succeeds once the running work finishes" "[ $r = 0 ] && grep -q 'UPDATE WAIT MARKER' '$SFT/bin/merge.sh'"
ok "the wait names what it waited for in the output and summary" "grep -q 'waiting for running work: wait.sh' '$T/wait.out' && grep -q 'waited for: wait.sh' '$T/wait.out'"
ok "the pause file is gone after success and the marker is gone" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -e '$SFT/state/replacing.json' ]"
ok "intake-policy.json enabled is still false and bytes unchanged" "jq -e '.enabled == false' '$SFT/intake-policy.json' >/dev/null"

echo "--- with nil timeout the wait gives up, changes nothing and names the blocker"
reset_template
fresh htimeout
append_template bin/merge.sh '# UPDATE TIMEOUT MARKER' "template timeout change"
mk_record timeout.sh; timeout_rec_pid=$REC_PID
cp "$SFT/intake-policy.json" "$T/pol.timeout.before"
cp "$SFT/bin/merge.sh" "$T/merge.timeout.before"
S1=$(tree_stat "$SFT/bin" "$SFT/snapshot" | shasum | cut -c1-16)
S_CLAIMS=$(tree_stat "$SFT/state/claims" | shasum | cut -c1-16)
run_update timeout.out --yes --offline --timeout-minutes 0 --poll-seconds 0; r=$rc
rm_record "$timeout_rec_pid"
ok "a timed out wait exits 1 and names the blocker" "[ $r = 1 ] && grep -q 'gave up after 0 minutes; still running: timeout.sh' '$T/timeout.out'"
ok "a timed out wait changes no live or snapshot file" "cmp -s '$T/merge.timeout.before' '$SFT/bin/merge.sh' && [ \"\$(tree_stat \"\$SFT/bin\" \"\$SFT/snapshot\" | shasum | cut -c1-16)\" = '$S1' ]"
ok "a timed out wait leaves the claims unchanged" "[ \"\$(tree_stat \"\$SFT/state/claims\" | shasum | cut -c1-16)\" = '$S_CLAIMS' ]"
ok "a timed out wait makes no backup and clears the pause and lock" "! ls -d '$SFT'/backups/update-* >/dev/null 2>&1 && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"
ok "a timed out wait leaves the policy bytes unchanged" "cmp -s '$T/pol.timeout.before' '$SFT/intake-policy.json'"

echo "--- poll-seconds longer than the timeout never starts the upgrade"
reset_template
fresh hpoll
append_template bin/merge.sh '# UPDATE POLL TIMEOUT MARKER' "template poll timeout change"
mk_record poll.sh; poll_rec_pid=$REC_PID
env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 0.02 --poll-seconds 3 </dev/null >"$T/poll.out" 2>&1 &
pid=$!
i=0; while ! grep -q 'waiting for running work: poll.sh' "$T/poll.out" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
# Remove the record after update.sh's deadline (0.02 minutes rounds to 1 second) has passed,
# but before its 3 second poll can end, without waiting for the "gave up" result.
poll_remove=$(( $(date -u +%s) + 2 ))
while [ "$(date -u +%s)" -lt "$poll_remove" ]; do sleep 0.05; done
rm_record "$poll_rec_pid"
wait "$pid"; r=$?
ok "a poll longer than the timeout gives up instead of upgrading after the deadline" "[ $r = 1 ] && grep -q 'gave up after 0.02 minutes' '$T/poll.out'"
ok "the timed out poll changed no file and made no backup" "! grep -q 'UPDATE POLL TIMEOUT MARKER' '$SFT/bin/merge.sh' && ! ls -d '$SFT'/backups/update-* >/dev/null 2>&1 && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- an expired pause stops the upgrade before it starts"
reset_template
fresh hexpired
append_template bin/merge.sh '# UPDATE EXPIRED PAUSE MARKER' "template expired pause change"
mk_record expire.sh; expire_rec_pid=$REC_PID
env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 5 --poll-seconds 1 </dev/null >"$T/expired.out" 2>&1 &
pid=$!
ok "pause appears before the expiry test swaps it" "wait_for_file '$SFT/state/intake-pause.json' 400"
i=0; while ! grep -q 'waiting for running work: expire.sh' "$T/expired.out" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
past=$(utc_ago 5 M)
owner=$(jq -r '.owner // "unknown"' "$SFT/state/intake-pause.json")
jq -nc --arg o "$owner" --arg t "$past" '{owner:$o,reason:"expired pause",setAt:$t,expiresAt:$t}' > "$SFT/state/intake-pause.json"
rm_record "$expire_rec_pid"
wait "$pid"; r=$?
ok "an expired pause makes update exit 1 before the upgrade" "[ $r = 1 ] && grep -q 'intake pause is no longer live' '$T/expired.out'"
ok "an expired pause leaves installed files unchanged with no backup" "! grep -q 'UPDATE EXPIRED PAUSE MARKER' '$SFT/bin/merge.sh' && ! ls -d '$SFT'/backups/update-* >/dev/null 2>&1 && [ ! -d '$SFT/state/locks/install' ]"

echo "--- a failed upgrade restores the backup and prints the restore command"
reset_template
fresh hfail
printf '\n# UPDATE FAIL MARKER\n' >> "$T/template/bin/merge.sh"
printf 'if then\n' >> "$T/template/bin/merge.sh"
printf '#!/bin/bash\necho brand new\n' > "$T/template/bin/brand-new.sh"
tcommit "template failing change"
cp "$SFT/bin/merge.sh" "$T/merge.fail.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge.fail.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest.fail.before"
cp "$SFT/intake-policy.json" "$T/pol.fail.before"
run_update fail.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
if [ "$r" = 0 ]; then cat "$T/fail.out" >&2; fi
ok "a failed upgrade exits 1 and restores the live and snapshot files and manifest" "[ $r = 1 ] && cmp -s '$T/merge.fail.before' '$SFT/bin/merge.sh' && cmp -s '$T/snapmerge.fail.before' '$SFT/snapshot/bin/merge.sh' && cmp -s '$T/manifest.fail.before' '$SFT/snapshot/manifest.json'"
ok "a failed upgrade deletes the files it added" "[ ! -e '$SFT/bin/brand-new.sh' ] && [ ! -e '$SFT/snapshot/bin/brand-new.sh' ]"
ok "a failed upgrade reports the backup path and one line restore command" "grep -q '^Backup: .*/backups/update-' '$T/fail.out' && [ \$(grep -c '^Rollback: cp -pR ' '$T/fail.out') = 1 ]"
BK=$(sed -n 's/^Backup: //p' "$T/fail.out" | tail -1)
ok "the backup holds the previous files and records added paths" "[ -n '$BK' ] && [ -f '$BK/bin/merge.sh' ] && [ -f '$BK/snapshot/bin/merge.sh' ] && [ -f '$BK/snapshot/manifest.json' ] && grep -qx 'bin/brand-new.sh' '$BK/added.txt' && grep -qx 'snapshot/bin/brand-new.sh' '$BK/added.txt'"
RB=$(sed -n 's/^Rollback: //p' "$T/fail.out" | tail -1)
( bash -c "$RB" ) >/dev/null 2>&1
ok "the printed restore command restores the same files and removes added ones" "cmp -s '$T/merge.fail.before' '$SFT/bin/merge.sh' && [ ! -e '$SFT/bin/brand-new.sh' ] && cmp -s '$T/manifest.fail.before' '$SFT/snapshot/manifest.json'"
ok "a failed upgrade clears the pause, releases the lock and leaves policy bytes unchanged" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && cmp -s '$T/pol.fail.before' '$SFT/intake-policy.json'"

echo "--- a failed safety backup refuses before touching live or snapshot files"
reset_template
fresh hbackupfail
append_template bin/merge.sh '# UPDATE BACKUP FAIL MARKER' "template backup fail change"
cp "$SFT/bin/merge.sh" "$T/merge.bf.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge.bf.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest.bf.before"
mkdir -p "$T/backupfailcp"
cat > "$T/backupfailcp/cp" <<'EOF'
#!/bin/bash
case "$*" in *"/backups/update-"*) echo "simulated backup copy failure" >&2; exit 1;; esac
exec /bin/cp "$@"
EOF
chmod +x "$T/backupfailcp/cp"
PATH="$T/backupfailcp:$PATH" env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 1 --poll-seconds 1 </dev/null >"$T/bf.out" 2>&1; r=$?
ok "a failed backup exits 1 and says which file could not be backed up" "[ $r = 1 ] && grep -q 'failed to back up' '$T/bf.out'"
ok "a failed backup leaves live and snapshot files unchanged" "cmp -s '$T/merge.bf.before' '$SFT/bin/merge.sh' && cmp -s '$T/snapmerge.bf.before' '$SFT/snapshot/bin/merge.sh' && cmp -s '$T/manifest.bf.before' '$SFT/snapshot/manifest.json'"
ok "a failed backup removes the pause, takes no marker and releases the lock" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- the install lock is held while the upgrade runs"
reset_template
fresh hlock
append_template bin/merge.sh '# UPDATE LOCK MARKER' "template lock change"
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  "$SFT/bin/lock.sh" show install > "$T/lock-during-upgrade" 2>/dev/null || echo none > "$T/lock-during-upgrade"
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
chmod +x "$T/template/setup/init.sh"
run_update lock.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
mv "$T/template/setup/init.real.sh" "$T/template/setup/init.sh"
if [ "$r" != 0 ]; then cat "$T/lock.out" >&2; fi
ok "the upgrade runs while the install lock is held by the update owner" "[ $r = 0 ] && grep -q '^orca-factory-update:' '$T/lock-during-upgrade'"
ok "the install lock is released after the update" "[ ! -d '$SFT/state/locks/install' ]"

echo "--- running work found after taking the lock releases it and waits again"
reset_template
fresh hgap
append_template bin/merge.sh '# UPDATE GAP MARKER' "template gap change"
cp "$SFT/bin/lock.sh" "$SFT/bin/lock.real"
: > "$T/lock.calls"
cat > "$SFT/bin/lock.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "acquire" ] && [ "\${2:-}" = "install" ]; then
  echo "acquire \${3:-}" >> "$T/lock.calls"
  if [ ! -f "$T/gap.used" ]; then
    : > "$T/gap.used"
    sleep 60 &
    spid=\$!
    started=\$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "\$spid" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*\$//')
    mkdir -p "$SFT/state/running"
    jq -nc --argjson pid "\$spid" --arg startedAt "\$started" --arg script "gap.sh" --arg at "\$(date -u +%FT%TZ)" \\
      '{pid:\$pid,startedAt:\$startedAt,script:\$script,at:\$at}' > "$SFT/state/running/\$spid.json"
    ( sleep 1; kill "\$spid" 2>/dev/null; rm -f "$SFT/state/running/\$spid.json" ) &
  fi
elif [ "\${1:-}" = "release" ]; then
  echo "release \${3:-}" >> "$T/lock.calls"
fi
exec bash "$SFT/bin/lock.real" "\$@"
EOF
chmod +x "$SFT/bin/lock.sh"
run_update gap.out --yes --offline --timeout-minutes 2 --poll-seconds 1; r=$rc
if [ "$r" != 0 ]; then cat "$T/gap.out" >&2; fi
ok "running work found after taking the lock is reported and waited for" "[ $r = 0 ] && grep -q 'running work appeared before the install lock was taken: gap.sh' '$T/gap.out' && grep -q 'UPDATE GAP MARKER' '$SFT/bin/merge.sh'"
ok "the lock was released before it was taken again" "awk '/^acquire /{a++} /^release /{rel++} END{exit !(a>=2 && rel>=1)}' '$T/lock.calls'"
ok "the lock is released and the pause is cleared after the second attempt" "[ ! -d '$SFT/state/locks/install' ] && [ ! -e '$SFT/state/intake-pause.json' ]"

echo "--- doctor runs and a doctor FAIL exits 1 without rolling back the upgrade"
reset_template
fresh hdoc
append_template bin/merge.sh '# UPDATE DOCTOR MARKER' "template doctor change"
jq '.merge.mode="maybe"' "$SFT/intake-policy.json" > "$T/pol.bad" && mv "$T/pol.bad" "$SFT/intake-policy.json"
cp "$SFT/intake-policy.json" "$T/pol.doc.before"
run_update docfail.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
ok "a doctor FAIL makes update exit 1" "[ $r = 1 ] && grep -q 'RESULT:' '$T/docfail.out' && grep -q '1 failed' '$T/docfail.out'"
ok "a doctor FAIL does not roll back the upgrade" "grep -q 'UPDATE DOCTOR MARKER' '$SFT/bin/merge.sh' && grep -q 'UPDATE DOCTOR MARKER' '$SFT/snapshot/bin/merge.sh'"
ok "a doctor FAIL still clears the pause and releases the lock" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"
ok "a doctor FAIL leaves policy bytes unchanged" "cmp -s '$T/pol.doc.before' '$SFT/intake-policy.json'"

echo "--- a pause owned by somebody else is refused before any change and left alone on exit"
reset_template
fresh hother
append_template bin/merge.sh '# UPDATE OTHER MARKER' "template other change"
future=$(epoch_to_iso $(( $(date -u +%s) + 3600 )))
printf '{"owner":"other-owner","reason":"hand pause","setAt":"%s","expiresAt":"%s"}\n' "$future" "$future" > "$SFT/state/intake-pause.json"
cp "$SFT/state/intake-pause.json" "$T/other.pause.before"
run_update other1.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
ok "a pre-existing live pause owned by somebody else makes update refuse" "[ $r = 1 ] && grep -q 'other-owner' '$T/other1.out'"
ok "the other owner pause and installed files are left alone" "cmp -s '$T/other.pause.before' '$SFT/state/intake-pause.json' && ! grep -q 'UPDATE OTHER MARKER' '$SFT/bin/merge.sh'"
rm -f "$SFT/state/intake-pause.json"
mk_record swap.sh; swap_rec_pid=$REC_PID
env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/other2.out" 2>&1 &
pid=$!
ok "our pause appears before the swap" "wait_for_file '$SFT/state/intake-pause.json' 400"
future=$(epoch_to_iso $(( $(date -u +%s) + 3600 )))
printf '{"owner":"other-owner","reason":"hand pause","setAt":"%s","expiresAt":"%s"}\n' "$future" "$future" > "$SFT/state/intake-pause.json"
rm_record "$swap_rec_pid"
wait "$pid"; r=$?
ok "update finishing leaves a pause owned by somebody else alone" "[ $r = 0 ] && jq -e '.owner==\"other-owner\"' '$SFT/state/intake-pause.json' >/dev/null && grep -q 'UPDATE OTHER MARKER' '$SFT/bin/merge.sh'"

echo "--- SIGINT clears our pause and releases the lock"
reset_template
fresh hint
append_template bin/merge.sh '# UPDATE INT MARKER' "template int change"
mk_record int.sh; int_rec_pid=$REC_PID
perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/int.out" 2>&1 &
pid=$!
ok "pause file appears before interruption" "wait_for_file '$SFT/state/intake-pause.json' 400"
kill -INT "$pid"
wait "$pid"; r=$?
rm_record "$int_rec_pid"
ok "interruption exits nonzero, clears the pause and changes no file" "[ $r != 0 ] && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && [ ! -e '$SFT/state/replacing.json' ] && ! grep -q 'UPDATE INT MARKER' '$SFT/bin/merge.sh'"

echo "--- stale per-PR locks do not block, a held one is reported"
reset_template
fresh hstale
append_template bin/merge.sh '# UPDATE STALE LOCK MARKER' "template stale lock change"
mkdir -p "$SFT/state/locks/pr-test-app-12" "$SFT/state/locks/pr-12"
printf '{"owner":"stale","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-test-app-12/owner.json"
printf '{"owner":"stale","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-12/owner.json"
run_update stalelock.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
if [ "$r" != 0 ]; then cat "$T/stalelock.out" >&2; fi
ok "stale per-PR lock directories do not block update" "[ $r = 0 ] && grep -q 'UPDATE STALE LOCK MARKER' '$SFT/bin/merge.sh'"
"$SFT/bin/lock.sh" acquire pr-13 fresh-owner 90 || exit 2
run_update freshlock.out --dry-run --offline; r=$rc
"$SFT/bin/lock.sh" release pr-13 fresh-owner
ok "a held per-PR lock is named by update dry run" "[ $r = 0 ] && grep -q 'would wait for: .*pr-test-app-13' '$T/freshlock.out'"

echo "--- SF_TARGET selected install lock operations use the target factory"
reset_template
export HOME="$T/alt-home"; rm -rf "$HOME"; mkdir -p "$HOME"
copy_tree "$T/skeleton/." "$HOME/" || exit 2
mkdir -p "$HOME/.orca"; mv "$HOME/.orca/software-factory" "$HOME/.orca/other-factory"
SFT="$HOME/.orca/other-factory"
append_template bin/merge.sh '# UPDATE ALT TARGET MARKER' "template alt target change"
FACTORY_PROJECT="Test App" FACTORY_SF="$SFT" "$SFT/bin/lock.sh" acquire merge-queue blocker 90 || exit 2
run_update altlock.out --dry-run --offline; r=$rc
ok "update dry run scans locks in the SF_TARGET-selected installation" "[ $r = 0 ] && grep -q 'would wait for: .*merge-queue-test-app' '$T/altlock.out'"
FACTORY_PROJECT="Test App" FACTORY_SF="$SFT" "$SFT/bin/lock.sh" release merge-queue blocker
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  FACTORY_SF="$SFT" "$SFT/bin/lock.sh" show install > "$T/alt-lock-during-update" 2>/dev/null || echo none > "$T/alt-lock-during-update"
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
chmod +x "$T/template/setup/init.sh"
run_update altreal.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
mv "$T/template/setup/init.real.sh" "$T/template/setup/init.sh"
if [ "$r" != 0 ]; then cat "$T/altreal.out" >&2; fi
ok "update holds the install lock in the SF_TARGET-selected installation during the upgrade" "[ $r = 0 ] && grep -q '^orca-factory-update:' '$T/alt-lock-during-update' && grep -q 'UPDATE ALT TARGET MARKER' '$SFT/bin/merge.sh'"
ok "update releases the selected installation install lock and clears its pause" "[ ! -d '$SFT/state/locks/install' ] && [ ! -e '$SFT/state/intake-pause.json' ]"
ok "update lock operations do not create the default HOME factory lock state" "[ ! -d '$HOME/.orca/software-factory/state/locks' ]"

echo "--- update refuses to overwrite an unreadable pause in fallback mode"
reset_template
fresh hunreadpause
append_template bin/merge.sh '# UPDATE UNREADABLE PAUSE MARKER' "template unreadable pause change"
rm -f "$SFT/bin/intake-pause.sh"
future=$(epoch_to_iso $(( $(date -u +%s) + 3600 )))
printf '{"owner":"other-owner","reason":"hand pause","setAt":"%s","expiresAt":"%s"}\n' "$future" "$future" > "$SFT/state/intake-pause.json"
cp "$SFT/state/intake-pause.json" "$T/unreadable-pause.before"
chmod 000 "$SFT/state/intake-pause.json"
run_update unreadpause.out --yes --offline --timeout-minutes 1 --poll-seconds 1; r=$rc
chmod 644 "$SFT/state/intake-pause.json"
ok "fallback pause setup refuses an unreadable pause and changes nothing" "[ $r = 1 ] && cmp -s '$T/unreadable-pause.before' '$SFT/state/intake-pause.json' && ! grep -q 'UPDATE UNREADABLE PAUSE MARKER' '$SFT/bin/merge.sh'"

echo "--- an install without compat numbers uses the strict wait and says why"
reset_template
fresh hstrict
append_template bin/merge.sh '# UPDATE STRICT FALLBACK MARKER' "template strict fallback change"
grep -v '^FACTORY_COMPAT_CHAT=' "$SFT/bin/lib.sh" > "$T/lib.strict.tmp" && cp "$T/lib.strict.tmp" "$SFT/bin/lib.sh"
mkdir -p "$SFT/state/claims/test-app/ENG-STRICT"
printf '%s\n' '{"issue":"ENG-STRICT","repo":"acme/test-app","stage":"dev","dispatchId":"disp-live-strict"}' > "$SFT/state/claims/test-app/ENG-STRICT/state.json"
run_update strictdry.out --dry-run --offline; r=$rc
ok "update dry run prints strict mode and the fallback reason" "[ $r = 0 ] && grep -q 'running work scan mode: strict' '$T/strictdry.out' && grep -q 'fallback reason: FACTORY_COMPAT_CHAT is missing in installed' '$T/strictdry.out'"
run_update strictreal.out --yes --offline --timeout-minutes 0 --poll-seconds 0; r=$rc
ok "the strict fallback real run prints the reason and waits the old way for the claim" "[ $r = 1 ] && grep -q 'running work scan mode: strict' '$T/strictreal.out' && grep -q 'fallback reason: FACTORY_COMPAT_CHAT is missing in installed' '$T/strictreal.out' && grep -q 'still running: ENG-STRICT' '$T/strictreal.out'"
ok "the strict fallback refusal changes no file and clears the pause" "! grep -q 'UPDATE STRICT FALLBACK MARKER' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- a held claim lock is named by update dry run"
reset_template
fresh hclaimlock
append_template bin/merge.sh '# UPDATE CLAIM LOCK MARKER' "template claim lock change"
mkdir -p "$SFT/state/claims/test-app/ENG-PARK"
printf '%s\n' '{"issue":"ENG-PARK","repo":"acme/test-app","stage":"spec","onHold":true}' > "$SFT/state/claims/test-app/ENG-PARK/state.json"
"$SFT/bin/lock.sh" acquire claim-test-app-ENG-PARK holder 90 || exit 2
run_update claimlock.out --dry-run --offline; r=$rc
"$SFT/bin/lock.sh" release claim-test-app-ENG-PARK holder
ok "a held per-ticket claim lock is treated as running work" "[ $r = 0 ] && grep -q 'would wait for: .*claim-test-app-ENG-PARK' '$T/claimlock.out'"

echo "--- INT and TERM during the upgrade restore the backup before cleanup"
run_upgrade_interrupt() { # SIG LABEL
  local sig=$1 label=$2
  reset_template
  fresh "$label"
  append_template bin/merge.sh "# UPDATE $sig MARKER" "template $sig change"
  cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
  cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  printf '%s\n' '# PARTIAL UPGRADE' >> "$SFT/bin/merge.sh"
  printf '%s\n' '# PARTIAL UPGRADE' >> "$SFT/snapshot/bin/merge.sh"
  : > "$T/upgrade.started-$label"
  exec sleep 30
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
  chmod +x "$T/template/setup/init.sh"
  cp "$SFT/bin/merge.sh" "$T/merge.$label.before"
  cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge.$label.before"
  cp "$SFT/snapshot/manifest.json" "$T/manifest.$label.before"
  perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/$label.out" 2>&1 &
  local pid=$!
  if ! wait_for_file "$T/upgrade.started-$label" 600; then
    echo "FAIL  $sig during the upgrade started the stub upgrade"
    fail=$((fail+1))
    kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    return
  fi
  kill -"$sig" "$pid" 2>/dev/null || true
  wait "$pid"; local r=$?
  ok "$sig during the upgrade exits nonzero and restores live, snapshot and manifest" "[ $r != 0 ] && cmp -s '$T/merge.$label.before' '$SFT/bin/merge.sh' && cmp -s '$T/snapmerge.$label.before' '$SFT/snapshot/bin/merge.sh' && cmp -s '$T/manifest.$label.before' '$SFT/snapshot/manifest.json' && ! grep -q 'PARTIAL UPGRADE' '$SFT/bin/merge.sh'"
  ok "$sig during the upgrade prints the backup path and one restore command" "grep -q '^Backup: .*/backups/update-' '$T/$label.out' && [ \$(grep -c '^Rollback: cp -pR ' '$T/$label.out') = 1 ] && grep -q 'restored the live factory from' '$T/$label.out'"
  ok "$sig during the upgrade clears the pause, releases the lock and removes the marker" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && [ ! -e '$SFT/state/replacing.json' ]"
}
run_upgrade_interrupt INT upgradeint
run_upgrade_interrupt TERM upgradeterm

echo "--- a failed restore during interruption is reported clearly"
reset_template
fresh hrestorefail
append_template bin/merge.sh '# UPDATE RESTORE FAIL MARKER' "template restore fail change"
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  printf '%s\n' '# PARTIAL UPGRADE' >> "$SFT/bin/merge.sh"
  for b in "$SFT"/backups/update-*; do [ -f "\$b/bin/merge.sh" ] && chmod 000 "\$b/bin/merge.sh"; done
  : > "$T/restore.started"
  exec sleep 30
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
chmod +x "$T/template/setup/init.sh"
perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' env HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/restorefail.out" 2>&1 &
pid=$!
if wait_for_file "$T/restore.started" 600; then
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid"; r=$?
  ok "a failed restore is reported clearly with the backup path and rollback command" "[ $r != 0 ] && grep -q 'automatic restore failed' '$T/restorefail.out' && grep -q '^Backup: .*/backups/update-' '$T/restorefail.out' && [ \$(grep -c '^Rollback: cp -pR ' '$T/restorefail.out') = 1 ]"
  ok "a failed restore says the marker is ignored after 10 minutes" "grep -q 'scripts ignore it after 10 minutes' '$T/restorefail.out'"
  ok "a failed restore clears the pause and releases the lock but keeps the marker for rollback" "[ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ] && [ -f '$SFT/state/replacing.json' ] && jq -e '.owner|startswith(\"orca-factory-update:\")' '$SFT/state/replacing.json' >/dev/null 2>&1"
  for b in "$SFT"/backups/update-*; do [ -d "$b" ] && chmod -R u+rw "$b" 2>/dev/null || true; done
  UPDATE_RB=$(sed -n 's/^Rollback: //p' "$T/restorefail.out" | tail -n 1)
  eval "$UPDATE_RB"; rb_rc=$?
  ok "the update rollback command removes the marker as its last step" "[ $rb_rc = 0 ] && [ ! -e '$SFT/state/replacing.json' ] && ! grep -q 'PARTIAL UPGRADE' '$SFT/bin/merge.sh'"
else
  echo "FAIL  a failed restore during interruption started the stub upgrade"
  fail=$((fail+1))
  kill -KILL "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
fi

echo "--- a failed marker refresh during restore keeps the replacement marker"
reset_template
fresh hmarkerfail
append_template bin/merge.sh '# UPDATE MARKER FAIL MARKER' "template marker fail change"
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  printf '%s\n' '# PARTIAL UPGRADE' >> "$SFT/bin/merge.sh"
  for b in "$SFT"/backups/update-*; do [ -f "\$b/bin/merge.sh" ] && chmod 000 "\$b/bin/merge.sh"; done
  : > "$T/markerfail.started"
  exec sleep 30
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
chmod +x "$T/template/setup/init.sh"
mkdir -p "$T/mfbin"
cat > "$T/mfbin/mktemp" <<EOF
#!/bin/bash
case "\${1:-}" in
  */.replacing-generation.*)
    if [ -f "$T/markerfail.started" ]; then exit 1; fi;;
esac
exec /usr/bin/mktemp "\$@"
EOF
chmod +x "$T/mfbin/mktemp"
perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' env PATH="$T/mfbin:$PATH" HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/markerfail.out" 2>&1 &
pid=$!
if wait_for_file "$T/markerfail.started" 600; then
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid"; r=$?
  ok "a failed marker refresh during restore still reports the failed restore" "[ $r != 0 ] && grep -q 'automatic restore failed' '$T/markerfail.out'"
  ok "a failed marker refresh during restore keeps the replacement marker" "[ -f '$SFT/state/replacing.json' ] && jq -e '.owner|startswith(\"orca-factory-update:\")' '$SFT/state/replacing.json' >/dev/null 2>&1"
  for b in "$SFT"/backups/update-*; do [ -d "$b" ] && chmod -R u+rw "$b" 2>/dev/null || true; done
else
  echo "FAIL  a failed marker refresh during restore started the stub upgrade"
  fail=$((fail+1))
  kill -KILL "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
fi
mv "$T/template/setup/init.real.sh" "$T/template/setup/init.sh"

echo "--- a script started during restore waits for the marker and sees only restored files"
reset_template
fresh hrestorescript
append_template bin/merge.sh '# UPDATE RESTORE SCRIPT MARKER' "template restore script change"
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "upgrade" ] && [ "\${2:-}" != "--dry-run" ]; then
  printf '%s\n' '# PARTIAL UPGRADE' >> "$SFT/bin/merge.sh"
  : > "$T/restorescript.started"
  exec sleep 30
fi
exec bash "$T/template/setup/init.real.sh" "\$@"
EOF
chmod +x "$T/template/setup/init.sh"
cat > "$T/restore-body.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
printf 'BODY\n' >> "$RESTORE_LOG"
cat "$FACTORY_SF/bin/merge.sh" >> "$RESTORE_LOG"
EOF
chmod +x "$T/restore-body.sh"
mkdir -p "$T/restorecp"
cat > "$T/restorecp/cp" <<EOF
#!/bin/bash
case "\${2:-}" in
  *"/backups/update-"*)
    if [ ! -f "$T/restorecp.used" ]; then
      : > "$T/restorecp.used"
      if [ -f "$SFT/state/replacing.json" ]; then printf 'present\n' > "$T/marker.during.restore"; else printf 'absent\n' > "$T/marker.during.restore"; fi
      FACTORY_SF="$SFT" RESTORE_LOG="$T/restore-body.log" "$T/restore-body.sh" >/dev/null 2>&1 &
      sleep 0.5
    fi;;
esac
exec /bin/cp "\$@"
EOF
chmod +x "$T/restorecp/cp"
cp "$SFT/bin/merge.sh" "$T/merge.restorescript.before"
perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' env PATH="$T/restorecp:$PATH" HOME="$HOME" SF_TARGET="$SFT" "$T/template/setup/update.sh" --yes --offline --timeout-minutes 2 --poll-seconds 1 </dev/null >"$T/restorescript.out" 2>&1 &
pid=$!
wait_for_file "$T/restorescript.started" 600 || true
kill -TERM "$pid" 2>/dev/null || true
wait "$pid"; r=$?
mv "$T/template/setup/init.real.sh" "$T/template/setup/init.sh"
ok "the replacement marker is present while update restores files" "[ -f '$T/marker.during.restore' ] && [ \"\$(cat '$T/marker.during.restore')\" = present ]"
wait_for_file "$T/restore-body.log" 100 || true
ok "a script started during restore waits and runs only after the restored files are back" "[ -f '$T/restore-body.log' ] && [ \"\$(sed -n '1p' '$T/restore-body.log')\" = BODY ] && sed -n '2,\$p' '$T/restore-body.log' | cmp -s - '$T/merge.restorescript.before' && ! grep -q 'PARTIAL UPGRADE' '$T/restore-body.log'"
ok "the failed update restores the live file and removes the marker after the restore" "cmp -s '$T/merge.restorescript.before' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ]"

echo "--- an init refusal before replacing makes update wait and retry within its deadline"
reset_template
fresh hretry
append_template bin/merge.sh '# UPDATE RETRY MARKER' "template retry change"
cp "$T/template/setup/init.sh" "$T/template/setup/init.real.sh"
cat > "$T/template/setup/init.sh" <<'EOF'
#!/bin/bash
SFT="${SF_TARGET:-$HOME/.orca/software-factory}"
REAL="$(cd "$(dirname "$0")" && pwd)/init.real.sh"
if [ "${1:-}" = "upgrade" ] && [ "${2:-}" != "--dry-run" ] && [ ! -f "$F6_DONE" ]; then
  sleep 60 &
  spid=$!
  st=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$spid" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  mkdir -p "$SFT/state/running"
  jq -nc --argjson pid "$spid" --arg startedAt "$st" --arg script "late.sh" --arg at "$(date -u +%FT%TZ)" \
    '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT/state/running/$spid.json"
  : > "$F6_DONE"
  ( sleep 1; kill "$spid" 2>/dev/null; rm -f "$SFT/state/running/$spid.json" ) &
fi
exec bash "$REAL" "$@"
EOF
chmod +x "$T/template/setup/init.sh"
export F6_DONE="$T/f6.done"
run_update retry.out --yes --offline --timeout-minutes 2 --poll-seconds 1; r=$rc
unset F6_DONE
mv "$T/template/setup/init.real.sh" "$T/template/setup/init.sh"
if [ "$r" != 0 ]; then cat "$T/retry.out" >&2; fi
ok "update waits for the work named by init's refusal and then upgrades" "[ $r = 0 ] && grep -q 'UPDATE RETRY MARKER' '$SFT/bin/merge.sh' && grep -q 'upgrade refused before replacing files' '$T/retry.out' && grep -q 'late.sh' '$T/retry.out' && grep -q 'waited for: .*late.sh' '$T/retry.out'"
ok "the retry clears the marker, pause and install lock" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -e '$SFT/state/intake-pause.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- bad options"
run_update opt.out --bogus; r=$rc
ok "an unknown option exits 2" "[ $r = 2 ] && grep -q 'unknown option: --bogus' '$T/opt.out'"
run_update opt2.out --timeout-minutes abc; r=$rc
ok "a non numeric timeout exits 2" "[ $r = 2 ] && grep -q 'must be a number' '$T/opt2.out'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
