#!/bin/bash
# shellcheck disable=SC2034
# tests/with-check-suite.sh [REPO_DIR]
# Stub tests for DEV-819: the shared local check queue in bin/with-check.sh, dead check tickets,
# dead lock holders in bin/lock.sh with, the e2e wrapper in bin/with-lock.sh and pass-through
# behaviour. Uses a fake HOME, local processes and marker files only; never touches the network
# or your real ~/.orca.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-with-check-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd)
mkdir -p "$T/home" "$T/bin"
export HOME="$T/home" PATH="$T/bin:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"
mkdir -p "$SF"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/base-policy.json" <<'JSON'
{"repositories":{"Test App":{"github":"acme/test-app","slug":"test-app","baseBranch":"main","path":"/tmp","team":"ENG"}},"merge":{}}
JSON
cp "$T/base-policy.json" "$SF/intake-policy.json"

write_policy() { # JSON_VALUE or MISSING
  if [ "$1" = MISSING ]; then
    jq 'del(.limits.maxConcurrentChecks)' "$T/base-policy.json" > "$T/pol.tmp" || exit 2
  else
    jq --argjson v "$1" '.limits.maxConcurrentChecks=$v' "$T/base-policy.json" > "$T/pol.tmp" || exit 2
  fi
  mv "$T/pol.tmp" "$SF/intake-policy.json"
}
write_policy 4

cat > "$T/bin/hold-cmd" <<'EOF'
#!/bin/bash
name=$1
mkdir -p "$EVENTS"
printf '%s\n' "$$" > "$EVENTS/pid-$name"
printf '%s\n' "$name" >> "$EVENTS/order"
: > "$EVENTS/started-$name"
while [ ! -e "$EVENTS/release-$name" ]; do sleep 0.02; done
: > "$EVENTS/ended-$name"
exit "${2:-0}"
EOF
cat > "$T/bin/cap-cmd" <<'EOF'
#!/bin/bash
name=$1
mkdir -p "$EVENTS/active"
printf '%s\n' "$$" > "$EVENTS/pid-$name"
printf '%s\n' "$name" >> "$EVENTS/start-order"
touch "$EVENTS/active/$name"
cnt=$(ls "$EVENTS/active" 2>/dev/null | wc -l | tr -d ' ')
printf '%s\n' "$cnt" >> "$EVENTS/counts"
while [ ! -e "$EVENTS/go" ] && [ ! -e "$EVENTS/go-$name" ]; do sleep 0.02; done
rm -f "$EVENTS/active/$name"
: > "$EVENTS/done-$name"
EOF
chmod +x "$T/bin/hold-cmd" "$T/bin/cap-cmd"

cleanup() {
  local p f
  if [ -f "$T/bgpids" ]; then
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      kill -KILL "$p" 2>/dev/null || true
    done < "$T/bgpids"
  fi
  for f in "$T"/ev-*/pid-*; do
    [ -f "$f" ] || continue
    p=$(cat "$f" 2>/dev/null || true)
    [ -n "$p" ] || continue
    kill -KILL -- -"$p" 2>/dev/null || true
    kill -KILL "$p" 2>/dev/null || true
  done
  rm -rf "$T"
}
trap cleanup EXIT

fresh_events() { # NAME
  EVENTS="$T/ev-$1"
  rm -rf "$EVENTS"
  mkdir -p "$EVENTS"
  export EVENTS
}
file_has() { grep -qF -- "$2" "$1" 2>/dev/null; }
active_is() { local n; n=$(ls "$EVENTS/active" 2>/dev/null | wc -l | tr -d ' '); [ "$n" = "$1" ]; }
active_other_than() { local f; for f in "$EVENTS"/active/*; do [ -e "$f" ] || continue; [ "${f##*/}" != "$1" ] && return 0; done; return 1; }
no_tickets() { [ -z "$(ls "$SF/state/checks"/*.json 2>/dev/null)" ]; }
ticket_count_is() { local n; n=$(ls "$SF/state/checks"/*.json 2>/dev/null | wc -l | tr -d ' '); [ "$n" = "$1" ]; }
done_count_is() { local n; n=$(ls "$EVENTS"/done-* 2>/dev/null | wc -l | tr -d ' '); [ "$n" = "$1" ]; }
started_count() { local n=0; [ -f "$EVENTS/start-order" ] && n=$(wc -l < "$EVENTS/start-order" | tr -d ' '); printf '%s\n' "$n"; }
started_at_least() { [ "$(started_count)" -ge "$1" ]; }
proc_start() { LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
group_gone() { local err rc=0; err=$(LC_ALL=C kill -0 -- -"$1" 2>&1) || rc=$?; [ "$rc" != 0 ] && case "$err" in *"No such process"*|*"no such process"*) return 0;; esac; return 1; }
pid_gone() { ! kill -0 "$1" 2>/dev/null; }

launch_check() { # ERR_FILE CHECK_ARGS...
  local err=$1; shift
  FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" "$@" >/dev/null 2>"$err" &
  LAST_BG=$!
  printf '%s\n' "$LAST_BG" >> "$T/bgpids"
}
launch_check_int() { # ERR_FILE CHECK_ARGS...  (own process group so SIGINT is not ignored)
  local err=$1; shift
  set -m
  FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" "$@" >/dev/null 2>"$err" &
  LAST_BG=$!
  set +m
  printf '%s\n' "$LAST_BG" >> "$T/bgpids"
}
wait_bg() { # PID; sets WAIT_RC
  WAIT_RC=0
  wait "$1" 2>/dev/null || WAIT_RC=$?
}

echo "--- default cap 4 across several directories, with the key missing"
write_policy MISSING
fresh_events cap4
pids=""
i=1
while [ "$i" -le 6 ]; do
  mkdir -p "$T/dir-$i"
  ( cd "$T/dir-$i" && FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/cap-cmd" "d$i" ) >/dev/null 2>"$EVENTS/err-$i" &
  pids="$pids $!"
  i=$((i + 1))
done
ok "default cap: four checks start at once" "wait_for 5 active_is 4"
ok "default cap: a fifth check does not start while four run" "! wait_for 1 started_at_least 5"
ok "default cap: the queue is full with the four active tickets" "[ \"\$(ls '$SF/state/checks'/*.json 2>/dev/null | wc -l | tr -d ' ')\" = 6 ]"
: > "$EVENTS/go"
for p in $pids; do wait "$p" || true; done
maxc=$(sort -n "$EVENTS/counts" | tail -1)
ok "default cap: never more than 4 checks ran at once" "[ '$maxc' = 4 ]"
ok "default cap: all six checks finished" "[ \"\$(ls '$EVENTS'/done-* 2>/dev/null | wc -l | tr -d ' ')\" = 6 ]"
ok "default cap: no tickets are left behind" "[ -z \"\$(ls '$SF/state/checks'/*.json 2>/dev/null)\" ]"

echo "--- configured cap 2 and an invalid value falls back to 4"
write_policy 2
fresh_events cap2
pids=""
i=1
while [ "$i" -le 4 ]; do
  mkdir -p "$T/dir2-$i"
  ( cd "$T/dir2-$i" && FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/cap-cmd" "c$i" ) >/dev/null 2>"$EVENTS/err-$i" &
  pids="$pids $!"
  i=$((i + 1))
done
ok "configured cap 2: two checks start at once" "wait_for 5 active_is 2"
ok "configured cap 2: a third check does not start while two run" "! wait_for 1 started_at_least 3"
: > "$EVENTS/go"
for p in $pids; do wait "$p" || true; done
maxc=$(sort -n "$EVENTS/counts" | tail -1)
ok "configured cap 2: never more than 2 checks ran at once" "[ '$maxc' = 2 ]"
ok "configured cap 2: all four checks finished" "[ \"\$(ls '$EVENTS'/done-* 2>/dev/null | wc -l | tr -d ' ')\" = 4 ]"
ok "configured cap 2: no tickets are left behind" "wait_for 5 no_tickets"

write_policy '"many"'
fresh_events invalidcap
pids=""
i=1
while [ "$i" -le 5 ]; do
  ( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/cap-cmd" "v$i" ) >/dev/null 2>&1 &
  pids="$pids $!"
  i=$((i + 1))
done
ok "invalid limit: four checks start at once" "wait_for 5 active_is 4"
ok "invalid limit: a fifth check does not start while four run" "! wait_for 1 started_at_least 5"
: > "$EVENTS/go"
for p in $pids; do wait "$p" || true; done
maxc=$(sort -n "$EVENTS/counts" | tail -1)
ok "invalid limit: falls back to 4" "[ '$maxc' = 4 ]"
ok "invalid limit: no tickets are left behind" "wait_for 5 no_tickets"

echo "--- lowering the limit while checks run never stops a running check"
write_policy 4
fresh_events lower
pids=""
i=1
while [ "$i" -le 4 ]; do
  ( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/cap-cmd" "l$i" ) >/dev/null 2>&1 &
  pids="$pids $!"
  i=$((i + 1))
done
ok "lower limit: four checks start at the old limit" "wait_for 5 active_is 4"
write_policy 2
launch_check "$EVENTS/err5" -- "$T/bin/cap-cmd" l5
launch_check "$EVENTS/err6" -- "$T/bin/cap-cmd" l6
ok "lower limit: the two later checks wait" "! wait_for 1 started_at_least 5"
ok "lower limit: the four running checks are not stopped" "[ \"\$(ls '$EVENTS/active' 2>/dev/null | wc -l | tr -d ' ')\" = 4 ] && [ -z \"\$(ls '$EVENTS'/done-* 2>/dev/null)\" ]"
: > "$EVENTS/go"
for p in $pids; do wait "$p" || true; done
ok "lower limit: all six checks finished" "wait_for 5 done_count_is 6"
maxc=$(sort -n "$EVENTS/counts" | tail -1)
ok "lower limit: the cap after lowering is never exceeded" "[ '$maxc' = 4 ]"
ok "lower limit: no tickets are left" "wait_for 5 no_tickets"
write_policy 4

echo "--- arrival order, waiting lines and the start line"
write_policy 1
fresh_events order
launch_check "$EVENTS/errA" -- "$T/bin/hold-cmd" A
ok "order: the first check starts at once" "wait_for 5 test -f '$EVENTS/started-A'"
ok "order: a check that starts at once prints nothing" "[ ! -s '$EVENTS/errA' ]"
launch_check "$EVENTS/errB" -- "$T/bin/hold-cmd" B
ok "order: the second check says it is waiting with position 2 and limit 1" "wait_for 5 file_has '$EVENTS/errB' 'with-check: waiting for a free check slot: position 2 in the queue, limit 1'"
ok "order: the waiting check has not started" "[ ! -e '$EVENTS/started-B' ]"
launch_check "$EVENTS/errC" -- "$T/bin/hold-cmd" C
ok "order: the third check says it is waiting with position 3 and limit 1" "wait_for 5 file_has '$EVENTS/errC' 'with-check: waiting for a free check slot: position 3 in the queue, limit 1'"
ok "order: the third check has not started" "[ ! -e '$EVENTS/started-C' ]"
: > "$EVENTS/release-A"
ok "order: the second check starts once the first ends" "wait_for 5 test -f '$EVENTS/started-B'"
ok "order: the second check prints one line when it starts" "file_has '$EVENTS/errB' 'with-check: starting check:'"
ok "order: the third check still waits while the second runs" "[ ! -e '$EVENTS/started-C' ]"
: > "$EVENTS/release-B"
ok "order: the third check starts after the second ends" "wait_for 5 test -f '$EVENTS/started-C'"
ok "order: the third check prints one line when it starts" "file_has '$EVENTS/errC' 'with-check: starting check:'"
: > "$EVENTS/release-C"
ok "order: the third check finishes" "wait_for 5 test -f '$EVENTS/ended-C'"
ok "order: no tickets are left" "wait_for 5 no_tickets"
ok "order: checks started in arrival order" "[ \"\$(tr '\n' ' ' < '$EVENTS/order')\" = 'A B C ' ]"

echo "--- wait timeout exits 75 and never runs the command"
write_policy 1
fresh_events timeout
launch_check "$EVENTS/errA" -- "$T/bin/hold-cmd" A
ok "timeout: the held check started" "wait_for 5 test -f '$EVENTS/started-A'"
rc=0
FACTORY_SF="$SF" FACTORY_CHECK_WAIT_MAX_MIN=0 FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" B >"$EVENTS/outB" 2>"$EVENTS/errB" || rc=$?
ok "timeout: the waiting run exits 75" "[ '$rc' = 75 ]"
ok "timeout: it prints a timeout message" "file_has '$EVENTS/errB' 'timeout waiting for a free check slot'"
ok "timeout: it never ran the command" "[ ! -e '$EVENTS/started-B' ]"
ok "timeout: it removed its own ticket" "[ \"\$(ls '$SF/state/checks'/*.json 2>/dev/null | wc -l | tr -d ' ')\" = 1 ]"
: > "$EVENTS/release-A"
wait_for 5 test -f "$EVENTS/ended-A"
wait_for 5 no_tickets

echo "--- many simultaneous starts with limit 1 never overlap"
write_policy 1
fresh_events many
pids=""
i=1
while [ "$i" -le 8 ]; do
  ( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.02 "$D/bin/with-check.sh" -- "$T/bin/cap-cmd" "m$i" ) >/dev/null 2>&1 &
  pids="$pids $!"
  i=$((i + 1))
done
ok "many starts: exactly one check starts first" "wait_for 5 active_is 1"
i=1
while [ "$i" -le 8 ]; do
  n=$(ls "$EVENTS/active" 2>/dev/null | head -1)
  ok "many starts: check $i runs with exactly one active check" "[ -n '$n' ] && active_is 1 && [ \"\$(ls '$EVENTS/active' 2>/dev/null | wc -l | tr -d ' ')\" = 1 ]"
  : > "$EVENTS/go-$n"
  if [ "$i" -lt 8 ]; then
    ok "many starts: the next check starts after check $i ends" "wait_for 5 active_other_than '$n' && active_is 1"
  else
    ok "many starts: the last check ends" "wait_for 5 active_is 0"
  fi
  i=$((i + 1))
done
for p in $pids; do wait "$p" || true; done
maxc=$(sort -n "$EVENTS/counts" | tail -1)
ok "many starts: no two checks overlapped under limit 1" "[ '$maxc' = 1 ]"
ok "many starts: all eight checks finished" "[ \"\$(ls '$EVENTS'/done-* 2>/dev/null | wc -l | tr -d ' ')\" = 8 ]"
ok "many starts: no tickets are left behind" "wait_for 5 no_tickets"

echo "--- killed waiter ticket is removed at the next poll"
write_policy 1
fresh_events killedwait
launch_check "$EVENTS/errA" -- "$T/bin/hold-cmd" A
ok "killed waiter: A started" "wait_for 5 test -f '$EVENTS/started-A'"
launch_check "$EVENTS/errB" -- "$T/bin/hold-cmd" B
ok "killed waiter: B is waiting" "wait_for 5 file_has '$EVENTS/errB' 'with-check: waiting for a free check slot'"
bpid=$LAST_BG
kill -KILL "$bpid" 2>/dev/null || true
wait "$bpid" 2>/dev/null || true
ok "killed waiter: B left a ticket before it was killed" "ticket_count_is 2"
launch_check "$EVENTS/errC" -- "$T/bin/hold-cmd" C
ok "killed waiter: C polls and removes B's ticket while A still runs" "wait_for 5 ticket_count_is 2"
ok "killed waiter: C is waiting behind A" "wait_for 5 file_has '$EVENTS/errC' 'with-check: waiting for a free check slot'"
: > "$EVENTS/release-A"
ok "killed waiter: C starts after A ends and B never ran" "wait_for 5 test -f '$EVENTS/started-C' && [ ! -e '$EVENTS/started-B' ]"
: > "$EVENTS/release-C"
wait_for 5 test -f "$EVENTS/ended-C"
wait_for 5 no_tickets

echo "--- killed runner without a child is released by the next poll"
write_policy 1
fresh_events deadrunner
sleep 0.05 &
dead_pid=$!
wait "$dead_pid" 2>/dev/null || true
printf '{"pid":%s,"start":"old start","exclusive":null,"at":"2026-01-01T00:00:00Z"}\n' "$dead_pid" > "$SF/state/checks/0000000001-$dead_pid-dead.json"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" D >/dev/null 2>"$EVENTS/errD" &
dpid=$!
ok "killed runner: a dead ticket without a child is removed and the next check starts" "wait_for 5 test -f '$EVENTS/started-D'"
: > "$EVENTS/release-D"
wait "$dpid" || true
wait_for 5 no_tickets

write_policy 1
fresh_events starting
sleep 0.05 &
dead_pid3=$!
wait "$dead_pid3" 2>/dev/null || true
printf '{"pid":%s,"start":"old start","exclusive":null,"at":"2026-01-01T00:00:00Z","startingAt":"%s"}\n' "$dead_pid3" "$(date -u +%FT%TZ)" > "$SF/state/checks/0000000001-$dead_pid3-starting.json"
launch_check "$EVENTS/errS" -- "$T/bin/hold-cmd" S
ok "starting ticket: a fresh starting marker keeps a ticket whose runner is dead" "wait_for 5 file_has '$EVENTS/errS' 'with-check: waiting for a free check slot'"
ok "starting ticket: the next check does not start while the starting marker is fresh" "[ ! -e '$EVENTS/started-S' ]"
ticket_tmp="$SF/state/checks/.update.$$"
old_iso=$(utc_ago 1 M)
jq --arg at "$old_iso" '.startingAt=$at' "$SF/state/checks/0000000001-$dead_pid3-starting.json" > "$ticket_tmp" && mv -f "$ticket_tmp" "$SF/state/checks/0000000001-$dead_pid3-starting.json"
ok "starting ticket: an old starting marker lets the next check start" "wait_for 5 test -f '$EVENTS/started-S'"
: > "$EVENTS/release-S"
wait "$LAST_BG" 2>/dev/null || true
wait_for 5 test -f "$EVENTS/ended-S"
wait_for 5 no_tickets

echo "--- a forked child waits for its ticket record and cannot run after the runner is killed"
write_policy 1
fresh_events startrace
REAL_PS=$(command -v ps)
cat > "$T/bin/ps" <<EOF
#!/bin/bash
if [ -n "\${SLOW_CHECK_PS_DIR:-}" ] && [ -e "\$SLOW_CHECK_PS_DIR/block" ] && grep -q '"startingAt"' "$SF/state/checks"/[0-9]*-*.json 2>/dev/null; then
  case " \$* " in
    *" -o lstart= "*)
      touch "\$SLOW_CHECK_PS_DIR/entered"
      while [ ! -e "\$SLOW_CHECK_PS_DIR/release" ]; do sleep 0.02; done;;
  esac
fi
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/bin/ps"
: > "$EVENTS/block"
FACTORY_SF="$SF" SLOW_CHECK_PS_DIR="$EVENTS" FACTORY_CHECK_POLL_SECONDS=0.05 \
  "$D/bin/with-check.sh" -- touch "$EVENTS/should-not-run" >/dev/null 2>"$EVENTS/race.err" &
racepid=$!
printf '%s\n' "$racepid" >> "$T/bgpids"
ok "startup race: the runner is blocked after the fork before it records the child" "wait_for 5 test -f '$EVENTS/entered'"
race_children=$(pgrep -P "$racepid" 2>/dev/null | tr '\n' ' ')
ok "startup race: the runner has a forked child waiting for its ticket record" "[ -n '$race_children' ]"
kill -KILL "$racepid" 2>/dev/null || true
wait "$racepid" 2>/dev/null || true
: > "$EVENTS/release"
race_children_gone() { local p; for p in $race_children; do kill -0 "$p" 2>/dev/null && return 1; done; return 0; }
ok "startup race: the forked child sees its runner gone and exits without running the command" "wait_for 5 race_children_gone && [ ! -e '$EVENTS/should-not-run' ]"
race_ticket=$(ls "$SF/state/checks"/*.json 2>/dev/null | head -1)
ok "startup race: the orphan ticket still has only its starting marker and no child group" "[ -n '$race_ticket' ] && jq -e 'has(\"startingAt\") and (.childPgid|not)' '$race_ticket' >/dev/null 2>&1"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_START_GRACE_SECONDS=0 \
  "$D/bin/with-check.sh" -- touch "$EVENTS/second-ran" >/dev/null 2>"$EVENTS/race2.err"
ok "startup race: a later check reclaims the stale starting ticket and runs" "[ -e '$EVENTS/second-ran' ] && wait_for 5 no_tickets"
rm -f "$T/bin/ps"

echo "--- killed runner with a live child keeps its place until the child ends"
write_policy 1
fresh_events killedchild
launch_check "$EVENTS/errA" -- "$T/bin/hold-cmd" A
ok "killed runner child: A started" "wait_for 5 test -f '$EVENTS/started-A'"
ticket_has_runner_child() { local f; f=$(ls "$SF/state/checks"/*.json 2>/dev/null | head -1); [ -n "$f" ] && jq -e '(.pid|type)=="number" and (.start|type)=="string" and (.exclusive==null) and (.at|type)=="string" and (.childPgid|type)=="number" and (.childStart|type)=="string"' "$f" >/dev/null 2>&1; }
ok "killed runner child: its ticket records runner and child group" "wait_for 5 ticket_has_runner_child"
ticket_a=$(ls "$SF/state/checks"/*.json 2>/dev/null | head -1)
apid=$LAST_BG
kill -KILL "$apid" 2>/dev/null || true
wait "$apid" 2>/dev/null || true
ok "killed runner child: the child still runs" "[ -n \"\$(cat '$EVENTS/pid-A' 2>/dev/null)\" ] && kill -0 \"\$(cat '$EVENTS/pid-A')\" 2>/dev/null"
launch_check "$EVENTS/errB" -- "$T/bin/hold-cmd" B
ok "killed runner child: B waits while A's child still runs" "wait_for 5 file_has '$EVENTS/errB' 'with-check: waiting for a free check slot'"
ok "killed runner child: A's ticket is kept while the child runs" "[ -f '$ticket_a' ] && jq -e '(.childPgid|type)==\"number\"' '$ticket_a' >/dev/null 2>&1"
: > "$EVENTS/release-A"
ok "killed runner child: B starts after A's child ends" "wait_for 5 test -f '$EVENTS/started-B'"
: > "$EVENTS/release-B"
wait_for 5 test -f "$EVENTS/ended-B"
wait_for 5 no_tickets

echo "--- a zombie-only process group counts as gone"
write_policy 1
fresh_events zombiegroup
set -m
sleep 30 &
zgroup_pid=$!
set +m
printf '%s\n' "$zgroup_pid" >> "$T/bgpids"
REAL_PS=$(command -v ps)
cat > "$T/bin/ps" <<EOF
#!/bin/bash
if [ -n "\${FAKE_PS_MODE:-}" ]; then
  case " \$* " in
    *" -eo pgid=,stat= "*)
      case "\$FAKE_PS_MODE" in
        zombie) printf '%s Z\n' "\$FAKE_PS_PGID"; exit 0;;
        mixed) printf '%s Z\n%s S\n' "\$FAKE_PS_PGID" "\$FAKE_PS_PGID"; exit 0;;
        fail) exit 1;;
        norow) printf '1 S\n'; exit 0;;
      esac;;
  esac
fi
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/bin/ps"
group_check() { # PGID
  ( FACTORY_READONLY=1 FACTORY_SF="$SF" . "$D/bin/lib.sh"; _factory_check_group_gone "$1" )
}
group_check_eperm() { # PGID: kill -0 is refused for an unreaped zombie on macOS
  ( FACTORY_READONLY=1 FACTORY_SF="$SF" . "$D/bin/lib.sh"
    kill() { printf 'kill: %s: Operation not permitted\n' "$*" >&2; return 1; }
    _factory_check_group_gone "$1" )
}
rc=0; group_check "$zgroup_pid" || rc=$?
ok "zombie group: a live process group counts as alive" "[ '$rc' = 1 ]"
rc=0; FAKE_PS_MODE=zombie FAKE_PS_PGID="$zgroup_pid" group_check "$zgroup_pid" || rc=$?
ok "zombie group: a group whose only member is a zombie counts as gone" "[ '$rc' = 0 ]"
rc=0; FAKE_PS_MODE=zombie FAKE_PS_PGID="$zgroup_pid" group_check_eperm "$zgroup_pid" || rc=$?
ok "zombie group: an unreaped zombie whose kill -0 is refused counts as gone" "[ '$rc' = 0 ]"
rc=0; FAKE_PS_MODE=mixed FAKE_PS_PGID="$zgroup_pid" group_check_eperm "$zgroup_pid" || rc=$?
ok "zombie group: a live member counts as alive when kill -0 is refused" "[ '$rc' = 1 ]"
rc=0; FAKE_PS_MODE=mixed FAKE_PS_PGID="$zgroup_pid" group_check "$zgroup_pid" || rc=$?
ok "zombie group: a group with a live member counts as alive" "[ '$rc' = 1 ]"
rc=0; FAKE_PS_MODE=fail FAKE_PS_PGID="$zgroup_pid" group_check "$zgroup_pid" || rc=$?
ok "zombie group: a failed ps keeps the group alive" "[ '$rc' = 1 ]"
rc=0; FAKE_PS_MODE=norow FAKE_PS_PGID="$zgroup_pid" group_check "$zgroup_pid" || rc=$?
ok "zombie group: ps output with no row for the group keeps it alive" "[ '$rc' = 1 ]"
kill "$zgroup_pid" 2>/dev/null || true
wait "$zgroup_pid" 2>/dev/null || true

fresh_events zombieticket
launch_check "$EVENTS/errZA" -- "$T/bin/hold-cmd" ZA
ok "zombie ticket: ZA started" "wait_for 5 test -f '$EVENTS/started-ZA'"
ok "zombie ticket: its ticket records the runner and child group" "wait_for 5 ticket_has_runner_child"
zticket=$(ls "$SF/state/checks"/*.json 2>/dev/null | head -1)
zpgid=$(jq -r .childPgid "$zticket" 2>/dev/null)
zrunner=$LAST_BG
kill -KILL "$zrunner" 2>/dev/null || true
wait "$zrunner" 2>/dev/null || true
ok "zombie ticket: the child group still runs while its runner is dead" "kill -0 '$zpgid' 2>/dev/null"
FAKE_PS_MODE=zombie FAKE_PS_PGID="$zpgid" FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 \
  "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" ZB >/dev/null 2>"$EVENTS/errZB" &
zbid=$!
printf '%s\n' "$zbid" >> "$T/bgpids"
ok "zombie ticket: the next check reclaims the slot when the group looks zombie-only" "wait_for 5 test -f '$EVENTS/started-ZB'"
ok "zombie ticket: the abandoned command never ended on its own" "[ ! -e '$EVENTS/ended-ZA' ]"
: > "$EVENTS/release-ZB"
wait "$zbid" 2>/dev/null || true
wait_for 5 test -f "$EVENTS/ended-ZB"
kill -KILL -- -"$zpgid" 2>/dev/null || true
wait_for 5 no_tickets
rm -f "$T/bin/ps"

echo "--- a check that exits leaving a background child keeps its slot until the child stops"
write_policy 1
fresh_events checkbg
( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_GROUP_GRACE_SECONDS=2 \
    "$D/bin/with-check.sh" -- bash -c 'trap "" TERM; sleep 40 >/dev/null 2>&1 & printf "%s\n" "$!" > "$1"; exit 0' _ "$EVENTS/bg.pid" \
    >/dev/null 2>"$EVENTS/bg.err"; printf '%s\n' "$?" > "$EVENTS/bg.rc" ) &
bgcheck=$!
printf '%s\n' "$bgcheck" >> "$T/bgpids"
ok "check background: the command exits leaving a TERM-ignoring child" "wait_for 5 test -s '$EVENTS/bg.pid'"
bgchild=$(cat "$EVENTS/bg.pid" 2>/dev/null || true)
printf '%s\n' "$bgchild" >> "$T/bgpids"
launch_check "$EVENTS/second.err" -- touch "$T/second-ran"
ok "check background: the next check waits while the leftover child runs" "wait_for 5 file_has '$EVENTS/second.err' 'with-check: waiting for a free check slot'"
ok "check background: the next check has not started" "[ ! -e '$T/second-ran' ]"
ok "check background: the first wrapper returns after stopping the leftover" "wait_for 8 test -f '$EVENTS/bg.rc'"
wait "$bgcheck" 2>/dev/null || true
ok "check background: the first wrapper exits 0" "[ \"\$(cat '$EVENTS/bg.rc' 2>/dev/null)\" = 0 ]"
ok "check background: the leftover child is stopped before the next check starts" "wait_for 5 pid_gone '$bgchild'"
ok "check background: the next check starts after the slot is freed" "wait_for 5 test -f '$T/second-ran'"
wait "$LAST_BG" 2>/dev/null || true
ok "check background: no check tickets are left" "wait_for 5 no_tickets"

echo "--- a check that exits leaving a child in a separate process group keeps its slot until it stops"
write_policy 1
fresh_events sepgbg
cat > "$T/bin/sepg-cmd" <<'EOF'
#!/bin/bash
pidfile=$1
trap '' TERM INT HUP
set -m
bash -c 'trap "" TERM INT HUP; while :; do sleep 0.05; done' &
printf '%s\n' "$!" > "$pidfile"
exit 0
EOF
chmod +x "$T/bin/sepg-cmd"
( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_GROUP_GRACE_SECONDS=2 \
    "$D/bin/with-check.sh" -- "$T/bin/sepg-cmd" "$EVENTS/sepg.pid" \
    >/dev/null 2>"$EVENTS/sepg.err"; printf '%s\n' "$?" > "$EVENTS/sepg.rc" ) &
sepgcheck=$!
printf '%s\n' "$sepgcheck" >> "$T/bgpids"
ok "separate group background: the command starts a TERM-ignoring child in its own group" "wait_for 5 test -s '$EVENTS/sepg.pid'"
sepgchild=$(cat "$EVENTS/sepg.pid" 2>/dev/null || true)
printf '%s\n' "$sepgchild" >> "$T/bgpids"
ok "separate group background: the child is its own group leader" "[ \"\$(LC_ALL=C ps -o pgid= -p '$sepgchild' 2>/dev/null | tr -d '[:space:]')\" = '$sepgchild' ]"
launch_check "$EVENTS/second-sepg.err" -- touch "$T/second-sepg-ran"
ok "separate group background: the next check waits while the leftover child runs" "wait_for 5 file_has '$EVENTS/second-sepg.err' 'with-check: waiting for a free check slot'"
ok "separate group background: the next check has not started" "[ ! -e '$T/second-sepg-ran' ]"
ok "separate group background: the first wrapper returns after stopping the leftover" "wait_for 10 test -f '$EVENTS/sepg.rc'"
wait "$sepgcheck" 2>/dev/null || true
ok "separate group background: the first wrapper exits 0" "[ \"\$(cat '$EVENTS/sepg.rc' 2>/dev/null)\" = 0 ]"
ok "separate group background: the leftover child is stopped before the next check starts" "wait_for 5 pid_gone '$sepgchild'"
ok "separate group background: the next check starts after the slot is freed" "wait_for 5 test -f '$T/second-sepg-ran'"
wait "$LAST_BG" 2>/dev/null || true
ok "separate group background: no check tickets are left" "wait_for 5 no_tickets"

echo "--- a tracked group keeps its first start time and a reused group number is never signalled"
write_policy 1
fresh_events reusedgroup
set -m
sleep 30 &
unrel=$!
set +m
printf '%s\n' "$unrel" >> "$T/bgpids"
unrel_pgid=$(LC_ALL=C ps -o pgid= -p "$unrel" 2>/dev/null | tr -d '[:space:]')
ok "reused group: the unrelated background process is its own group leader" "[ -n '$unrel_pgid' ] && [ '$unrel_pgid' = '$unrel' ]"
REAL_PS=$(command -v ps)
cat > "$T/bin/ps" <<EOF
#!/bin/bash
is_tree=0 is_lstart=0 target="" prev=""
for a in "\$@"; do
  [ "\$a" = "pid=,ppid=,pgid=" ] && is_tree=1
  [ "\$a" = "lstart=" ] && is_lstart=1
  [ "\$prev" = "-p" ] && target=\$a
  prev=\$a
done
if [ "\$is_lstart" = 1 ] && [ "\$target" = "$unrel" ]; then
  if [ ! -e "\$FAKE_REUSE_SWITCH" ]; then
    printf 'Thu Jan  1 00:00:00 1970\n'
  else
    exec "$REAL_PS" "\$@"
  fi
  exit 0
fi
if [ "\$is_tree" = 1 ]; then
  "$REAL_PS" "\$@"
  childpgid=\$(jq -r 'select(.childPgid|type=="number") | .childPgid' "$SF/state/checks"/*.json 2>/dev/null | head -1)
  if [ -n "\$childpgid" ] && [ -n "\$FAKE_REUSE_PGID" ]; then
    printf '%s %s %s\n' "$unrel" "\$childpgid" "\$FAKE_REUSE_PGID"
  fi
  exit 0
fi
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/bin/ps"
(
  FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_GROUP_GRACE_SECONDS=1 \
    FAKE_REUSE_SWITCH="$EVENTS/reuse.switch" FAKE_REUSE_PGID="$unrel_pgid" \
    "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" R >/dev/null 2>"$EVENTS/reuse.err"
) &
reusecheck=$!
printf '%s\n' "$reusecheck" >> "$T/bgpids"
ok "reused group: the check started" "wait_for 5 test -f '$EVENTS/started-R'"
ticket_has_reused_start() {
  local f
  f=$(ls "$SF/state/checks"/*.json 2>/dev/null | head -1)
  [ -n "$f" ] && jq -e --argjson pg "$unrel_pgid" \
    '(.extraGroups // []) | any(.[]; .pgid == $pg and .start == "Thu Jan  1 00:00:00 1970")' "$f" >/dev/null 2>&1
}
ok "reused group: the tracked group is recorded with its first start time" "wait_for 5 ticket_has_reused_start"
: > "$EVENTS/reuse.switch"
: > "$EVENTS/release-R"
wait "$reusecheck" 2>/dev/null || true
ok "reused group: the check ends and leaves no ticket" "wait_for 5 test -f '$EVENTS/ended-R' && wait_for 5 no_tickets"
ok "reused group: the unrelated process group with the reused number was not signalled" "kill -0 '$unrel' 2>/dev/null"
kill -KILL -- -"$unrel" 2>/dev/null || kill -KILL "$unrel" 2>/dev/null || true
wait "$unrel" 2>/dev/null || true
rm -f "$T/bin/ps"

echo "--- a signal during the leftover grace period kills the leftover group before freeing the slot"
write_policy 1
fresh_events siggrace
cat > "$T/bin/grace-cmd" <<'EOF'
#!/bin/bash
pidfile=$1 termfile=$2
( trap 'printf term > "$termfile"' TERM; while :; do sleep 0.2; done ) &
printf '%s\n' "$!" > "$pidfile"
exit 0
EOF
chmod +x "$T/bin/grace-cmd"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_GROUP_GRACE_SECONDS=30 \
  "$D/bin/with-check.sh" -- "$T/bin/grace-cmd" "$EVENTS/grace.pid" "$EVENTS/grace.term" \
  >/dev/null 2>"$EVENTS/grace.err" &
grpid=$!
printf '%s\n' "$grpid" >> "$T/bgpids"
ok "leftover signal: the command exits leaving a TERM-catching leftover child" "wait_for 5 test -s '$EVENTS/grace.pid'"
grchild=$(cat "$EVENTS/grace.pid" 2>/dev/null || true)
printf '%s\n' "$grchild" >> "$T/bgpids"
ok "leftover signal: the wrapper sends TERM and enters the leftover grace period" "wait_for 5 test -f '$EVENTS/grace.term'"
kill -TERM "$grpid" 2>/dev/null || true
wait_bg "$grpid"; rc=$WAIT_RC
ok "leftover signal: the wrapper exits 143" "[ '$rc' = 143 ]"
ok "leftover signal: the leftover group is killed rather than left running" "wait_for 5 pid_gone '$grchild'"
ok "leftover signal: the slot is freed only after the group is gone" "wait_for 5 no_tickets"

echo "--- a reused pid shown by another start time is dead"
write_policy 1
fresh_events reused
sleep 30 &
live_pid=$!
printf '%s\n' "$live_pid" >> "$T/bgpids"
printf '{"pid":%s,"start":"Thu Jan  1 00:00:00 1970","exclusive":null,"at":"2026-01-01T00:00:00Z"}\n' "$live_pid" > "$SF/state/checks/0000000001-$live_pid-reused.json"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" R >/dev/null 2>"$EVENTS/errR" &
rpid=$!
ok "reused pid: a ticket whose pid has another start time is removed" "wait_for 5 test -f '$EVENTS/started-R'"
: > "$EVENTS/release-R"
wait "$rpid" || true
wait_for 5 no_tickets
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true

echo "--- an unreadable ticket counts as live until the pid in its name is gone"
write_policy 1
fresh_events unreadable
sleep 30 &
alive_pid=$!
printf '%s\n' "$alive_pid" >> "$T/bgpids"
printf 'not json\n' > "$SF/state/checks/0000000001-$alive_pid-bad.json"
launch_check "$EVENTS/errU" -- "$T/bin/hold-cmd" U
ok "unreadable ticket: a waiter waits while the pid in its name is alive" "wait_for 5 file_has '$EVENTS/errU' 'with-check: waiting for a free check slot'"
ok "unreadable ticket: the waiter has not started" "[ ! -e '$EVENTS/started-U' ]"
rm -f "$SF/state/checks/0000000001-$alive_pid-bad.json"
ok "unreadable ticket: the waiter starts once the file is gone" "wait_for 5 test -f '$EVENTS/started-U'"
: > "$EVENTS/release-U"
wait_for 5 test -f "$EVENTS/ended-U"
wait_for 5 no_tickets
kill "$alive_pid" 2>/dev/null || true
wait "$alive_pid" 2>/dev/null || true
sleep 0.05 &
dead_pid2=$!
wait "$dead_pid2" 2>/dev/null || true
printf 'broken\n' > "$SF/state/checks/0000000001-$dead_pid2-bad.json"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- "$T/bin/hold-cmd" U2 >/dev/null 2>"$EVENTS/errU2" &
up2=$!
ok "unreadable ticket: one whose filename pid is gone is removed" "wait_for 5 test -f '$EVENTS/started-U2'"
: > "$EVENTS/release-U2"
wait "$up2" || true
wait_for 5 no_tickets

echo "--- lock.sh with: live holder, waiting line, show, show-dir and release"
write_policy 1
fresh_events locklive
start_lock_with() { # WAITMIN NAME ERR CMD...
  local waitmin=$1 name=$2 err=$3; shift 3
  set -m
  FACTORY_SF="$SF" "$D/bin/lock.sh" with "$name" "$waitmin" -- "$@" >/dev/null 2>"$err" &
  LAST_LOCK_PID=$!
  set +m
  printf '%s\n' "$LAST_LOCK_PID" >> "$T/bgpids"
}
start_lock_with 2 e2e "$EVENTS/lock1.err" "$T/bin/hold-cmd" L1
holder1=$LAST_LOCK_PID
ok "live holder: lock.sh with runs its command" "wait_for 5 test -f '$EVENTS/started-L1'"
ok "live holder: owner.json records holder pid, start time and process group" "jq -e --argjson p '$LAST_LOCK_PID' '.holderPid==\$p and (.holderStart|type)==\"string\" and (.holderStart|length)>0 and (.holderPgid|type)==\"number\" and .holderPgid>0' '$SF/state/locks/e2e/owner.json' >/dev/null 2>&1"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "live holder: another holder cannot acquire the lock" "[ '$rc' = 1 ]"
show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null); rc=$?
ok "live holder: show reports the live holder" "[ '$rc' = 0 ] && [ '$show_out' = 'pid$LAST_LOCK_PID' ]"
showdir_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show-dir e2e 2>/dev/null); rc=$?
ok "live holder: show-dir reports the live holder" "[ '$rc' = 0 ] && [ '$showdir_out' = 'pid$LAST_LOCK_PID' ]"
jq '.since="2000-01-01T00:00:00Z"' "$SF/state/locks/e2e/owner.json" > "$SF/state/locks/e2e/owner.json.tmp" &&
  mv "$SF/state/locks/e2e/owner.json.tmp" "$SF/state/locks/e2e/owner.json"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "live holder: an aged lock with a live holder is still held by show" "[ '$rc' = 0 ] && [ '$show_out' = 'pid$LAST_LOCK_PID' ]"
rc=0; showdir_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show-dir e2e 2>/dev/null) || rc=$?
ok "live holder: an aged lock with a live holder is still held by show-dir" "[ '$rc' = 0 ] && [ '$showdir_out' = 'pid$LAST_LOCK_PID' ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "live holder: an aged lock with a live holder cannot be taken over" "[ '$rc' = 1 ] && [ \"\$(jq -r .owner '$SF/state/locks/e2e/owner.json')\" = 'pid$LAST_LOCK_PID' ]"
set -m
FACTORY_SF="$SF" "$D/bin/lock.sh" with e2e 1 -- touch "$T/waiter-ran" >/dev/null 2>"$EVENTS/lockwait.err" &
lock_waiter=$!
set +m
printf '%s\n' "$lock_waiter" >> "$T/bgpids"
ok "live holder: a waiting lock.sh with prints a waiting line" "wait_for 5 file_has '$EVENTS/lockwait.err' 'waiting for e2e'"
ok "live holder: the waiting lock.sh with has not run its command" "[ ! -e '$T/waiter-ran' ]"
: > "$EVENTS/release-L1"
ok "live holder: the holder exits after its command" "wait_for 5 test -f '$EVENTS/ended-L1'"
wait "$holder1" || true
ok "live holder: the waiter takes the lock and runs its command" "wait_for 5 test -f '$T/waiter-ran'"
wait "$lock_waiter" || true
ok "live holder: the lock is released after the waiter" "[ ! -d '$SF/state/locks/e2e' ]"

echo "--- lock.sh with: a dead holder and dead process group are taken over at once"
write_policy 1
fresh_events lockdead
start_lock_with 2 e2e "$EVENTS/lock2.err" "$T/bin/hold-cmd" L2
ok "dead holder: lock.sh with starts its command" "wait_for 5 test -f '$EVENTS/started-L2'"
holder_pid=$LAST_LOCK_PID
holder_group=$(jq -r .holderPgid "$SF/state/locks/e2e/owner.json" 2>/dev/null)
child_pid=$(cat "$EVENTS/pid-L2" 2>/dev/null || true)
kill -KILL "$holder_pid" 2>/dev/null || true
wait "$holder_pid" 2>/dev/null || true
ok "dead holder: the holder process is gone while its child group still runs" "! kill -0 '$holder_pid' 2>/dev/null && kill -0 '$child_pid' 2>/dev/null"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "dead holder: a live child group still keeps the lock" "[ '$rc' = 1 ] && [ -d '$SF/state/locks/e2e' ]"
kill -KILL -- -"$holder_group" 2>/dev/null || kill -KILL "$child_pid" 2>/dev/null || true
ok "dead holder: the process group is gone" "wait_for 5 group_gone '$holder_group'"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "dead holder: show reports the lock as not held" "[ '$rc' = 1 ] && [ -z '$show_out' ]"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show-dir e2e 2>/dev/null) || rc=$?
ok "dead holder: show-dir reports the lock as not held" "[ '$rc' = 1 ] && [ -z '$show_out' ]"
mkdir -p "$SF/logs"; : > "$SF/logs/factory.jsonl"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e new-holder >/dev/null 2>&1 || rc=$?
ok "dead holder: a new holder takes the lock over at once" "[ '$rc' = 0 ] && [ -f '$SF/state/locks/e2e/owner.json' ] && [ \"\$(jq -r .owner '$SF/state/locks/e2e/owner.json')\" = new-holder ]"
ok "dead holder: the takeover is logged as a dead lock" "grep -q 'dead lock e2e' '$SF/logs/factory.jsonl'"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e new-holder >/dev/null 2>&1 || true

echo "--- lock.sh with runs its command in its own process group, not the caller's"
write_policy 1
fresh_events lockdirect
caller_group=$(LC_ALL=C ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]')
FACTORY_SF="$SF" "$D/bin/lock.sh" with e2e 2 -- "$T/bin/hold-cmd" L4 >/dev/null 2>"$EVENTS/lock4.err" &
lock4_pid=$!
printf '%s\n' "$lock4_pid" >> "$T/bgpids"
ok "direct holder: lock.sh with runs its command" "wait_for 5 test -f '$EVENTS/started-L4'"
holder_group=$(jq -r .holderPgid "$SF/state/locks/e2e/owner.json" 2>/dev/null)
child_pid=$(cat "$EVENTS/pid-L4" 2>/dev/null || true)
ok "direct holder: holder group is the command's own group, not the caller's group" "[ -n '$holder_group' ] && [ '$holder_group' != '$caller_group' ] && [ '$holder_group' = '$child_pid' ]"
kill -KILL "$lock4_pid" 2>/dev/null || true
wait "$lock4_pid" 2>/dev/null || true
kill -KILL -- -"$holder_group" 2>/dev/null || kill -KILL "$child_pid" 2>/dev/null || true
ok "direct holder: the command group is gone while the caller lives" "wait_for 5 group_gone '$holder_group' && kill -0 '$$' 2>/dev/null"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "direct holder: show reports the dead lock as not held while the caller lives" "[ '$rc' = 1 ] && [ -z '$show_out' ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e direct-new-holder >/dev/null 2>&1 || rc=$?
ok "direct holder: a new holder takes the dead lock over at once" "[ '$rc' = 0 ] && [ \"\$(jq -r .owner '$SF/state/locks/e2e/owner.json')\" = direct-new-holder ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e direct-new-holder >/dev/null 2>&1 || true

echo "--- lock.sh with records no caller group before the command starts"
write_policy 1
fresh_events lockstartrace
REAL_PS=$(command -v ps)
cat > "$T/bin/ps" <<EOF
#!/bin/bash
if [ -n "\${LOCK_SLOW_PS_DIR:-}" ] && [ -e "\$LOCK_SLOW_PS_DIR/block" ]; then
  case " \$* " in
    *" -o lstart= "*)
      if [ -f "$SF/state/locks/e2e/owner.json" ] && ! grep -q '"holderPgid"' "$SF/state/locks/e2e/owner.json" 2>/dev/null; then
        touch "\$LOCK_SLOW_PS_DIR/entered"
        while [ ! -e "\$LOCK_SLOW_PS_DIR/release" ]; do sleep 0.02; done
      fi;;
  esac
fi
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/bin/ps"
: > "$EVENTS/block"
set -m
FACTORY_SF="$SF" LOCK_SLOW_PS_DIR="$EVENTS" "$D/bin/lock.sh" with e2e 2 -- touch "$EVENTS/should-not-run" >/dev/null 2>"$EVENTS/lockrace.err" &
lockrace=$!
set +m
printf '%s\n' "$lockrace" >> "$T/bgpids"
ok "startup lock: the holder is blocked after acquire and before recording the command group" "wait_for 5 test -f '$EVENTS/entered'"
ok "startup lock: initial owner.json records the holder pid and no process group" "jq -e --argjson p '$lockrace' '.holderPid==\$p and (has(\"holderPgid\")|not) and (has(\"pgid\")|not)' '$SF/state/locks/e2e/owner.json' >/dev/null 2>&1"
lockrace_children=$(pgrep -P "$lockrace" 2>/dev/null | tr '\n' ' ')
kill -KILL "$lockrace" 2>/dev/null || true
wait "$lockrace" 2>/dev/null || true
: > "$EVENTS/release"
lockrace_children_gone() { local p; for p in $lockrace_children; do kill -0 "$p" 2>/dev/null && return 1; done; return 0; }
ok "startup lock: the startup child exits without running the command" "wait_for 5 lockrace_children_gone && [ ! -e '$EVENTS/should-not-run' ]"
jq '.since="2000-01-01T00:00:00Z"' "$SF/state/locks/e2e/owner.json" > "$SF/state/locks/e2e/owner.json.tmp" &&
  mv "$SF/state/locks/e2e/owner.json.tmp" "$SF/state/locks/e2e/owner.json"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "startup lock: an aged dead holder with no recorded group is not held" "[ '$rc' = 1 ] && [ -z '$show_out' ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e new-holder >/dev/null 2>&1 || rc=$?
ok "startup lock: a new holder takes it over at once while the caller lives" "[ '$rc' = 0 ] && kill -0 '$$' 2>/dev/null && [ \"\$(jq -r .owner '$SF/state/locks/e2e/owner.json')\" = new-holder ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e new-holder >/dev/null 2>&1 || true
rm -f "$T/bin/ps"

echo "--- lock.sh with does not start its command when recording the command group fails"
write_policy 1
fresh_events lockownerfail
REAL_PS2=$(command -v ps)
REAL_MV=$(command -v mv)
cat > "$T/bin/ps" <<EOF
#!/bin/bash
if [ -n "\${LOCK_SLOW_PS_DIR:-}" ] && [ -e "\$LOCK_SLOW_PS_DIR/block" ]; then
  case " \$* " in
    *" -o lstart= "*)
      if [ -f "$SF/state/locks/e2e/owner.json" ] && ! grep -q '"holderPgid"' "$SF/state/locks/e2e/owner.json" 2>/dev/null; then
        touch "\$LOCK_SLOW_PS_DIR/entered"
        while [ ! -e "\$LOCK_SLOW_PS_DIR/release" ]; do sleep 0.02; done
      fi;;
  esac
fi
exec "$REAL_PS2" "\$@"
EOF
cat > "$T/bin/mv" <<EOF
#!/bin/bash
if [ -n "\${LOCK_FAIL_MV_DIR:-}" ] && [ -e "\$LOCK_FAIL_MV_DIR/fail-owner" ]; then
  case " \$* " in
    *"owner.json"*) echo "mv: write failed" >&2; exit 1;;
  esac
fi
exec "$REAL_MV" "\$@"
EOF
chmod +x "$T/bin/ps" "$T/bin/mv"
: > "$EVENTS/block"
set -m
FACTORY_SF="$SF" LOCK_SLOW_PS_DIR="$EVENTS" LOCK_FAIL_MV_DIR="$EVENTS" \
  "$D/bin/lock.sh" with e2e 2 -- touch "$EVENTS/should-not-run" >/dev/null 2>"$EVENTS/lockownerfail.err" &
ownerfail_pid=$!
set +m
printf '%s\n' "$ownerfail_pid" >> "$T/bgpids"
ok "owner write failure: lock.sh with reaches the command group recording" "wait_for 5 test -f '$EVENTS/entered'"
: > "$EVENTS/fail-owner"
: > "$EVENTS/release"
wait_bg "$ownerfail_pid"; rc=$WAIT_RC
ok "owner write failure: lock.sh with exits nonzero without starting the command" "[ '$rc' != 0 ] && [ ! -e '$EVENTS/should-not-run' ]"
ok "owner write failure: the lock is released and no child is left" "[ ! -d '$SF/state/locks/e2e' ] && wait_for 5 no_tickets"
rm -f "$T/bin/ps" "$T/bin/mv"

echo "--- a command that leaves a background child does not hang lock.sh with"
write_policy 1
fresh_events lockbg
( FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 \
    "$D/bin/with-lock.sh" e2e -- bash -c 'sleep 40 >/dev/null 2>&1 & printf "%s\n" "$!" > "$1"; exit 0' _ "$EVENTS/bg.pid" \
    >/dev/null 2>"$EVENTS/bg.err"; printf '%s\n' "$?" > "$EVENTS/bg.rc" ) &
bgwrap=$!
printf '%s\n' "$bgwrap" >> "$T/bgpids"
ok "leftover background: the command exits and leaves a child running" "wait_for 5 test -s '$EVENTS/bg.pid'"
bgchild=$(cat "$EVENTS/bg.pid" 2>/dev/null || true)
printf '%s\n' "$bgchild" >> "$T/bgpids"
ok "leftover background: the wrapper returns after the command exits" "wait_for 5 test -f '$EVENTS/bg.rc'"
wait "$bgwrap" 2>/dev/null || true
ok "leftover background: the wrapper exits 0" "[ \"\$(cat '$EVENTS/bg.rc' 2>/dev/null)\" = 0 ]"
ok "leftover background: the leftover child is stopped" "wait_for 5 pid_gone '$bgchild'"
ok "leftover background: the e2e lock is released" "wait_for 5 [ ! -d '$SF/state/locks/e2e' ]"
ok "leftover background: no check ticket is left" "wait_for 5 no_tickets"

fresh_events lockbgterm
( FACTORY_SF="$SF" FACTORY_LOCK_GROUP_GRACE_SECONDS=1 \
    "$D/bin/lock.sh" with e2e 2 -- bash -c 'trap "" TERM; sleep 40 >/dev/null 2>&1 & printf "%s\n" "$!" > "$1"; exit 0' _ "$EVENTS/bg.pid" \
    >/dev/null 2>"$EVENTS/bg.err"; printf '%s\n' "$?" > "$EVENTS/bg.rc" ) &
bgwrap=$!
printf '%s\n' "$bgwrap" >> "$T/bgpids"
ok "leftover background: a TERM-ignoring child is left running when the command exits" "wait_for 5 test -s '$EVENTS/bg.pid'"
bgchild=$(cat "$EVENTS/bg.pid" 2>/dev/null || true)
printf '%s\n' "$bgchild" >> "$T/bgpids"
ok "leftover background: the direct holder returns after TERM and KILL" "wait_for 5 test -f '$EVENTS/bg.rc'"
wait "$bgwrap" 2>/dev/null || true
ok "leftover background: the direct holder exits 0" "[ \"\$(cat '$EVENTS/bg.rc' 2>/dev/null)\" = 0 ]"
ok "leftover background: the TERM-ignoring child is stopped" "wait_for 5 pid_gone '$bgchild'"
ok "leftover background: the direct holder releases the lock" "wait_for 5 [ ! -d '$SF/state/locks/e2e' ]"

echo "--- a lock without holder fields keeps the age and ownerless rules"
write_policy 1
mkdir -p "$SF/state/locks/e2e"
printf '{"owner":"old-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/e2e/owner.json"
out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null); rc=$?
ok "old lock: show reports a fresh owner.json without holder fields" "[ '$rc' = 0 ] && [ '$out' = old-holder ]"
out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show-dir e2e 2>/dev/null); rc=$?
ok "old lock: show-dir reports a fresh owner.json without holder fields" "[ '$rc' = 0 ] && [ '$out' = old-holder ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "old lock: a fresh lock without holder fields still blocks another holder" "[ '$rc' = 1 ]"
printf '{"owner":"old-holder","since":"2000-01-01T00:00:00Z"}\n' > "$SF/state/locks/e2e/owner.json"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e >/dev/null 2>&1 || rc=$?
ok "old lock: an old lock without holder fields reports not held" "[ '$rc' = 1 ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "old lock: an old lock without holder fields is taken over as stale" "[ '$rc' = 0 ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e other >/dev/null 2>&1 || true
rm -rf "$SF/state/locks/e2e"
mkdir -p "$SF/state/locks/e2e"
out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null); rc=$?
ok "old lock: a fresh ownerless directory reports unknown and held" "[ '$rc' = 0 ] && [ '$out' = unknown ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "old lock: a fresh ownerless directory blocks another holder" "[ '$rc' = 1 ]"
touch -t 202001010000 "$SF/state/locks/e2e"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e >/dev/null 2>&1 || rc=$?
ok "old lock: an old ownerless directory reports not held" "[ '$rc' = 1 ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "old lock: an old ownerless directory is taken over" "[ '$rc' = 0 ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e other >/dev/null 2>&1 || true

echo "--- lock.sh with exit releases only a lock it still owns"
write_policy 1
fresh_events lockown
start_lock_with 2 e2e "$EVENTS/lock3.err" "$T/bin/hold-cmd" L3
ok "own release: lock.sh with started" "wait_for 5 test -f '$EVENTS/started-L3'"
printf '{"owner":"another-owner","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/e2e/owner.json"
: > "$EVENTS/release-L3"
wait_for 5 test -f "$EVENTS/ended-L3"
wait "$LAST_LOCK_PID" 2>/dev/null || true
ok "own release: exiting does not remove another owner's lock" "[ -d '$SF/state/locks/e2e' ] && [ \"\$(jq -r .owner '$SF/state/locks/e2e/owner.json')\" = another-owner ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e another-owner >/dev/null 2>&1 || true

echo "--- e2e runs count toward the limit and run one at a time"
write_policy 1
fresh_events e2ecount
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" E1 >/dev/null 2>"$EVENTS/e1.err" &
e1pid=$!
printf '%s\n' "$e1pid" >> "$T/bgpids"
ok "e2e count: the e2e run starts and holds the e2e lock" "wait_for 5 test -f '$EVENTS/started-E1' && [ -d '$SF/state/locks/e2e' ]"
launch_check "$EVENTS/n1.err" -- "$T/bin/hold-cmd" N1
ok "e2e count: a normal check waits behind the running e2e run at limit 1" "wait_for 5 file_has '$EVENTS/n1.err' 'with-check: waiting for a free check slot: position 2 in the queue, limit 1'"
ok "e2e count: the normal check has not started" "[ ! -e '$EVENTS/started-N1' ]"
: > "$EVENTS/release-E1"
ok "e2e count: the normal check starts after the e2e run ends" "wait_for 5 test -f '$EVENTS/started-N1' && [ ! -d '$SF/state/locks/e2e' ]"
: > "$EVENTS/release-N1"
wait "$e1pid" || true
wait_for 5 test -f "$EVENTS/ended-N1"
wait_for 5 no_tickets

echo "--- an unrelated check passes a waiting e2e run"
write_policy 4
fresh_events e2ewait
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" F1 >/dev/null 2>"$EVENTS/f1.err" &
f1pid=$!
printf '%s\n' "$f1pid" >> "$T/bgpids"
ok "e2e wait: the first e2e run starts" "wait_for 5 test -f '$EVENTS/started-F1'"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" F2 >/dev/null 2>"$EVENTS/f2.err" &
f2pid=$!
printf '%s\n' "$f2pid" >> "$T/bgpids"
ok "e2e wait: the second e2e run waits for the e2e lock" "wait_for 5 file_has '$EVENTS/f2.err' 'lock: waiting for e2e'"
ok "e2e wait: the second e2e run takes no check ticket while it waits for the lock" "ticket_count_is 1"
ok "e2e wait: the second e2e run has not started" "[ ! -e '$EVENTS/started-F2' ]"
launch_check "$EVENTS/nf.err" -- "$T/bin/hold-cmd" NF
ok "e2e wait: a later normal check starts while the second e2e waits" "wait_for 5 test -f '$EVENTS/started-NF'"
ok "e2e wait: the first e2e run still holds the lock while the normal check runs" "[ -d '$SF/state/locks/e2e' ] && [ ! -e '$EVENTS/started-F2' ]"
: > "$EVENTS/release-NF"
wait_for 5 test -f "$EVENTS/ended-NF"
: > "$EVENTS/release-F1"
ok "e2e wait: the second e2e run starts after the first ends" "wait_for 5 test -f '$EVENTS/started-F2'"
ok "e2e wait: the runs and the passing normal check started in queue order" "[ \"\$(tr '\n' ' ' < '$EVENTS/order')\" = 'F1 NF F2 ' ]"
: > "$EVENTS/release-F2"
wait "$f1pid" || true
wait "$f2pid" || true
wait_for 5 test -f "$EVENTS/ended-F2"
wait_for 5 no_tickets

echo "--- waiting e2e runs keep their arrival order and print positions"
write_policy 1
fresh_events e2eorder
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" O1 >/dev/null 2>"$EVENTS/o1.err" &
o1pid=$!
printf '%s\n' "$o1pid" >> "$T/bgpids"
ok "e2e order: the first run starts and holds the e2e lock" "wait_for 5 test -f '$EVENTS/started-O1' && [ -d '$SF/state/locks/e2e' ]"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" O2 >/dev/null 2>"$EVENTS/o2.err" &
o2pid=$!
printf '%s\n' "$o2pid" >> "$T/bgpids"
ok "e2e order: the second run waits at position 2 with limit 1" "wait_for 5 file_has '$EVENTS/o2.err' 'lock: waiting for e2e: position 2 in the queue, limit 1'"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" O3 >/dev/null 2>"$EVENTS/o3.err" &
o3pid=$!
printf '%s\n' "$o3pid" >> "$T/bgpids"
ok "e2e order: the third run waits at position 3 with limit 1" "wait_for 5 file_has '$EVENTS/o3.err' 'lock: waiting for e2e: position 3 in the queue, limit 1'"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" O4 >/dev/null 2>"$EVENTS/o4.err" &
o4pid=$!
printf '%s\n' "$o4pid" >> "$T/bgpids"
ok "e2e order: the fourth run waits at position 4 with limit 1" "wait_for 5 file_has '$EVENTS/o4.err' 'lock: waiting for e2e: position 4 in the queue, limit 1'"
ok "e2e order: waiting e2e runs take no check ticket" "ticket_count_is 1"
: > "$EVENTS/release-O1"
ok "e2e order: the second run starts after the first ends" "wait_for 5 test -f '$EVENTS/started-O2'"
: > "$EVENTS/release-O2"
ok "e2e order: the third run starts after the second ends" "wait_for 5 test -f '$EVENTS/started-O3'"
: > "$EVENTS/release-O3"
ok "e2e order: the fourth run starts after the third ends" "wait_for 5 test -f '$EVENTS/started-O4'"
: > "$EVENTS/release-O4"
wait "$o1pid" || true
wait "$o2pid" || true
wait "$o3pid" || true
wait "$o4pid" || true
ok "e2e order: the runs started in arrival order" "[ \"\$(tr '\n' ' ' < '$EVENTS/order')\" = 'O1 O2 O3 O4 ' ]"
ok "e2e order: the last run ends and leaves no lock or ticket" "wait_for 5 test -f '$EVENTS/ended-O4' && wait_for 5 [ ! -d '$SF/state/locks/e2e' ] && wait_for 5 no_tickets"

echo "--- an e2e lock stays held while its actual command group runs"
write_policy 1
fresh_events e2egroup
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" G1 >/dev/null 2>"$EVENTS/g1.err" &
g1pid=$!
printf '%s\n' "$g1pid" >> "$T/bgpids"
ok "e2e group: the e2e run starts and holds the e2e lock" "wait_for 5 test -f '$EVENTS/started-G1' && [ -d '$SF/state/locks/e2e' ]"
g1cmd=$(cat "$EVENTS/pid-G1" 2>/dev/null || true)
g1wc=$(jq -r '(.runnerPid // .pid)|tostring' "$SF/state/checks"/*.json 2>/dev/null | head -1)
ok "e2e group: the lock owner records the command group, not the check wrapper group" "[ -n '$g1cmd' ] && [ -n '$g1wc' ] && [ '$g1cmd' != '$g1wc' ] && [ \"\$(jq -r .holderPgid '$SF/state/locks/e2e/owner.json')\" = '$g1cmd' ]"
kill -KILL "$g1pid" "$g1wc" 2>/dev/null || true
wait "$g1pid" 2>/dev/null || true
ok "e2e group: the command still runs after both wrappers are killed" "kill -0 '$g1cmd' 2>/dev/null"
rc=0; show_out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "e2e group: show still reports the lock held while the command runs" "[ '$rc' = 0 ] && [ -n '$show_out' ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "e2e group: another holder cannot take the lock while the command runs" "[ '$rc' = 1 ]"
kill -KILL -- -"$g1cmd" 2>/dev/null || kill -KILL "$g1cmd" 2>/dev/null || true
ok "e2e group: the command group ends" "wait_for 5 group_gone '$g1cmd'"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e >/dev/null 2>&1 || rc=$?
ok "e2e group: show reports the lock not held once the command group is gone" "[ '$rc' = 1 ]"
rc=0; FACTORY_SF="$SF" "$D/bin/lock.sh" acquire e2e other >/dev/null 2>&1 || rc=$?
ok "e2e group: a new holder takes the dead e2e lock over" "[ '$rc' = 0 ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e other >/dev/null 2>&1 || true
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- true >/dev/null 2>&1 || true
ok "e2e group: the killed wrapper's check ticket is cleaned up" "wait_for 5 no_tickets"

echo "--- an e2e run waiting for the install lock takes no check slot"
write_policy 1
fresh_events e2einstall
mkdir -p "$SF/state/locks/install"
printf '{"owner":"installer","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/install/owner.json"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 "$D/bin/with-lock.sh" e2e -- "$T/bin/hold-cmd" EI >/dev/null 2>"$EVENTS/ei.err" &
eipid=$!
printf '%s\n' "$eipid" >> "$T/bgpids"
ok "e2e install wait: the e2e run waits for the install lock" "wait_for 5 file_has '$EVENTS/ei.err' 'lock: waiting for e2e'"
ok "e2e install wait: no e2e lock or check ticket was taken" "[ ! -d '$SF/state/locks/e2e' ] && no_tickets"
rc=0
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_WAIT_MAX_MIN=0 "$D/bin/with-check.sh" -- touch "$T/normal-during-install-ran" >/dev/null 2>"$EVENTS/normal.err" || rc=$?
ok "e2e install wait: a normal check still runs at limit 1 while the e2e run waits" "[ '$rc' = 0 ] && [ -e '$T/normal-during-install-ran' ]"
ok "e2e install wait: the e2e run has still not started" "[ ! -e '$EVENTS/started-EI' ]"
rm -rf "$SF/state/locks/install"
ok "e2e install wait: the e2e run starts once the install lock is released" "wait_for 5 test -f '$EVENTS/started-EI'"
: > "$EVENTS/release-EI"
wait "$eipid" || true
wait_for 5 test -f "$EVENTS/ended-EI"
wait_for 5 no_tickets

echo "--- nested call with limit 1, and a ticket from another factory folder is ignored"
write_policy 1
fresh_events nested
marker="$T/nested-ran"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- bash -c '"$1" -- touch "$2"' _ "$D/bin/with-check.sh" "$marker" >/dev/null 2>"$EVENTS/nested.err" &
npid=$!
printf '%s\n' "$npid" >> "$T/bgpids"
ok "nested: a nested with-check with limit 1 runs directly" "wait_for 5 test -f '$marker'"
wait "$npid" || true
wait_for 5 no_tickets

SF2="$T/sf-other"
mkdir -p "$SF2/state/checks" "$T/sf-source/state/checks"
jq '.limits.maxConcurrentChecks=1' "$T/base-policy.json" > "$SF2/intake-policy.json"
now_start=$(proc_start "$$")
printf '{"pid":%s,"start":"%s","exclusive":null,"at":"2026-01-01T00:00:00Z"}\n' "$$" "$now_start" > "$T/sf-source/state/checks/0000000001-$$-live.json"
printf '{"pid":%s,"start":"%s","exclusive":null,"at":"2026-01-01T00:00:00Z"}\n' "$$" "$now_start" > "$SF2/state/checks/0000000001-$$-live.json"
rc=0
FACTORY_SF="$SF2" FACTORY_CHECK_TICKET="$T/sf-source/state/checks/0000000001-$$-live.json" FACTORY_CHECK_WAIT_MAX_MIN=0 FACTORY_CHECK_POLL_SECONDS=0.05 \
  "$D/bin/with-check.sh" -- touch "$T/other-ticket-ran" >/dev/null 2>"$EVENTS/other.err" || rc=$?
ok "nested: a ticket from another factory folder is ignored and the call waits its turn" "[ '$rc' = 75 ] && [ ! -e '$T/other-ticket-ran' ]"

echo "--- exit status, arguments, stdin, environment, no running record and signals"
write_policy 1
fresh_events passthrough
rc=0
FACTORY_SF="$SF" "$D/bin/with-check.sh" -- bash -c 'exit 42' >/dev/null 2>&1 || rc=$?
ok "pass-through: the command's exit status is returned" "[ '$rc' = 42 ]"
out=$(FACTORY_SF="$SF" "$D/bin/with-check.sh" -- printf '<%s>\n' 'two words' 'a"b' 2>/dev/null)
ok "pass-through: arguments with spaces and quotes are preserved" "[ \"\$(printf '%s\n' \"\$out\" | sed -n 1p)\" = '<two words>' ] && [ \"\$(printf '%s\n' \"\$out\" | sed -n 2p)\" = '<a\"b>' ]"
out=$(printf 'hello stdin\n' | FACTORY_SF="$SF" "$D/bin/with-check.sh" -- cat 2>/dev/null)
ok "pass-through: stdin reaches the command" "[ '$out' = 'hello stdin' ]"
expected_path=$PATH
out=$(FACTORY_SF="$SF" "$D/bin/with-check.sh" -- sh -c 'printf "%s\n%s\n%s" "$PATH" "${FACTORY_READONLY-UNSET}" "${FACTORY_RESTART_COUNT-UNSET}"' 2>/dev/null)
out_path=$(printf '%s\n' "$out" | sed -n 1p)
out_ro=$(printf '%s\n' "$out" | sed -n 2p)
out_rc=$(printf '%s\n' "$out" | sed -n 3p)
ok "pass-through: PATH is unchanged for the command" "[ \"\$out_path\" = \"\$expected_path\" ]"
ok "pass-through: FACTORY_READONLY and FACTORY_RESTART_COUNT are restored" "[ \"\$out_ro\" = UNSET ] && [ \"\$out_rc\" = UNSET ]"
SFN="$T/sf-norec"
mkdir -p "$SFN"
cp "$T/base-policy.json" "$SFN/intake-policy.json"
FACTORY_SF="$SFN" "$D/bin/with-check.sh" -- true >/dev/null 2>&1
ok "pass-through: with-check writes no state/running record" "[ ! -d '$SFN/state/running' ] || [ -z \"\$(find '$SFN/state/running' -type f 2>/dev/null)\" ]"

write_policy 1
fresh_events markerrestart
printf '{"setAt":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/replacing.json"
env -u FACTORY_RESTART_COUNT FACTORY_READONLY=0 FACTORY_SF="$SF" \
  "$D/bin/with-check.sh" -- sh -c 'printf "%s\n%s\n%s\n" "$PATH" "${FACTORY_READONLY-UNSET}" "${FACTORY_RESTART_COUNT-UNSET}" > "$1"' _ "$T/env-after" \
  >/dev/null 2>"$EVENTS/mr.err" &
mrpid=$!
printf '%s\n' "$mrpid" >> "$T/bgpids"
ok "marker restart: the check waits while the replacement marker is live" "wait_for 5 sh -c 'LC_ALL=C ps -o stat= -p \"$mrpid\" 2>/dev/null | grep -q S'"
rm -f "$SF/state/replacing.json"
ok "marker restart: the check runs after the marker clears" "wait_for 5 test -f '$T/env-after'"
wait "$mrpid" || true
mr_path=$(sed -n 1p "$T/env-after" 2>/dev/null)
mr_ro=$(sed -n 2p "$T/env-after" 2>/dev/null)
mr_rc=$(sed -n 3p "$T/env-after" 2>/dev/null)
ok "marker restart: the command keeps the original PATH" "[ \"\$mr_path\" = \"\$expected_path\" ]"
ok "marker restart: the command keeps the caller's exported FACTORY_READONLY and no restart count" "[ \"\$mr_ro\" = 0 ] && [ \"\$mr_rc\" = UNSET ]"

write_policy 1
fresh_events sigtermwait
launch_check "$EVENTS/termA.err" -- "$T/bin/hold-cmd" TA
ok "TERM while waiting: the held check started" "wait_for 5 test -f '$EVENTS/started-TA'"
launch_check "$EVENTS/termB.err" -- "$T/bin/hold-cmd" TB
ok "TERM while waiting: the waiter is waiting" "wait_for 5 file_has '$EVENTS/termB.err' 'with-check: waiting for a free check slot'"
bpid=$LAST_BG
kill -TERM "$bpid" 2>/dev/null || true
wait_bg "$bpid"; rc=$WAIT_RC
ok "TERM while waiting: exits 143" "[ '$rc' = 143 ]"
ok "TERM while waiting: removes its ticket and never runs the command" "[ ! -e '$EVENTS/started-TB' ] && ticket_count_is 1"
: > "$EVENTS/release-TA"
ok "TERM while waiting: the held check still finishes" "wait_for 5 test -f '$EVENTS/ended-TA'"
wait_for 5 no_tickets

write_policy 1
fresh_events sigintwait
launch_check "$EVENTS/intA.err" -- "$T/bin/hold-cmd" IA
ok "INT while waiting: the held check started" "wait_for 5 test -f '$EVENTS/started-IA'"
launch_check_int "$EVENTS/intC.err" -- "$T/bin/hold-cmd" IC
ok "INT while waiting: the waiter is waiting" "wait_for 5 file_has '$EVENTS/intC.err' 'with-check: waiting for a free check slot'"
cpid=$LAST_BG
kill -INT "$cpid" 2>/dev/null || true
wait_bg "$cpid"; rc=$WAIT_RC
ok "INT while waiting: exits 130" "[ '$rc' = 130 ]"
ok "INT while waiting: removes its ticket and never runs the command" "[ ! -e '$EVENTS/started-IC' ] && ticket_count_is 1"
: > "$EVENTS/release-IA"
ok "INT while waiting: the held check still finishes" "wait_for 5 test -f '$EVENTS/ended-IA'"
wait_for 5 no_tickets

write_policy 1
fresh_events sigrun
launch_check "$EVENTS/termR.err" -- "$T/bin/hold-cmd" TR
ok "TERM while running: the command started" "wait_for 5 test -f '$EVENTS/started-TR'"
rpid=$LAST_BG
rchild=$(cat "$EVENTS/pid-TR" 2>/dev/null || true)
kill -TERM "$rpid" 2>/dev/null || true
wait_bg "$rpid"; rc=$WAIT_RC
ok "TERM while running: exits 143" "[ '$rc' = 143 ]"
ok "TERM while running: stops the command and removes the ticket" "wait_for 5 group_gone '$rchild' || { ! kill -0 '$rchild' 2>/dev/null; }"
ok "TERM while running: no ticket is left" "wait_for 5 no_tickets"
FACTORY_SF="$SF" "$D/bin/with-check.sh" -- true >/dev/null 2>&1; rc=$?
ok "TERM while running: the freed place can be taken at once" "[ '$rc' = 0 ] && no_tickets"

write_policy 1
fresh_events sigrunint
launch_check_int "$EVENTS/intR.err" -- "$T/bin/hold-cmd" IR
ok "INT while running: the command started" "wait_for 5 test -f '$EVENTS/started-IR'"
irpid=$LAST_BG
irchild=$(cat "$EVENTS/pid-IR" 2>/dev/null || true)
kill -INT "$irpid" 2>/dev/null || true
wait_bg "$irpid"; rc=$WAIT_RC
ok "INT while running: exits 130" "[ '$rc' = 130 ]"
ok "INT while running: stops the command and removes the ticket" "wait_for 5 group_gone '$irchild' || { ! kill -0 '$irchild' 2>/dev/null; }"
ok "INT while running: no ticket is left" "wait_for 5 no_tickets"
FACTORY_SF="$SF" "$D/bin/with-check.sh" -- true >/dev/null 2>&1; rc=$?
ok "INT while running: the freed place can be taken at once" "[ '$rc' = 0 ] && no_tickets"

echo "--- a TERM-ignoring command through with-lock.sh e2e is stopped and the lock released"
write_policy 1
fresh_events terminore
cat > "$T/bin/ignore-term-cmd" <<'EOF'
#!/bin/bash
trap '' TERM INT HUP
printf '%s\n' "$$" > "$EVENTS/pid-IT"
: > "$EVENTS/started-IT"
while :; do sleep 0.05; done
EOF
chmod +x "$T/bin/ignore-term-cmd"
set -m
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 \
  "$D/bin/with-lock.sh" e2e -- "$T/bin/ignore-term-cmd" >/dev/null 2>"$EVENTS/it.err" &
itpid=$!
set +m
printf '%s\n' "$itpid" >> "$T/bgpids"
ok "TERM-ignoring e2e: the command starts and holds the e2e lock" "wait_for 5 test -f '$EVENTS/started-IT' && [ -d '$SF/state/locks/e2e' ]"
itchild=$(cat "$EVENTS/pid-IT" 2>/dev/null || true)
kill -TERM "$itpid" 2>/dev/null || true
wait_bg "$itpid"; rc=$WAIT_RC
ok "TERM-ignoring e2e: the outer wrapper exits 143" "[ '$rc' = 143 ]"
ok "TERM-ignoring e2e: the command group is stopped before the outer grace ends" "wait_for 5 group_gone '$itchild'"
ok "TERM-ignoring e2e: the e2e lock and all check tickets are released" "wait_for 5 [ ! -d '$SF/state/locks/e2e' ] && wait_for 5 no_tickets"

write_policy 1
fresh_events ndterm
set -m
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 \
  "$D/bin/with-check.sh" -- "$D/bin/with-lock.sh" e2e -- "$T/bin/ignore-term-cmd" >/dev/null 2>"$EVENTS/ndt.err" &
ndtpid=$!
set +m
printf '%s\n' "$ndtpid" >> "$T/bgpids"
ok "TERM-ignoring nested e2e: the command starts and holds the e2e lock" "wait_for 5 test -f '$EVENTS/started-IT' && [ -d '$SF/state/locks/e2e' ]"
ndchild=$(cat "$EVENTS/pid-IT" 2>/dev/null || true)
kill -TERM "$ndtpid" 2>/dev/null || true
wait_bg "$ndtpid"; rc=$WAIT_RC
ok "TERM-ignoring nested e2e: the outer check exits 143" "[ '$rc' = 143 ]"
ok "TERM-ignoring nested e2e: the command group is stopped before the slot is freed" "wait_for 5 group_gone '$ndchild'"
ok "TERM-ignoring nested e2e: no check ticket is left" "wait_for 5 no_tickets"
rc=0; out=$(FACTORY_SF="$SF" "$D/bin/lock.sh" show e2e 2>/dev/null) || rc=$?
ok "TERM-ignoring nested e2e: the dead e2e lock is not held" "[ '$rc' = 1 ] && [ -z '$out' ]"
FACTORY_SF="$SF" "$D/bin/lock.sh" release e2e "pid$$" >/dev/null 2>&1 || true
rm -rf "$SF/state/locks/e2e" "$SF/state/locks/.wait-e2e"

echo "--- TERM signal cleanup keeps a reparented child group and kills it before freeing the slot"
write_policy 1
fresh_events reparent
cat > "$T/bin/reparent-cmd" <<'EOF'
#!/bin/bash
set -m
bash -c 'trap "" TERM INT HUP; printf "%s\n" "$$" > "$1"; while :; do sleep 0.05; done' _ "$1" &
wait
EOF
chmod +x "$T/bin/reparent-cmd"
FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_CHECK_SIGNAL_WAIT_SECONDS=1 \
  "$D/bin/with-check.sh" -- "$T/bin/reparent-cmd" "$EVENTS/child.pid" >/dev/null 2>"$EVENTS/rep.err" &
reppid=$!
printf '%s\n' "$reppid" >> "$T/bgpids"
ok "reparented group: the TERM-ignoring child starts in its own group" "wait_for 5 test -s '$EVENTS/child.pid'"
repchild=$(cat "$EVENTS/child.pid" 2>/dev/null || true)
printf '%s\n' "$repchild" >> "$T/bgpids"
kill -TERM "$reppid" 2>/dev/null || true
wait_bg "$reppid"; rc=$WAIT_RC
ok "reparented group: the wrapper exits 143" "[ '$rc' = 143 ]"
ok "reparented group: the reparented child is killed before the slot is freed" "wait_for 5 pid_gone '$repchild'"
ok "reparented group: no check ticket is left" "wait_for 5 no_tickets"

echo "--- a nested e2e call does not deadlock with a plain e2e run waiting for a slot"
write_policy 1
fresh_events nesteddeadlock
(
  FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 "$D/bin/with-check.sh" -- \
    bash -c ': > "$1"; while [ ! -e "$2" ]; do sleep 0.05; done; "$3" e2e -- touch "$4"' _ \
    "$EVENTS/a-started" "$EVENTS/go-nested" "$D/bin/with-lock.sh" "$EVENTS/nested-ran"
  printf '%s\n' "$?" > "$EVENTS/a.rc"
) >/dev/null 2>"$EVENTS/a.err" &
aid=$!
printf '%s\n' "$aid" >> "$T/bgpids"
ok "nested e2e deadlock: the outer check holds the only slot" "wait_for 5 test -f '$EVENTS/a-started' && ticket_count_is 1"
(
  FACTORY_SF="$SF" FACTORY_CHECK_POLL_SECONDS=0.05 FACTORY_LOCK_WAIT_SLEEP=0.05 \
    "$D/bin/with-lock.sh" e2e -- touch "$EVENTS/b-ran"
  printf '%s\n' "$?" > "$EVENTS/b.rc"
) >/dev/null 2>"$EVENTS/b.err" &
bid=$!
printf '%s\n' "$bid" >> "$T/bgpids"
ok "nested e2e deadlock: the plain e2e run holds the e2e lock while waiting for the slot" \
  "wait_for 5 test -f '$SF/state/locks/e2e/owner.json'"
: > "$EVENTS/go-nested"
ok "nested e2e deadlock: the nested e2e command finishes" "wait_for 10 test -f '$EVENTS/nested-ran'"
ok "nested e2e deadlock: the plain e2e run finishes after the nested call" "wait_for 10 test -f '$EVENTS/b-ran'"
ok "nested e2e deadlock: both wrappers exit 0" "wait_for 5 test -f '$EVENTS/a.rc' && wait_for 5 test -f '$EVENTS/b.rc' && [ \"\$(cat '$EVENTS/a.rc')\" = 0 ] && [ \"\$(cat '$EVENTS/b.rc')\" = 0 ]"
ok "nested e2e deadlock: no lock or ticket is left" "wait_for 5 [ ! -d '$SF/state/locks/e2e' ] && wait_for 5 no_tickets"
kill "$aid" "$bid" 2>/dev/null || true
wait "$aid" "$bid" 2>/dev/null || true

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
