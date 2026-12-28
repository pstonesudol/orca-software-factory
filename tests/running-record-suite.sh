#!/bin/bash
# tests/running-record-suite.sh [REPO_DIR]
# Stub test suite for the DEV-773 running script records, replacement marker and
# setup/lib-running.sh scripts mode. Uses fake HOME folders and local processes only.
# Never touches your real ~/.orca, the network or your real factory.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-running-record-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/checkout" "$T/stub"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"
chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:$PATH"
REAL_DATE=$(command -v date)
REAL_JQ=$(command -v jq)
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

proc_start() { LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
write_record() { # SFT PID STARTED SCRIPT
  jq -nc --argjson pid "$2" --arg startedAt "$3" --arg script "$4" --arg at "$(date -u +%FT%TZ)" \
    '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$1/state/running/$2.json"
}
write_marker() { # SFT [SET_AT]
  jq -nc --argjson owner "$$" --arg setAt "${2:-$(date -u +%FT%TZ)}" --arg target "$1" \
    '{owner:$owner,setAt:$setAt,target:$target}' > "$1/state/replacing.json"
}
setup_target() { # DIR
  local dir=$1
  rm -rf "$dir"
  mkdir -p "$dir/bin" "$dir/state/running" "$dir/state/locks" "$dir/state/claims/test-app" "$dir/tmp"
  for f in lib.sh lock.sh projects.sh checks.sh forge.sh forge-github.sh forge-gitlab.sh; do
    cp "$D/bin/$f" "$dir/bin/$f" || exit 2
  done
  chmod +x "$dir/bin/lock.sh"
  cat > "$dir/intake-policy.json" <<'JSON'
{"enabled":false,"linear":{"projects":["Test App"],"teams":["ENG"]},"repositories":{"Test App":{"github":"acme/test-app","slug":"test-app","baseBranch":"main","path":"/tmp","team":"ENG"}},"merge":{}}
JSON
}
scan() { # TARGET [TEMPLATE_ROOT]
  local out
  SCAN_MODE=""; SCAN_REASON=""; SCAN_RUNNING=""; SCAN_WORKERS=""; SCAN_PARKED=""
  out=$(bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s|%s|%s|%s|%s" "$RUNNING_MODE" "$RUNNING_FALLBACK_REASON" "$RUNNING_NAMES" "$WORKER_NAMES" "$PARKED_NAMES"' _ "$D" "$1" "${2-}") || return 1
  SCAN_MODE=${out%%|*}; out=${out#*|}
  SCAN_REASON=${out%%|*}; out=${out#*|}
  SCAN_RUNNING=${out%%|*}; out=${out#*|}
  SCAN_WORKERS=${out%%|*}; out=${out#*|}
  SCAN_PARKED=$out
}
wait_for_file() { # FILE TRIES
  local i=0
  while [ ! -f "$1" ] && [ "$i" -lt "$2" ]; do sleep 0.05; i=$((i+1)); done
  [ -f "$1" ]
}
wait_no_running_files() { # SFT TRIES
  local i=0 n
  while [ "$i" -lt "$2" ]; do
    n=$(find "$1/state/running" -maxdepth 1 -type f -name '*.json' 2>/dev/null | wc -l | tr -d ' ')
    [ "$n" = 0 ] && return 0
    sleep 0.05; i=$((i+1))
  done
  [ "$n" = 0 ]
}

cat > "$T/hold-script.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
: > "$STARTED_MARK"
sleep "${HOLD_SECONDS:-1}"
EOF
cat > "$T/body-script.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
printf 'body\n' >> "$BODY_LOG"
EOF
chmod +x "$T/hold-script.sh" "$T/body-script.sh"

SFT="$T/target"
setup_target "$SFT"

echo "--- a running script records pid, process start time and script name, then removes it on normal exit"
rm -f "$SFT/state/running"/*.json "$T/start1"
FACTORY_SF="$SFT" STARTED_MARK="$T/start1" HOLD_SECONDS=2 "$T/hold-script.sh" &
hpid=$!
wait_for_file "$T/start1" 100
rec="$SFT/state/running/$hpid.json"
ok "a record file appears for the running script" "[ -f '$rec' ]"
ok "the record holds the pid, process start time, script name and a timestamp" "jq -e --argjson pid '$hpid' --arg started \"\$(LC_ALL=C TZ=UTC0 ps -o lstart= -p '$hpid' | sed 's/^[[:space:]]*//; s/[[:space:]]*\$//')\" '.pid==\$pid and .startedAt==\$started and .script==\"hold-script.sh\" and (.at|type)==\"string\" and (.at|length)>0' '$rec' >/dev/null 2>&1"
wait "$hpid"; rc=$?
ok "the script exits cleanly" "[ $rc = 0 ]"
ok "the record is gone after a normal exit" "[ ! -e '$rec' ]"

echo "--- readonly, bash -c source and explicit opt out write no record"
for mode in readonly none shell; do
  rm -f "$SFT/state/running"/*.json "$T/mark-$mode"
  case "$mode" in
    readonly)
      FACTORY_READONLY=1 FACTORY_SF="$SFT" STARTED_MARK="$T/mark-$mode" HOLD_SECONDS=1 "$T/hold-script.sh" >/dev/null 2>&1 &
      pid=$!;;
    none)
      FACTORY_RUNNING_RECORD=none FACTORY_SF="$SFT" STARTED_MARK="$T/mark-$mode" HOLD_SECONDS=1 "$T/hold-script.sh" >/dev/null 2>&1 &
      pid=$!;;
    shell)
      FACTORY_SF="$SFT" STARTED_MARK="$T/mark-$mode" bash -c '. "$FACTORY_SF/bin/lib.sh"; : > "$STARTED_MARK"; sleep 1' >/dev/null 2>&1 &
      pid=$!;;
  esac
  wait_for_file "$T/mark-$mode" 100
  n=$(find "$SFT/state/running" -maxdepth 1 -type f -name '*.json' 2>/dev/null | wc -l | tr -d ' ')
  ok "$mode writes no running record" "[ '$n' = 0 ]"
  wait "$pid" 2>/dev/null || true
done

echo "--- live, dead, reused and unreadable records"
rm -f "$SFT/state/running"/*.json
sleep 30 & sp=$!
sstart=$(proc_start "$sp")
write_record "$SFT" "$sp" "$sstart" "score-pr.sh"
scan "$SFT" "$D"; rc=$?
ok "compat numbers match so the scan uses scripts mode" "[ $rc = 0 ] && [ '$SCAN_MODE' = scripts ] && [ -z '$SCAN_REASON' ]"
ok "a live detached scorer record blocks the scan and is named by script" "[ '$SCAN_RUNNING' = score-pr.sh ]"
ok "a live record is not pruned" "[ -f '$SFT/state/running/$sp.json' ]"
kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null || true
rm -f "$SFT/state/running/$sp.json"

sleep 0.05 & dp=$!; wait "$dp" 2>/dev/null || true
write_record "$SFT" "$dp" "Thu Jan  1 00:00:00 1970" "dead.sh"
scan "$SFT" "$D"
ok "a dead pid does not block and its record is pruned" "[ -z '$SCAN_RUNNING' ] && [ ! -e '$SFT/state/running/$dp.json' ]"

sleep 30 & rp=$!
write_record "$SFT" "$rp" "Thu Jan  1 00:00:00 1970" "reused.sh"
scan "$SFT" "$D"
ok "a reused pid with a different start time does not block and its record is pruned" "[ -z '$SCAN_RUNNING' ] && [ ! -e '$SFT/state/running/$rp.json' ]"
kill "$rp" 2>/dev/null; wait "$rp" 2>/dev/null || true

printf '{broken\n' > "$SFT/state/running/bad.json"
scan "$SFT" "$D"
ok "a malformed record blocks and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running/bad.json'"
ok "a malformed record is never removed by the scan" "[ -f '$SFT/state/running/bad.json' ]"
rm -f "$SFT/state/running/bad.json"
if [ "$(id -u)" != 0 ]; then
  printf '%s\n' '{"pid":1,"startedAt":"x","script":"x","at":"x"}' > "$SFT/state/running/unreadable.json"
  chmod 000 "$SFT/state/running/unreadable.json"
  scan "$SFT" "$D"
  ok "an unreadable record blocks and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running/unreadable.json'"
  chmod 600 "$SFT/state/running/unreadable.json"; rm -f "$SFT/state/running/unreadable.json"
fi

echo "--- active claims in every stage are reported as workers, not waited for"
for st in triage architect spec dev qa review fix; do
  mkdir -p "$SFT/state/claims/test-app/ENG-$st"
  printf '{"issue":"ENG-%s","repo":"acme/test-app","stage":"%s","dispatchId":"disp-live-%s"}\n' "$st" "$st" "$st" > "$SFT/state/claims/test-app/ENG-$st/state.json"
  scan "$SFT" "$D"
  ok "stage $st with a live worker does not block and is reported in WORKER_NAMES" "[ -z '$SCAN_RUNNING' ] && printf '%s\n' '$SCAN_WORKERS' | tr ' ' '\n' | grep -qx 'ENG-$st'"
  rm -rf "$SFT/state/claims/test-app/ENG-$st"
done
mkdir -p "$SFT/state/claims/test-app/ENG-parked"
printf '%s\n' '{"issue":"ENG-parked","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-parked"}' > "$SFT/state/claims/test-app/ENG-parked/state.json"
scan "$SFT" "$D"
ok "a parked claim is reported in PARKED_NAMES and not waited for" "[ -z '$SCAN_RUNNING' ] && printf '%s\n' '$SCAN_PARKED' | tr ' ' '\n' | grep -qx 'ENG-parked'"
rm -rf "$SFT/state/claims/test-app/ENG-parked"

echo "--- scripts mode still blocks on every lock"
for lock in merge-queue merge-queue-test-app pr-12 e2e settings claim-test-app-ENG-1 start-test-app-ENG-1 capacity; do
  mkdir -p "$SFT/state/locks/$lock"
  printf '{"owner":"holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/$lock/owner.json"
  scan "$SFT" "$D"
  ok "a held $lock lock blocks the scripts scan and is named" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx '$lock'"
  rm -rf "$SFT/state/locks/$lock"
done

echo "--- process start time is read with fixed LC_ALL=C and TZ=UTC0 on both sides"
rm -f "$SFT/state/running"/*.json "$T/start-tz"
TZ=America/New_York LC_ALL=en_US.UTF-8 FACTORY_SF="$SFT" STARTED_MARK="$T/start-tz" HOLD_SECONDS=30 "$T/hold-script.sh" >/dev/null 2>&1 &
tz_pid=$!
wait_for_file "$T/start-tz" 100
tz_rec=""
if [ -f "$SFT/state/running/$tz_pid.json" ]; then tz_rec="$SFT/state/running/$tz_pid.json"; fi
tz_names=$(env TZ=Asia/Tokyo LC_ALL=C bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a record written under one TZ and locale is still read live by a scan under another" "printf '%s\n' '$tz_names' | tr ' ' '\n' | grep -qx 'hold-script.sh'"
ok "the live record written under a different TZ and locale is not pruned" "[ -n '$tz_rec' ] && [ -f '$tz_rec' ]"
kill "$tz_pid" 2>/dev/null; wait "$tz_pid" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json

echo "--- an empty or failed ps is not proof of death when kill -0 still finds the pid"
rm -f "$SFT/state/running"/*.json
sleep 30 & pspid=$!
pstart=$(proc_start "$pspid")
write_record "$SFT" "$pspid" "$pstart" "ps-fail.sh"
mkdir -p "$T/psfailbin" "$T/psemptybin"
printf '#!/bin/bash\nexit 1\n' > "$T/psfailbin/ps"
printf '#!/bin/bash\nexit 0\n' > "$T/psemptybin/ps"
chmod +x "$T/psfailbin/ps" "$T/psemptybin/ps"
for psmode in fail empty; do
  names=$(PATH="$T/ps${psmode}bin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
  ok "a $psmode ps blocks the scan and names the record path while kill -0 finds the pid" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qxF '$SFT/state/running/$pspid.json'"
  ok "a $psmode ps does not prune that record" "[ -f '$SFT/state/running/$pspid.json' ]"
done
kill "$pspid" 2>/dev/null; wait "$pspid" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json

echo "--- marker order A: marker set first, script waits, restarts and runs its body once"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/body-a.log"
write_marker "$SFT"
( sleep 0.8; rm -f "$SFT/state/replacing.json" ) &
remover=$!
FACTORY_SF="$SFT" BODY_LOG="$T/body-a.log" "$T/body-script.sh" >/dev/null 2>&1 &
spid=$!
sleep 0.4
ok "the script is still alive while waiting for the marker" "kill -0 '$spid' 2>/dev/null"
ok "the waiting script removed its record" "wait_no_running_files '$SFT' 20"
ok "the script body has not run while the marker is set" "[ ! -s '$T/body-a.log' ]"
wait "$spid"; rc=$?
wait "$remover" 2>/dev/null || true
ok "the script restarts after the marker clears and exits 0" "[ $rc = 0 ]"
ok "the script body ran exactly once" "[ \"\$(wc -l < '$T/body-a.log' | tr -d ' ')\" = 1 ]"
ok "no record is left after the restarted script finishes" "wait_no_running_files '$SFT' 20"

echo "--- the marker is still checked when no running record could be written"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/body-norec.log"
chmod 555 "$SFT/state/running"
write_marker "$SFT"
( sleep 0.8; rm -f "$SFT/state/replacing.json" ) &
remover2=$!
FACTORY_SF="$SFT" BODY_LOG="$T/body-norec.log" "$T/body-script.sh" >/dev/null 2>&1 &
norec_pid=$!
sleep 0.4
ok "a script with no record file is still alive while the marker is set" "kill -0 '$norec_pid' 2>/dev/null"
ok "a script with no record file runs no body while the marker is set" "[ ! -s '$T/body-norec.log' ]"
ok "no running record file was created in the unwritable folder" "[ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
wait "$norec_pid"; norec_rc=$?
wait "$remover2" 2>/dev/null || true
chmod 755 "$SFT/state/running"
ok "the script without a record restarts after the marker clears and runs its body once" "[ $norec_rc = 0 ] && [ \"\$(wc -l < '$T/body-norec.log' | tr -d ' ')\" = 1 ]"
rm -f "$SFT/state/replacing.json" "$SFT/state/running"/*.json

echo "--- marker order A timeout exits 75 without running the body"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/body-timeout.log"
mkdir -p "$T/timeoutbin"
printf '%s\n' "$(date -u +%s)" > "$T/clock"
cat > "$T/timeoutbin/date" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-u" ] && [ "\${2:-}" = "+%s" ]; then cat "$T/clock"; exit 0; fi
exec "$REAL_DATE" "\$@"
EOF
cat > "$T/timeoutbin/sleep" <<EOF
#!/bin/bash
n=\$(cat "$T/clock"); echo \$((n + 61)) > "$T/clock"; exit 0
EOF
chmod +x "$T/timeoutbin/date" "$T/timeoutbin/sleep"
write_marker "$SFT"
PATH="$T/timeoutbin:$PATH" FACTORY_SF="$SFT" BODY_LOG="$T/body-timeout.log" "$T/body-script.sh" > "$T/timeout.out" 2>&1; rc=$?
ok "a marker that does not clear exits 75" "[ $rc = 75 ]"
ok "the exit 75 message says files are being replaced and retry after the install" "grep -q 'files at .* are being replaced' '$T/timeout.out' && grep -q 'retry after the install finishes' '$T/timeout.out'"
ok "the timed out script never ran its body" "[ ! -s '$T/body-timeout.log' ]"
ok "the timed out script removed its record" "wait_no_running_files '$SFT' 20"

echo "--- a flapping marker ends in exit 75 after the restart cap, not a loop"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/body-flap.log" "$T/flap.count"
mkdir -p "$T/flapbin"
cat > "$T/flapbin/jq" <<EOF
#!/bin/bash
last=""
for a in "\$@"; do last="\$a"; done
case "\$last" in
  */state/replacing.json)
    n=0; [ -f "$T/flap.count" ] && n=\$(cat "$T/flap.count")
    n=\$((n + 1)); printf '%s\n' "\$n" > "$T/flap.count"
    if [ \$((n % 2)) -eq 1 ]; then exec "$REAL_JQ" "\$@"; fi
    printf '\n'; exit 0;;
esac
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/flapbin/jq"
write_marker "$SFT"
PATH="$T/flapbin:$PATH" FACTORY_SF="$SFT" BODY_LOG="$T/body-flap.log" "$T/body-script.sh" > "$T/flap.out" 2>&1; rc=$?
ok "a flapping marker ends in exit 75" "[ $rc = 75 ]"
ok "the restart cap message names the restarts and the install" "grep -q 'still being replaced after two restarts' '$T/flap.out' && grep -q 'retry after the install finishes' '$T/flap.out'"
ok "the flapping marker never ran the script body" "[ ! -s '$T/body-flap.log' ]"
ok "the flapping marker read exactly five marker states (live, clear, live, clear, live)" "[ \"\$(cat '$T/flap.count')\" = 5 ]"
ok "the flapping script removed its record" "wait_no_running_files '$SFT' 20"

echo "--- a replacement marker older than 10 minutes is ignored"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/body-old.log"
write_marker "$SFT" "$(utc_ago 11 M)"
FACTORY_SF="$SFT" BODY_LOG="$T/body-old.log" "$T/body-script.sh" > "$T/old.out" 2>&1; rc=$?
ok "an old marker does not wait, fail or block the script body" "[ $rc = 0 ] && [ \"\$(wc -l < '$T/body-old.log' | tr -d ' ')\" = 1 ]"
rm -f "$SFT/state/replacing.json"

echo "--- lock.sh show and show-dir answer during replacement without a record; acquire is still stopped"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json"
rm -rf "$SFT/state/locks/install" "$SFT/state/locks/pr-77"
write_marker "$SFT"
mkdir -p "$SFT/state/locks/install"
printf '{"owner":"install-owner","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/install/owner.json"
out=$(env -u FACTORY_READONLY FACTORY_SF="$SFT" "$SFT/bin/lock.sh" show install 2>/dev/null); rc=$?
ok "show answers during replacement with the owner and exit 0" "[ $rc = 0 ] && [ '$out' = install-owner ]"
ok "show leaves no running record" "wait_no_running_files '$SFT' 20"
out=$(env -u FACTORY_READONLY FACTORY_SF="$SFT" "$SFT/bin/lock.sh" show-dir install 2>/dev/null); rc=$?
ok "show-dir answers during replacement with the owner and exit 0" "[ $rc = 0 ] && [ '$out' = install-owner ]"
ok "show-dir leaves no running record" "wait_no_running_files '$SFT' 20"
out=$(env -u FACTORY_READONLY FACTORY_SF="$SFT" "$SFT/bin/lock.sh" show-dir pr-77 2>/dev/null); rc=$?
ok "show-dir reports a missing lock with exit 1 during replacement" "[ $rc = 1 ] && [ -z '$out' ]"
out=$(env -u FACTORY_READONLY FACTORY_SF="$SFT" "$SFT/bin/lock.sh" show ./pr-77 2>/dev/null); rc=$?
ok "show reports a missing lock with exit 1 during replacement" "[ $rc = 1 ] && [ -z '$out' ]"
ok "the read-only queries leave no running record" "wait_no_running_files '$SFT' 20"
env FACTORY_RESTART_COUNT=2 FACTORY_SF="$SFT" "$SFT/bin/lock.sh" acquire pr-77 taker 90 >"$T/lock-acquire.out" 2>&1; rc=$?
ok "acquire is still stopped by the replacement marker" "[ $rc = 75 ] && [ ! -d '$SFT/state/locks/pr-77' ] && grep -q 'still being replaced after two restarts' '$T/lock-acquire.out'"
ok "the stopped acquire leaves no running record" "wait_no_running_files '$SFT' 20"
rm -rf "$SFT/state/locks/install"
rm -f "$SFT/state/replacing.json"

echo "--- compat numbers choose scripts mode or strict with a reason"
CT="$T/ct"; TPL="$T/tpl"
setup_target "$CT"
rm -rf "$TPL"; mkdir -p "$TPL/bin"; cp "$D/bin/lib.sh" "$TPL/bin/lib.sh"
scan "$CT" "$TPL"
ok "equal compatibility numbers give scripts mode with no fallback reason" "[ '$SCAN_MODE' = scripts ] && [ -z '$SCAN_REASON' ]"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; grep -v '^FACTORY_COMPAT_CHAT=' "$CT/bin/lib.sh" > "$T/lib.tmp"; cp "$T/lib.tmp" "$CT/bin/lib.sh"
scan "$CT" "$TPL"
ok "a missing installed chat number gives strict mode and says why" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'FACTORY_COMPAT_CHAT is missing in installed'"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; sed 's/^FACTORY_COMPAT_CHAT=.*/FACTORY_COMPAT_CHAT=2/' "$CT/bin/lib.sh" > "$T/lib.tmp"; cp "$T/lib.tmp" "$CT/bin/lib.sh"
scan "$CT" "$TPL"
ok "a differing chat number gives strict mode and names both numbers" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'FACTORY_COMPAT_CHAT differs' && printf '%s\n' '$SCAN_REASON' | grep -q 'installed 2' && printf '%s\n' '$SCAN_REASON' | grep -q 'template 1'"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; sed 's/^FACTORY_COMPAT_RECORDS=.*/FACTORY_COMPAT_RECORDS=one/' "$CT/bin/lib.sh" > "$T/lib.tmp"; cp "$T/lib.tmp" "$CT/bin/lib.sh"
scan "$CT" "$TPL"
ok "an unparseable records number gives strict mode and says it is not a whole number" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'FACTORY_COMPAT_RECORDS is not a whole number'"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; sed 's/^FACTORY_COMPAT_RECORDS=.*/FACTORY_COMPAT_RECORDS=2/' "$CT/bin/lib.sh" > "$T/lib.tmp"; cp "$T/lib.tmp" "$CT/bin/lib.sh"
scan "$CT" "$TPL"
ok "a differing records number gives strict mode and says why" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'FACTORY_COMPAT_RECORDS differs'"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; rm -f "$CT/bin/lib.sh"
scan "$CT" "$TPL"
ok "a missing installed lib.sh gives strict mode and says why" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'installed bin/lib.sh is missing or unreadable'"
cp "$D/bin/lib.sh" "$CT/bin/lib.sh"; rm -f "$TPL/bin/lib.sh"
scan "$CT" "$TPL"
ok "a missing template lib.sh gives strict mode and says why" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'template root .* has no readable bin/lib.sh'"
cp "$D/bin/lib.sh" "$TPL/bin/lib.sh"
scan "$CT" ""
ok "no template root gives strict mode and says why" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_REASON' | grep -q 'no template root'"

echo "--- marker order B: script records first, second scan sees it, marker withdrawn and no file replaced"
TPL="$T/tpl-install"; IH="$T/ihome"
mkdir -p "$TPL/docs" "$TPL/policy" "$TPL/ofs"
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$TPL/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$TPL/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$TPL/docs/PLAYBOOK.md" || exit 2
cp -R "$D/docs/playbook" "$TPL/docs/playbook" || exit 2
cp -R "$D/policy/." "$TPL/policy/" || exit 2
cp "$D/VERSION" "$TPL/VERSION" || exit 2
git -C "$TPL" init -q -b main || exit 2
git -C "$TPL" add -A || exit 2
git -C "$TPL" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
HOME="$IH" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
  CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$TPL/setup/init.sh" </dev/null > "$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
ISFT="$IH/.orca/software-factory"
printf '%s\n' '# ORDER B TEMPLATE CHANGE' >> "$TPL/bin/merge.sh"
git -C "$TPL" -c user.name=Test -c user.email=test@example.com commit -qam "template change" || exit 2
cp "$ISFT/bin/lock.sh" "$ISFT/bin/lock.real"
cat > "$T/order-b-script.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
printf '%s\n' "$$" > "$ORDERB_PID"
: > "$ORDERB_RECORDED"
sleep 30
EOF
chmod +x "$T/order-b-script.sh"
cat > "$ISFT/bin/lock.sh" <<EOF
#!/bin/bash
if [ "\${1:-}" = "show-dir" ] && [ ! -f "$T/orderb.triggered" ]; then
  : > "$T/orderb.triggered"
  env -u FACTORY_READONLY FACTORY_SF="$ISFT" ORDERB_PID="$T/orderb.pid" ORDERB_RECORDED="$T/orderb.recorded" "$T/order-b-script.sh" >/dev/null 2>&1 &
  i=0
  while [ ! -f "$T/orderb.recorded" ] && [ "\$i" -lt 100 ]; do sleep 0.05; i=\$((i+1)); done
fi
exec bash "$ISFT/bin/lock.real" "\$@"
EOF
chmod +x "$ISFT/bin/lock.sh"
cp "$ISFT/bin/merge.sh" "$T/orderb.merge.before"
SF_TARGET="$ISFT" "$TPL/setup/init.sh" upgrade </dev/null > "$T/orderb.out" 2>&1; rc=$?
if [ -f "$T/orderb.pid" ]; then ok "the background script is still alive after the upgrade" "kill -0 \$(cat '$T/orderb.pid') 2>/dev/null"; kill "$(cat "$T/orderb.pid")" 2>/dev/null || true; fi
if [ "$rc" != 3 ]; then cat "$T/orderb.out" >&2; fi
ok "the first scan lock query started the background script" "[ -f '$T/orderb.triggered' ] && [ -f '$T/orderb.recorded' ]"
ok "an install whose second scan sees a newly recorded script refuses with its own refusal exit code" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/orderb.out' && grep -q 'order-b-script.sh' '$T/orderb.out'"
ok "the refusal withdraws the replacement marker" "[ ! -e '$ISFT/state/replacing.json' ]"
ok "the refusal replaces no file" "cmp -s '$T/orderb.merge.before' '$ISFT/bin/merge.sh' && ! grep -q 'ORDER B TEMPLATE CHANGE' '$ISFT/bin/merge.sh'"
ok "the install lock is released after the refusal" "[ ! -d '$ISFT/state/locks/install' ]"

echo "--- scan leaves nullglob as it found it"
rc=0; bash -c '. "$1/setup/lib-running.sh"; shopt -u nullglob; scan_running_work "$2" "$3"; shopt -q nullglob && exit 1; exit 0' _ "$D" "$CT" "$D" || rc=$?
ok "scan leaves nullglob off when the caller had it off" "[ $rc = 0 ]"
rc=0; bash -c '. "$1/setup/lib-running.sh"; shopt -s nullglob; scan_running_work "$2" "$3"; shopt -q nullglob || exit 1; exit 0' _ "$D" "$CT" "$D" || rc=$?
ok "scan leaves nullglob on when the caller had it on" "[ $rc = 0 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
