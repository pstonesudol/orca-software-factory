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
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
if [ "$1 $2" = "orchestration worker-show" ]; then
  shift 2; d=""
  while [ $# -gt 0 ]; do case "$1" in --dispatch) d=${2:-}; shift;; esac; shift; done
  case "$d" in
    *settled*)
      printf '{"ok":true,"result":{"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}}}}' "$d"; exit 0;;
    *live*)
      printf '{"ok":true,"result":{"worker":{"dispatchId":"%s","state":"ready","stage":"running"},"projection":{"stage":{"detail":"running"}}}}' "$d"; exit 0;;
    *unknown*)
      printf '{"ok":true,"result":{}}'; exit 0;;
    *unreadable*)
      printf 'not json'; exit 0;;
  esac
  echo "stub orca unexpected: $*" >&2; exit 1
fi
echo stub
EOF
chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:$PATH"
REAL_DATE=$(command -v date)
REAL_JQ=$(command -v jq)
# Fixed dead record pids are above Linux's maximum pid (4194304) and macOS's (99999),
# so no process can ever hold them.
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

echo "--- readonly and bash -c source write no record, and FACTORY_RUNNING_RECORD=none no longer opts out"
for mode in readonly shell; do
  rm -f "$SFT/state/running"/*.json "$T/mark-$mode"
  case "$mode" in
    readonly)
      FACTORY_READONLY=1 FACTORY_SF="$SFT" STARTED_MARK="$T/mark-$mode" HOLD_SECONDS=1 "$T/hold-script.sh" >/dev/null 2>&1 &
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
rm -f "$SFT/state/running"/*.json "$T/mark-none-recorded"
FACTORY_RUNNING_RECORD=none FACTORY_SF="$SFT" STARTED_MARK="$T/mark-none-recorded" HOLD_SECONDS=1 "$T/hold-script.sh" >/dev/null 2>&1 &
none_pid=$!
wait_for_file "$T/mark-none-recorded" 100
ok "FACTORY_RUNNING_RECORD=none writes a record like every other script" "[ -f '$SFT/state/running/$none_pid.json' ]"
wait "$none_pid" 2>/dev/null || true
ok "the record is removed after exit" "wait_no_running_files '$SFT' 20"
rm -f "$SFT/state/running"/*.json

echo "--- relative script starts with CDPATH set still record themselves"
rm -f "$SFT/state/running"/*.json "$T/cdpath.pid" "$T/cdpath.started" "$T/cdpath.err"
cat > "$SFT/bin/x.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
printf '%s\n' "$$" > "$X_PID"
: > "$X_STARTED"
sleep 1
EOF
chmod +x "$SFT/bin/x.sh"
( cd "$SFT" && CDPATH=. FACTORY_SF="$SFT" X_PID="$T/cdpath.pid" X_STARTED="$T/cdpath.started" bash bin/x.sh ) >/dev/null 2>"$T/cdpath.err" &
cdpath_pid=$!
wait_for_file "$T/cdpath.started" 100
cdpath_script_pid=$(cat "$T/cdpath.pid" 2>/dev/null || true)
ok "a relative script start with CDPATH set writes its record" "[ -n '$cdpath_script_pid' ] && [ -f '$SFT/state/running/$cdpath_script_pid.json' ] && jq -e '.script==\"x.sh\"' '$SFT/state/running/$cdpath_script_pid.json' >/dev/null 2>&1"
ok "a relative script start with CDPATH set prints no warning" "[ ! -s '$T/cdpath.err' ]"
wait "$cdpath_pid" 2>/dev/null || true
ok "the relative CDPATH script record is gone after exit" "wait_no_running_files '$SFT' 20"
cp "$D/bin/settings.sh" "$D/bin/owner-approve.sh" "$D/bin/approval-diff.sh" "$SFT/bin/"
chmod +x "$SFT/bin/settings.sh" "$SFT/bin/owner-approve.sh"
( cd "$SFT" && CDPATH=. FACTORY_SF="$SFT" bash bin/settings.sh show --json ) >"$T/cdpath-settings.out" 2>"$T/cdpath-settings.err"; cdpath_rc=$?
ok "a relative settings.sh start with CDPATH set loads lib.sh and prints JSON without a No such file error" "[ $cdpath_rc = 0 ] && jq -e '.schemaVersion==1' '$T/cdpath-settings.out' >/dev/null 2>&1 && ! grep -q 'No such file' '$T/cdpath-settings.err'"
( cd "$SFT" && env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" CDPATH=. FACTORY_SF="$SFT" bash bin/owner-approve.sh ENG-1 --pr 1 --head 0123456789abcdef0123456789abcdef01234567 --json --sf "$SFT" ) >"$T/cdpath-owner.out" 2>"$T/cdpath-owner.err"; cdpath_rc=$?
ok "a relative owner-approve.sh start with CDPATH set loads lib.sh without a No such file error" "! grep -q 'No such file' '$T/cdpath-owner.err' && jq -e '.schemaVersion==1' '$T/cdpath-owner.out' >/dev/null 2>&1"
rm -f "$SFT/bin/x.sh" "$SFT/bin/settings.sh" "$SFT/bin/owner-approve.sh" "$SFT/bin/approval-diff.sh"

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
: > "$SFT/state/running/empty.json"
scan "$SFT" "$D"
ok "an empty record file blocks and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running/empty.json'"
ok "an empty record is never removed by the scan" "[ -f '$SFT/state/running/empty.json' ]"
rm -f "$SFT/state/running/empty.json"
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

echo "--- strict mode still blocks on live, stale and unreadable workers"
write_strict_claim() { # KEY JSON
  mkdir -p "$SFT/state/claims/test-app/$1"
  printf '%s\n' "$2" > "$SFT/state/claims/test-app/$1/state.json"
}
write_strict_claim ENG-S1 '{"issue":"ENG-S1","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-s1","stoppedDispatchId":"disp-settled-s1","staleDispatchIds":["disp-live-stale"]}'
scan "$SFT"
ok "strict mode names a parked claim with a live staleDispatchIds worker" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S1'"
rm -rf "$SFT/state/claims/test-app/ENG-S1"
write_strict_claim ENG-S2 '{"issue":"ENG-S2","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-s2","stoppedDispatchId":"disp-settled-s2","staleDispatchIds":["disp-settled-s2b"]}'
scan "$SFT"
ok "strict mode skips a parked claim whose staleDispatchIds worker is settled" "! printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S2'"
rm -rf "$SFT/state/claims/test-app/ENG-S2"
write_strict_claim ENG-S3 '{"issue":"ENG-S3","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchId":"disp-live-legacy"}'
scan "$SFT"
ok "strict mode names a parked claim with a live singular staleDispatchId worker" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S3'"
rm -rf "$SFT/state/claims/test-app/ENG-S3"
write_strict_claim ENG-S4 '{"issue":"ENG-S4","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-unreadable-s4"}'
scan "$SFT"
ok "strict mode names a parked claim with an unreadable worker state" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S4'"
rm -rf "$SFT/state/claims/test-app/ENG-S4"
write_strict_claim ENG-S5 '{"issue":"ENG-S5","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-unknown-s5"}'
scan "$SFT"
ok "strict mode names a parked claim with an unknown worker state" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S5'"
rm -rf "$SFT/state/claims/test-app/ENG-S5"
write_strict_claim ENG-S6 '{"issue":"ENG-S6","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-s6"}'
scan "$SFT"
ok "strict mode skips a parked claim with a settled worker" "! printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S6'"
rm -rf "$SFT/state/claims/test-app/ENG-S6"
write_strict_claim ENG-S7 '{"issue":"ENG-S7","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchIds":["disp-unreadable-s7"]}'
scan "$SFT"
ok "strict mode names a parked claim with an unreadable staleDispatchIds worker" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S7'"
rm -rf "$SFT/state/claims/test-app/ENG-S7"
write_strict_claim ENG-S8 '{"issue":"ENG-S8","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchIds":["disp-unknown-s8"]}'
scan "$SFT"
ok "strict mode names a parked claim with an unknown staleDispatchIds worker" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S8'"
rm -rf "$SFT/state/claims/test-app/ENG-S8"
write_strict_claim ENG-S9 '{"issue":"ENG-S9","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchId":"disp-unreadable-s9"}'
scan "$SFT"
ok "strict mode names a parked claim with an unreadable singular staleDispatchId worker" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S9'"
rm -rf "$SFT/state/claims/test-app/ENG-S9"
write_strict_claim ENG-S10 '{"issue":"ENG-S10","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchId":"disp-unknown-s10"}'
scan "$SFT"
ok "strict mode names a parked claim with an unknown singular staleDispatchId worker" "[ '$SCAN_MODE' = strict ] && printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qx 'ENG-S10'"
rm -rf "$SFT/state/claims/test-app/ENG-S10"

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
printf '%s\n' '{"pid":5000011,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead-ps.sh","at":"x"}' > "$SFT/state/running/deadps.json"
names=$(PATH="$T/psfailbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a failed ps removes no dead record either and does not name it" "[ -f '$SFT/state/running/deadps.json' ] && ! printf '%s\n' '$names' | grep -q 'dead-ps.sh'"
rm -f "$SFT/state/running/deadps.json"

echo "--- two scans in one shell forget a pid that ended between them"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/start-between"
twoscan=$(bash -c '
  . "$1/setup/lib-running.sh"
  FACTORY_SF="$2" STARTED_MARK="$4" HOLD_SECONDS=30 "$5" >/dev/null 2>&1 &
  p=$!
  i=0
  while [ ! -f "$2/state/running/$p.json" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
  scan_running_work "$2" "$3"
  printf "first=%s\n" "$RUNNING_NAMES"
  kill -9 "$p" 2>/dev/null
  wait "$p" 2>/dev/null || true
  scan_running_work "$2" "$3"
  printf "second=%s\n" "$RUNNING_NAMES"
  if [ -e "$2/state/running/$p.json" ]; then printf "record=present\n"; else printf "record=gone\n"; fi
' _ "$D" "$SFT" "$D" "$T/start-between" "$T/hold-script.sh")
ok "the first scan in one shell names the live script" "printf '%s\n' '$twoscan' | grep -qx 'first=hold-script.sh'"
ok "the second scan in the same shell drops the script that ended in between" "printf '%s\n' '$twoscan' | grep -qx 'second='"
ok "the second scan in the same shell prunes the leftover record" "printf '%s\n' '$twoscan' | grep -qx 'record=gone'"

echo "--- a second scan with a failing ps does not keep the old start time"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/start-psfail-again"
failsecond=$(bash -c '
  . "$1/setup/lib-running.sh"
  FACTORY_SF="$2" STARTED_MARK="$4" HOLD_SECONDS=30 "$5" >/dev/null 2>&1 &
  p=$!
  i=0
  while [ ! -f "$2/state/running/$p.json" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
  scan_running_work "$2" "$3"
  printf "first=%s\n" "$RUNNING_NAMES"
  kill -9 "$p" 2>/dev/null
  wait "$p" 2>/dev/null || true
  PATH="$6:$PATH"
  scan_running_work "$2" "$3"
  printf "second=%s\n" "$RUNNING_NAMES"
  eval "old=\${SCAN_PSTART_${p}+set}"
  printf "old=%s\n" "$old"
  if [ -e "$2/state/running/$p.json" ]; then printf "record=present\n"; else printf "record=gone\n"; fi
' _ "$D" "$SFT" "$D" "$T/start-psfail-again" "$T/hold-script.sh" "$T/psfailbin")
ok "the first scan with a working ps records the live start time" "printf '%s\n' '$failsecond' | grep -qx 'first=hold-script.sh'"
ok "the failing second scan uses no old start time from the first scan" "printf '%s\n' '$failsecond' | grep -qx 'old='"
ok "the failing second scan names nothing for the gone pid and keeps the record" "printf '%s\n' '$failsecond' | grep -qx 'second=' && printf '%s\n' '$failsecond' | grep -qx 'record=present'"

echo "--- one ps call per scan"
REAL_PS=$(command -v ps)
mkdir -p "$T/pscountbin"
cat > "$T/pscountbin/ps" <<EOF
#!/bin/bash
printf 'call\n' >> "\$PS_COUNT_LOG"
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/pscountbin/ps"
rm -f "$SFT/state/running"/*.json "$T/pscount.log"
for i in 1 2 3 4 5; do
  printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead%d.sh","at":"x"}\n' $((5000000+i)) "$i" > "$SFT/state/running/dead$i.json"
done
PS_COUNT_LOG="$T/pscount.log" PATH="$T/pscountbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"' _ "$D" "$SFT" "$D"
ok "a scan with five records calls ps once" "[ \"\$(wc -l < '$T/pscount.log' | tr -d ' ')\" = 1 ]"
ok "the scan removes the dead records" "[ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print)\" ]"

echo "--- a live pid missing from a partial ps reply keeps its record in both places and blocks the scan"
rm -f "$SFT/state/running"/*.json
sleep 30 & omitp=$!
omitstart=$(proc_start "$omitp")
write_record "$SFT" "$omitp" "$omitstart" "partial-ps.sh"
printf '%s\n' '{"pid":5000012,"startedAt":"Thu Jan  1 00:00:00 1970","script":"gone-partial.sh","at":"x"}' > "$SFT/state/running/gone-partial.json"
mkdir -p "$T/psomitbin"
cat > "$T/psomitbin/ps" <<EOF
#!/bin/bash
"$REAL_PS" "\$@" | awk -v p="$omitp" '\$1 != p'
EOF
chmod +x "$T/psomitbin/ps"
names=$(PATH="$T/psomitbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a live pid missing from a partial ps reply blocks the scan and is named by script" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qx 'partial-ps.sh'"
ok "a live pid missing from a partial ps reply keeps its record in the scan" "[ -f '$SFT/state/running/$omitp.json' ]"
ok "a proven dead record is still pruned by the partial ps scan" "[ ! -e '$SFT/state/running/gone-partial.json' ]"
printf '%s\n' '{"pid":5000013,"startedAt":"Thu Jan  1 00:00:00 1970","script":"gone-prune.sh","at":"x"}' > "$SFT/state/running/gone-prune.json"
FACTORY_SF="$SFT" PATH="$T/psomitbin:$PATH" bash -c '. "$1/bin/lib.sh"; _factory_prune_running' _ "$SFT"
ok "a live pid missing from a partial ps reply keeps its record in the start-time prune" "[ -f '$SFT/state/running/$omitp.json' ]"
ok "the start-time prune still removes a proven dead record under the same partial ps reply" "[ ! -e '$SFT/state/running/gone-prune.json' ]"
names=$(PATH="$T/psomitbin:$PATH" bash -c 'kill() { echo "bash: kill: (123) - Operation not permitted" >&2; return 1; }; . "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a refused kill -0 for a pid missing from ps still blocks the scan" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qx 'partial-ps.sh'"
ok "a refused kill -0 keeps the record" "[ -f '$SFT/state/running/$omitp.json' ]"
kill "$omitp" 2>/dev/null; wait "$omitp" 2>/dev/null || true

echo "--- a record written between listing and ps keeps its record in both places"
rm -f "$SFT/state/running"/*.json "$T/psrace.done" "$T/psrace.pid"
mkdir -p "$T/psracebin"
cat > "$T/psracebin/ps" <<EOF
#!/bin/bash
"$REAL_PS" "\$@"
rc=\$?
if [ ! -f "$T/psrace.done" ]; then
  : > "$T/psrace.done"
  sleep 30 &
  np=\$!
  nc=\$(LC_ALL=C TZ=UTC0 "$REAL_PS" -o lstart= -p "\$np" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*\$//')
  printf '{"pid":%s,"startedAt":"%s","script":"started-between.sh","at":"x"}\n' "\$np" "\$nc" > "$SFT/state/running/\$np.json"
  printf '%s\n' "\$np" > "$T/psrace.pid"
fi
exit \$rc
EOF
chmod +x "$T/psracebin/ps"
printf '%s\n' '{"pid":5000014,"startedAt":"Thu Jan  1 00:00:00 1970","script":"listed-before.sh","at":"x"}' > "$SFT/state/running/listed-before.json"
FACTORY_SF="$SFT" PATH="$T/psracebin:$PATH" bash -c '. "$1/bin/lib.sh"; _factory_prune_running' _ "$SFT"
racepid=$(cat "$T/psrace.pid" 2>/dev/null || true)
ok "a record written between listing and ps keeps its record in the start-time prune" "[ -n '$racepid' ] && [ -f '$SFT/state/running/$racepid.json' ]"
ok "the record listed before ps is still judged and pruned by the start-time prune" "[ ! -e '$SFT/state/running/listed-before.json' ]"
kill "$racepid" 2>/dev/null; wait "$racepid" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json "$T/psrace.done" "$T/psrace.pid"
printf '%s\n' '{"pid":5000015,"startedAt":"Thu Jan  1 00:00:00 1970","script":"listed-before.sh","at":"x"}' > "$SFT/state/running/listed-before.json"
names=$(PATH="$T/psracebin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
racepid=$(cat "$T/psrace.pid" 2>/dev/null || true)
ok "a record written between listing and ps keeps its record in the scan" "[ -n '$racepid' ] && [ -f '$SFT/state/running/$racepid.json' ]"
ok "the record listed before ps is still judged and pruned by the scan" "[ ! -e '$SFT/state/running/listed-before.json' ]"
kill "$racepid" 2>/dev/null; wait "$racepid" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json

echo "--- the start-time prune still removes a proven dead pid and a reused pid"
sleep 0.05 & dp2=$!; wait "$dp2" 2>/dev/null || true
write_record "$SFT" "$dp2" "Thu Jan  1 00:00:00 1970" "dead-prune.sh"
sleep 30 & rp2=$!
write_record "$SFT" "$rp2" "Thu Jan  1 00:00:00 1970" "reused-prune.sh"
FACTORY_SF="$SFT" bash -c '. "$1/bin/lib.sh"; _factory_prune_running' _ "$SFT"
ok "the start-time prune removes a proven dead record" "[ ! -e '$SFT/state/running/$dp2.json' ]"
ok "the start-time prune removes a record whose live pid has another start time" "[ ! -e '$SFT/state/running/$rp2.json' ]"
kill "$rp2" 2>/dev/null; wait "$rp2" 2>/dev/null || true

echo "--- a pid that is not plain digits is never used in a variable name and never pruned"
rm -f "$SFT/state/running"/*.json
printf '%s\n' '{"pid":1E+30,"startedAt":"x","script":"weird.sh","at":"x"}' > "$SFT/state/running/weird-pid.json"
names=$(bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a record with a non-integer pid blocks the scan and is named with its path" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qxF '$SFT/state/running/weird-pid.json'"
ok "a record with a non-integer pid is not pruned by the scan" "[ -f '$SFT/state/running/weird-pid.json' ]"
FACTORY_SF="$SFT" bash -c '. "$1/bin/lib.sh"; _factory_prune_running' _ "$SFT"
ok "a record with a non-integer pid is not pruned by the start-time prune" "[ -f '$SFT/state/running/weird-pid.json' ]"
rm -f "$SFT/state/running"/*.json

echo "--- a scan of 300 dead records finishes quickly and prunes them"
rm -f "$SFT/state/running"/*.json
i=0
while [ "$i" -lt 300 ]; do
  i=$((i+1))
  printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead%d.sh","at":"x"}\n' $((5010000+i)) "$i" > "$SFT/state/running/dead300-$i.json"
done
t0=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
scan "$SFT" "$D"
t1=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
elapsed=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.3f", b-a }')
ok "a scan of 300 dead records finishes under a generous limit (took ${elapsed}s)" "awk -v e='$elapsed' 'BEGIN { exit !(e < 10) }'"
left_records=$(find "$SFT/state/running" -maxdepth 1 -type f -name '*.json' -print | sort | tr '\n' ' ')
if [ -n "$SCAN_RUNNING" ] || [ -n "$left_records" ]; then
  echo "diagnostic: remaining record names: ${left_records:-none}"
  echo "diagnostic: SCAN_RUNNING: ${SCAN_RUNNING:-<empty>}"
fi
ok "the scan of 300 dead records prunes all of them and names none" "[ -z '$SCAN_RUNNING' ] && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print)\" ]"

echo "--- a scan told not to prune deletes nothing"
printf '%s\n' '{"pid":5000016,"startedAt":"Thu Jan  1 00:00:00 1970","script":"keep-dry.sh","at":"x"}' > "$SFT/state/running/keep-dry.json"
names=$(bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3" 0; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a no-prune scan leaves a dead record alone and does not name it" "[ -f '$SFT/state/running/keep-dry.json' ] && [ -z '$names' ]"
rm -f "$SFT/state/running/keep-dry.json"

echo "--- when more than 200 records exist, script start prunes proven-dead ones with one ps call"
rm -f "$SFT/state/running"/*.json "$T/start-prune.log" "$T/start-prune.body"
i=0
while [ "$i" -lt 205 ]; do
  i=$((i+1))
  printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"old-dead.sh","at":"x"}\n' $((5020000+i)) > "$SFT/state/running/start-prune-$i.json"
done
sleep 30 & livep=$!
lstart=$(proc_start "$livep")
write_record "$SFT" "$livep" "$lstart" "live-keep.sh"
PS_COUNT_LOG="$T/start-prune.log" PATH="$T/pscountbin:$PATH" FACTORY_SF="$SFT" BODY_LOG="$T/start-prune.body" "$T/body-script.sh" >/dev/null 2>"$T/start-prune.err"; spr_rc=$?
ok "script start prunes the dead records and keeps a live one" "[ $spr_rc = 0 ] && [ -f '$SFT/state/running/$livep.json' ] && [ \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && ! find '$SFT/state/running' -name 'start-prune-*' | grep -q ."
ok "startup pruning with more than 200 records uses one ps call" "[ \"\$(wc -l < '$T/start-prune.log' | tr -d ' ')\" = 1 ]"
kill "$livep" 2>/dev/null; wait "$livep" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json
for psmode in fail empty; do
  i=0
  while [ "$i" -lt 205 ]; do
    i=$((i+1))
    printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"old-dead.sh","at":"x"}\n' $((5030000+i)) > "$SFT/state/running/start-prune-$i.json"
  done
  PATH="$T/ps${psmode}bin:$PATH" FACTORY_SF="$SFT" BODY_LOG="$T/start-prune.body" "$T/body-script.sh" >/dev/null 2>"$T/start-prune.err"; spr_rc=$?
  ok "a $psmode ps at script start removes no records" "[ $spr_rc = 0 ] && [ \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' | wc -l | tr -d ' ')\" = 205 ]"
  rm -f "$SFT/state/running"/*.json
done

echo "--- a replacement completed before record publication still makes the script restart"
cat > "$T/race-script.sh" <<'EOF'
#!/bin/bash
. "$FACTORY_SF/bin/lib.sh"
printf 'restart=%s\n' "${FACTORY_RESTART_COUNT:-0}" >> "$BODY_LOG"
EOF
chmod +x "$T/race-script.sh"
mkdir -p "$T/psholdbin" "$T/racebin"
REAL_PS=$(command -v ps)
cat > "$T/psholdbin/ps" <<'EOF'
#!/bin/bash
: > "$PS_HOLD_READY"
i=0
while [ ! -f "$PS_HOLD_RELEASE" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i+1)); done
exec "$PS_HOLD_REAL" "$@"
EOF
chmod +x "$T/psholdbin/ps"
for race_mode in before_marker marker_first; do
  rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$SFT/state/replacing-generation" \
    "$T/race.ready" "$T/race.release" "$T/race.body"
  i=0
  while [ "$i" -lt 205 ]; do
    i=$((i+1))
    printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"old-dead.sh","at":"x"}\n' $((5050000+i)) > "$SFT/state/running/race-dead-$i.json"
  done
  if [ "$race_mode" = marker_first ]; then
    bash -c '. "$1/setup/lib-running.sh"; replacing_marker_set "$2" "orca-factory-upgrade:test"' _ "$D" "$SFT"
  fi
  PS_HOLD_READY="$T/race.ready" PS_HOLD_RELEASE="$T/race.release" PS_HOLD_REAL="$REAL_PS" \
    PATH="$T/psholdbin:$PATH" FACTORY_SF="$SFT" BODY_LOG="$T/race.body" "$T/race-script.sh" >/dev/null 2>"$T/race.err" &
  race_pid=$!
  i=0
  while [ ! -f "$T/race.ready" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
  ok "$race_mode: the script is paused before publishing its record" "[ -f '$T/race.ready' ] && [ ! -e '$SFT/state/running/$race_pid.json' ] && [ ! -s '$T/race.body' ]"
  bash -c '. "$1/setup/lib-running.sh"; if [ "$3" = before_marker ]; then replacing_marker_set "$2" "orca-factory-upgrade:test"; fi; scan_running_work "$2" "$1"; replacing_marker_remove_own "$2" "orca-factory-upgrade:test"' _ "$D" "$SFT" "$race_mode"
  : > "$T/race.release"
  wait "$race_pid"; race_rc=$?
  wait_race_log=""
  i=0
  while [ ! -s "$T/race.body" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
  if [ -f "$T/race.body" ]; then wait_race_log=$(cat "$T/race.body"); fi
  ok "$race_mode: a replacement finished while the record was pending, so the script restarts once and runs no old body" "[ $race_rc = 0 ] && [ '$wait_race_log' = 'restart=1' ] && ! grep -q '^restart=0$' '$T/race.body'"
  ok "$race_mode: no record is left after the restarted script exits" "wait_no_running_files '$SFT' 20"
done
rm -f "$T/race.ready" "$T/race.release" "$T/race.body" "$SFT/state/replacing.json" "$SFT/state/replacing-generation" "$SFT/state/running"/*.json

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
FACTORY_SF="$SFT" BODY_LOG="$T/body-norec.log" "$T/body-script.sh" >/dev/null 2>"$T/norec.err" &
norec_pid=$!
sleep 0.4
ok "a script with no record file is still alive while the marker is set" "kill -0 '$norec_pid' 2>/dev/null"
ok "a script with no record file runs no body while the marker is set" "[ ! -s '$T/body-norec.log' ]"
ok "no running record file was created in the unwritable folder" "[ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
wait "$norec_pid"; norec_rc=$?
wait "$remover2" 2>/dev/null || true
chmod 755 "$SFT/state/running"
ok "the script without a record restarts after the marker clears and runs its body once" "[ $norec_rc = 0 ] && [ \"\$(wc -l < '$T/body-norec.log' | tr -d ' ')\" = 1 ]"
ok "a script whose record cannot be written prints one warning" "[ \"\$(grep -c '^warning: factory script body-script.sh could not write its running record' '$T/norec.err')\" = 1 ]"
rm -f "$SFT/state/replacing.json" "$SFT/state/running"/*.json

echo "--- a script whose record cannot be written runs and prints one warning without a marker"
chmod 555 "$SFT/state/running"
rm -f "$T/body-warn.log" "$T/warn.err"
FACTORY_SF="$SFT" BODY_LOG="$T/body-warn.log" "$T/body-script.sh" >/dev/null 2>"$T/warn.err"; warn_rc=$?
chmod 755 "$SFT/state/running"
ok "a script with no record runs its body and exits 0" "[ $warn_rc = 0 ] && [ \"\$(wc -l < '$T/body-warn.log' | tr -d ' ')\" = 1 ]"
ok "a script with no record prints exactly one warning naming state/running" "[ \"\$(grep -c '^warning: factory script body-script.sh could not write its running record in .*state/running' '$T/warn.err')\" = 1 ] && [ \"\$(wc -l < '$T/warn.err' | tr -d ' ')\" = 1 ]"

echo "--- a missing process start time still writes a record without startedAt and the scan blocks on it"
REAL_PS=$(command -v ps)
mkdir -p "$T/nostartbin"
cat > "$T/nostartbin/ps" <<EOF
#!/bin/bash
case " \$* " in *" lstart= "*) exit 0;; esac
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/nostartbin/ps"
rm -f "$SFT/state/running"/*.json "$T/start-nostart"
PATH="$T/nostartbin:$PATH" FACTORY_SF="$SFT" STARTED_MARK="$T/start-nostart" HOLD_SECONDS=2 "$T/hold-script.sh" >/dev/null 2>"$T/nostart.err" &
ns_pid=$!
wait_for_file "$T/start-nostart" 100
ns_rec="$SFT/state/running/$ns_pid.json"
ok "a missing process start time still writes a record without startedAt" "[ -f '$ns_rec' ] && jq -e --argjson pid '$ns_pid' '.pid==\$pid and (has(\"startedAt\")|not) and .script==\"hold-script.sh\"' '$ns_rec' >/dev/null"
scan "$SFT" "$D"
ok "the record without a start time blocks the scan and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$ns_rec'"
ok "the record without a start time is not pruned" "[ -f '$ns_rec' ]"
kill "$ns_pid" 2>/dev/null; wait "$ns_pid" 2>/dev/null || true

echo "--- a dead record without a start time does not block and is pruned, while a live one still blocks"
rm -f "$SFT/state/running"/*.json
printf '%s\n' '{"pid":5000017,"script":"dead-nostart.sh","at":"x"}' > "$SFT/state/running/5000017.json"
scan "$SFT" "$D"
ok "a dead record without a start time does not block and is pruned" "[ -z '$SCAN_RUNNING' ] && [ ! -e '$SFT/state/running/5000017.json' ]"
printf '%s\n' '{"pid":5000018,"script":"dead-nostart-dry.sh","at":"x"}' > "$SFT/state/running/5000018.json"
dry_names=$(bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3" 0; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a dry scan ignores a dead record without a start time and leaves the file in place" "[ -z '$dry_names' ] && [ -f '$SFT/state/running/5000018.json' ]"
rm -f "$SFT/state/running/5000018.json" "$ns_rec"

echo "--- an unlistable state/running folder fails closed instead of looking empty"
rm -f "$SFT/state/running"/*.json
if [ "$(id -u)" != 0 ]; then
  chmod 300 "$SFT/state/running"
  scan "$SFT" "$D"
  ok "a mode 300 state/running folder blocks the scan and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running'"
  chmod 755 "$SFT/state/running"
  scan "$SFT" "$D"
  ok "the scan sees an empty state/running folder again after permissions are restored" "[ -z '$SCAN_RUNNING' ]"
  chmod 600 "$SFT/state/running"
  scan "$SFT" "$D"
  chmod 755 "$SFT/state/running"
  ok "a mode 600 state/running folder blocks the scan and is named with its path" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running'"
  scan "$SFT" "$D"
  ok "the scan sees the folder again after restoring its mode from 600" "[ -z '$SCAN_RUNNING' ]"
fi

echo "--- a record that vanishes between listing and ps is skipped without hiding the others"
REAL_PS=$(command -v ps)
mkdir -p "$T/psdelbin"
cat > "$T/psdelbin/ps" <<EOF
#!/bin/bash
rm -f "$SFT/state/running/vanished.json"
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/psdelbin/ps"
rm -f "$SFT/state/running"/*.json
sleep 30 & vanishlive=$!
vanishstart=$(proc_start "$vanishlive")
write_record "$SFT" "$vanishlive" "$vanishstart" "still-running.sh"
printf '%s\n' '{"pid":5000021,"startedAt":"Thu Jan  1 00:00:00 1970","script":"vanished.sh","at":"x"}' > "$SFT/state/running/vanished.json"
names=$(PATH="$T/psdelbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a record that vanishes before jq reads it is skipped and a second live script is still named" "[ '$names' = 'still-running.sh' ]"
ok "the vanished record is gone and the live record stays" "[ ! -e '$SFT/state/running/vanished.json' ] && [ -f '$SFT/state/running/$vanishlive.json' ]"
kill "$vanishlive" 2>/dev/null; wait "$vanishlive" 2>/dev/null || true
rm -f "$SFT/state/running"/*.json
printf '%s\n' '{"pid":5000022,"startedAt":"Thu Jan  1 00:00:00 1970","script":"vanished.sh","at":"x"}' > "$SFT/state/running/vanished.json"
names=$(PATH="$T/psdelbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a scan whose only record vanishes before jq reads it names nothing" "[ -z '$names' ]"
rm -f "$SFT/state/running/vanished.json"

if [ "$(id -u)" != 0 ]; then
  echo "--- a record made unreadable during ps still blocks and is named"
  rm -f "$SFT/state/running"/*.json
  sleep 30 & chmodlive=$!
  chmodstart=$(proc_start "$chmodlive")
  write_record "$SFT" "$chmodlive" "$chmodstart" "chmod-record.sh"
  mkdir -p "$T/pschmodbin"
  cat > "$T/pschmodbin/ps" <<EOF
#!/bin/bash
chmod 000 "$SFT/state/running/$chmodlive.json" 2>/dev/null || true
exec "$REAL_PS" "\$@"
EOF
  chmod +x "$T/pschmodbin/ps"
  names=$(PATH="$T/pschmodbin:$PATH" bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
  ok "a record made unreadable during ps still blocks and is named" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qxF '$SFT/state/running/$chmodlive.json'"
  ok "the record made unreadable during ps is not pruned" "[ -f '$SFT/state/running/$chmodlive.json' ]"
  chmod 600 "$SFT/state/running/$chmodlive.json"
  kill "$chmodlive" 2>/dev/null; wait "$chmodlive" 2>/dev/null || true
  rm -f "$SFT/state/running"/*.json
fi

echo "--- a record without a start time blocks when kill -0 is refused"
rm -f "$SFT/state/running"/*.json
printf '%s\n' '{"pid":5000023,"script":"nostart-refused.sh","at":"x"}' > "$SFT/state/running/5000023.json"
names=$(bash -c 'kill() { echo "bash: kill: (5000023) - Operation not permitted" >&2; return 1; }; . "$1/setup/lib-running.sh"; scan_running_work "$2" "$3"; printf "%s" "$RUNNING_NAMES"' _ "$D" "$SFT" "$D")
ok "a record without a start time blocks and stays when kill -0 is refused" "printf '%s\n' '$names' | tr ' ' '\n' | grep -qxF '$SFT/state/running/5000023.json' && [ -f '$SFT/state/running/5000023.json' ]"
rm -f "$SFT/state/running/5000023.json"

echo "--- a dangling symlink record blocks and is named"
rm -f "$SFT/state/running"/*.json
ln -s "$SFT/state/running/missing-target.json" "$SFT/state/running/x.json"
scan "$SFT" "$D"
ok "a dangling symlink record blocks and is named" "printf '%s\n' '$SCAN_RUNNING' | tr ' ' '\n' | grep -qxF '$SFT/state/running/x.json'"
ok "a dangling symlink record is not pruned" "[ -L '$SFT/state/running/x.json' ]"
rm -f "$SFT/state/running/x.json"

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

echo "--- a script started by its bare name restarts through a path after the marker clears"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/bare-body.log"
mkdir -p "$T/bare"
cp "$T/body-script.sh" "$T/bare/bare-body.sh"
chmod +x "$T/bare/bare-body.sh"
write_marker "$SFT"
( sleep 0.8; rm -f "$SFT/state/replacing.json" ) &
bare_rm=$!
( cd "$T/bare" && FACTORY_SF="$SFT" BODY_LOG="$T/bare-body.log" bash bare-body.sh ) >"$T/bare.out" 2>&1; bare_rc=$?
wait "$bare_rm" 2>/dev/null || true
ok "a bare-name script restarts after the marker clears, exits 0 and runs its body once" "[ $bare_rc = 0 ] && [ \"\$(wc -l < '$T/bare-body.log' 2>/dev/null | tr -d ' ')\" = 1 ] && ! grep -q 'not found' '$T/bare.out'"
ok "the bare-name restart leaves no running record" "wait_no_running_files '$SFT' 20"

echo "--- a script that cannot restart after the marker clears exits 75, never 0"
rm -f "$SFT/state/running"/*.json "$SFT/state/replacing.json" "$T/bare-shell.log"
write_marker "$SFT"
( sleep 0.5; rm -f "$SFT/state/replacing.json" ) &
shell_rm=$!
FACTORY_SF="$SFT" BODY_LOG="$T/bare-shell.log" bash -c '. "$FACTORY_SF/bin/lib.sh"; printf "body\n" >> "$BODY_LOG"' >"$T/norestart.out" 2>&1; norestart_rc=$?
wait "$shell_rm" 2>/dev/null || true
ok "a marker with no restart path exits 75 and runs no body" "[ $norestart_rc = 75 ] && grep -q 'cannot restart' '$T/norestart.out' && [ ! -s '$T/bare-shell.log' ]"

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
