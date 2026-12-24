#!/bin/bash
# tests/docker-ok-suite.sh [REPO_DIR]
# Tests for bin/docker-ok.sh: usable, down, missing, hung (stub docker that sleeps), no leaked process,
# quiet stderr, the real 10 second default timeout proven from the resolved timeout with only a loose
# runaway bound, and bad timeout values.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-docker-ok-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/empty" "$T/tools" "$T/log"
export HOME="$T/home"
BASE_PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
# Missing-docker PATH: only the utilities the probe itself needs, so a real docker install cannot be found.
for u in sleep sed; do
  p=$(command -v "$u") || { echo "missing test utility: $u" >&2; exit 2; }
  ln -s "$p" "$T/tools/$u"
done
NODOCKER_PATH="$T/tools"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

echo "--- usable"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: 24.0.0"
exit 0
EOF
chmod +x "$T/stub/docker"
out=$(PATH="$BASE_PATH" "$D/bin/docker-ok.sh" 2>"$T/err"); rc=$?
ok "usable: exit 0 and stdout usable" "[ $rc = 0 ] && [ \"\$out\" = usable ]"

echo "--- down"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock" >&2
exit 1
EOF
chmod +x "$T/stub/docker"
out=$(PATH="$BASE_PATH" "$D/bin/docker-ok.sh" 2>"$T/err"); rc=$?
ok "down: exit 1 and stdout down" "[ $rc = 1 ] && [ \"\$out\" = down ]"

echo "--- missing"
s=$(date +%s)
out=$(PATH="$NODOCKER_PATH" "$D/bin/docker-ok.sh" 2>"$T/err"); rc=$?
e=$(date +%s)
ok "missing: isolated PATH cannot find any docker binary" "! PATH=\"\$NODOCKER_PATH\" command -v docker >/dev/null 2>&1"
ok "missing: exit 1 and stdout missing" "[ $rc = 1 ] && [ \"\$out\" = missing ]"
ok "missing takes the fast path (under 2 seconds)" "[ $((e - s)) -lt 2 ]"

echo "--- hung with --timeout 1"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
sleep 120
EOF
chmod +x "$T/stub/docker"
s=$(date +%s)
out=$(PATH="$BASE_PATH" "$D/bin/docker-ok.sh" --timeout 1 2>"$T/err"); rc=$?
e=$(date +%s)
ok "hung: exit 1 and stdout hung" "[ $rc = 1 ] && [ \"\$out\" = hung ]"
ok "hung returns within 5 seconds with --timeout 1" "[ $((e - s)) -lt 5 ]"

echo "--- hung leaves nothing behind"
cat > "$T/stub/docker" <<EOF
#!/bin/bash
echo \$\$ > "$T/marker"
sleep 120
EOF
chmod +x "$T/stub/docker"
PATH="$BASE_PATH" "$D/bin/docker-ok.sh" --timeout 1 >"$T/out" 2>"$T/err"; rc=$?
mp=$(cat "$T/marker" 2>/dev/null)
ok "the hung probe wrote its pid to the marker" "[ -n '$mp' ]"
ok "hung leaves no stuck docker process behind" "! kill -0 \"\$mp\" 2>/dev/null"

echo "--- hung is quiet"
ok "hung wrote no Terminated job notice to stderr" "! grep -q 'Terminated' '$T/err'"

echo "--- the default timeout really is 10 seconds"
# This case genuinely costs about 10 seconds: it is the only way to verify the ticket's 10 second criterion.
# Each probe step costs 0.1 seconds plus overhead, so a slow machine only raises elapsed. The exact default
# is proven from the resolved timeout reported on stderr and the source default; the upper bound is only a
# loose runaway guard for a probe that would wait minutes instead of seconds.
s=$(date +%s)
out=$(env -u FACTORY_DOCKER_TIMEOUT PATH="$BASE_PATH" "$D/bin/docker-ok.sh" 2>"$T/err"); rc=$?
e=$(date +%s)
elapsed=$((e - s))
ok "default timeout: exit 1 and stdout hung" "[ $rc = 1 ] && [ \"$out\" = hung ]"
ok "default timeout waited at least 9 seconds (was ${elapsed}s)" "[ $elapsed -ge 9 ]"
ok "default timeout reported 10s on stderr" "grep -q 'within 10s' '$T/err'"
ok "default timeout: the source default is 10" "grep -Fq 'FACTORY_DOCKER_TIMEOUT:-10' '$D/bin/docker-ok.sh'"
ok "default timeout returned well before a runaway wait (was ${elapsed}s)" "[ $elapsed -le 60 ]"

echo "--- the reported timeout follows the resolved timeout"
out=$(FACTORY_DOCKER_TIMEOUT=1 PATH="$BASE_PATH" "$D/bin/docker-ok.sh" 2>"$T/err"); rc=$?
ok "FACTORY_DOCKER_TIMEOUT=1: exit 1 and stdout hung" "[ $rc = 1 ] && [ \"\$out\" = hung ]"
ok "FACTORY_DOCKER_TIMEOUT=1 reported 1s on stderr" "grep -q 'within 1s' '$T/err'"

echo "--- bad timeout values"
# shellcheck disable=SC2016 # the marker is expanded by the stub at run time, not by this suite
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "called" >> "$DOCKER_CALL_LOG"
exit 0
EOF
chmod +x "$T/stub/docker"
export DOCKER_CALL_LOG="$T/log/docker-calls"
for v in abc 0; do
  : > "$DOCKER_CALL_LOG"
  PATH="$BASE_PATH" "$D/bin/docker-ok.sh" --timeout "$v" >"$T/out" 2>"$T/err"; rc=$?
  ok "bad --timeout $v exits 2 and runs no docker command" "[ $rc = 2 ] && [ ! -s '$DOCKER_CALL_LOG' ]"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
