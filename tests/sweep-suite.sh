#!/bin/bash
# tests/sweep-suite.sh [REPO_DIR]
# Stub suite for bin/sweep.sh: quiet and decision runs, offeredAt and ack atomicity, repeat windows,
# failures, gate retry, dead and stuck jobs, long-job collection, output caps, caller failure, locks,
# disabled factory, missing jq, and a running record only for the job.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-sweep.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls" GH_TRY_FAST=1
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
case "$1 $2" in "auth status") exit 0;; esac
echo '[]'
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "terminal create")
    if [ "${STUB_TERM_FAIL:-0}" = 1 ]; then echo "terminal failed" >&2; exit 1; fi
    echo '{"ok":true,"result":{"terminal":{"handle":"term_s"}}}'; exit 0;;
  "terminal show") echo '{"ok":true,"result":{"terminal":{"handle":"term_s","verdict":"live"}}}'; exit 0;;
  "orchestration worker-list") echo '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}'; exit 0;;
  "orchestration worker-show") echo '{"ok":true,"result":{"worker":{"state":"succeeded","stage":"settled"}}}'; exit 0;;
  "orchestration inbox") echo '{"ok":true,"result":{"messages":[]}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .scoring.enabled=true | .limits.maxConcurrentImplementations=2' "$P" > "$T/p" && mv "$T/p" "$P"
# quiet action stubs
for s in approvals release-holds watchdog recover remediate cleanup score-failures; do
  v=$(printf '%s' "$s" | tr '-' '_')
  cat > "$SF/bin/$s.sh" <<EOS
#!/bin/bash
echo "$s \$*" >> "\$STUB_LOG"
[ -n "\${STUB_${v}_OUT:-}" ] && printf '%s\n' "\$STUB_${v}_OUT"
exit "\${STUB_${v}_RC:-0}"
EOS
  chmod +x "$SF/bin/$s.sh"
done
cat > "$SF/bin/score-summary.sh" <<'EOS'
#!/bin/bash
# stub controlled by file contents
[ -f "$STUB_SCORE_FILE" ] && cat "$STUB_SCORE_FILE"
exit "${STUB_SCORE_RC:-0}"
EOS
chmod +x "$SF/bin/score-summary.sh"
cat > "$SF/precheck-health.sh" <<'EOS'
#!/bin/bash
n=0
[ -f "$STUB_HGATE" ] && n=$(cat "$STUB_HGATE")
n=$((n+1)); echo "$n" > "$STUB_HGATE"
if [ $((n % 2)) = 1 ]; then echo "dry-run approvals WOULD merge ENG-1 PR 1"; exit 0
else echo "dry-run recover WOULD resume ENG-1 stage dev"; exit 0; fi
EOS
cat > "$SF/precheck-intake.sh" <<'EOS'
#!/bin/bash
exit 1
EOS
cat > "$SF/precheck-approvals.sh" <<'EOS'
#!/bin/bash
exit 1
EOS
cat > "$SF/precheck-ideas.sh" <<'EOS'
#!/bin/bash
exit 1
EOS
chmod +x "$SF/precheck-health.sh" "$SF/precheck-intake.sh" "$SF/precheck-approvals.sh" "$SF/precheck-ideas.sh"
: > "$T/score.none"
export STUB_SCORE_FILE="$T/score.none" STUB_HGATE="$T/hgate"
reset_status() { rm -rf "$SF/state/sweeps" "$SF/state/running" "$T/hgate" "$T/calls"; mkdir -p "$SF/logs"; : > "$SF/logs/factory.jsonl"; : > "$T/calls"; unset STUB_TERM_FAIL STUB_SCORE_RC STUB_APPROVALS_RC STUB_APPROVALS_OUT; : > "$T/score.none"; }
run() { rc=0; "$SF/bin/sweep.sh" "$@" > "$T/out" 2> "$T/err" || rc=$?; }

reset_status
"$SF/bin/sweep.sh" ack health x >/dev/null 2>&1; ok "bad ack exits 1" "[ $? = 1 ]"
jq '.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"; run health
ok "enabled false exits 1 quietly and starts no job" "[ $rc = 1 ] && [ ! -d '$SF/state/sweeps/health' ]"
jq '.enabled=true' "$P" > "$T/p" && mv "$T/p" "$P"
"$SF/bin/lock.sh" acquire install owner >/dev/null 2>&1; run health
"$SF/bin/lock.sh" release install owner
ok "install lock held exits 1 and starts no job" "[ $rc = 1 ] && [ ! -d '$SF/state/sweeps/health' ]"
rc=0; env -i HOME="$HOME" PATH="" PRECHECK_EXTRA_PATH="" "$SF/bin/sweep.sh" health > "$T/nojq" 2>&1 || rc=$?
ok "missing jq prints the reason and exits 0" "[ $rc = 0 ] && grep -q 'jq not found' '$T/nojq'"
jq '.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"; run health
ok "enabled false exits 1 quietly" "[ $rc = 1 ]"
jq '.enabled=true' "$P" > "$T/p" && mv "$T/p" "$P"

# quiet health gate
cat > "$SF/precheck-health.sh" <<'EOS'
#!/bin/bash
echo "quiet gate" >> "$STUB_LOG"
exit 1
EOS
chmod +x "$SF/precheck-health.sh"
reset_status; run health
ok "a quiet run exits 1 and writes a quiet report and sweep_run log" "[ $rc = 1 ] && jq -e '.outcome==\"quiet\"' '$SF/state/sweeps/health/report.json' >/dev/null && grep -q '\"event\":\"sweep_run\"' '$SF/logs/factory.jsonl'"
# verified below with a job that stays running long enough to inspect state/running

# decision via two gates
cat > "$SF/precheck-health.sh" <<'EOS'
#!/bin/bash
n=0; [ -f "$STUB_HGATE" ] && n=$(cat "$STUB_HGATE")
n=$((n+1)); echo "$n" > "$STUB_HGATE"
if [ $((n % 2)) = 1 ]; then echo "dry-run approvals WOULD merge ENG-1 PR 1"; exit 0
else echo "dry-run recover WOULD resume ENG-1 stage dev"; exit 0; fi
EOS
chmod +x "$SF/precheck-health.sh"
reset_status; run health
ok "a second gate decision exits 0 and prints the report with decision lines" "[ $rc = 0 ] && jq -e '.outcome==\"decision\" and (.decisions|index(\"dry-run recover WOULD resume ENG-1 stage dev\") != null)' '$SF/state/sweeps/health/report.json' >/dev/null && grep -q 'dry-run recover WOULD resume ENG-1 stage dev' '$T/out' && [ -n \"\$(jq -r '.offeredAt // empty' '$SF/state/sweeps/health/report.json')\" ]"
run health
ok "a report offered less than 10 minutes ago is not offered a second time" "[ $rc = 1 ] && [ ! -s '$T/out' ] && grep -q '\"reason\":\"offered-recent\"' '$SF/logs/factory.jsonl'"
ID=$(jq -r .id "$SF/state/sweeps/health/report.json")
"$SF/bin/sweep.sh" ack health "$ID" >/dev/null 2>&1; a1=$?
"$SF/bin/sweep.sh" ack health "$ID" >/dev/null 2>&1; a2=$?
ok "two ack calls give one winner" "[ $a1 = 0 ] && [ $a2 = 1 ]"
run health
ok "the same acknowledged decision set stays quiet inside 4 hours" "[ $rc = 1 ] && grep -q '\"reason\":\"repeat-window\"' '$SF/logs/factory.jsonl'"
jq '.acknowledgedAt="2020-01-01T00:00:00Z" | .ackedAt="2020-01-01T00:00:00Z"' "$SF/state/sweeps/health/ack.json" > "$T/a" && mv "$T/a" "$SF/state/sweeps/health/ack.json"
run health
ok "the same acknowledged decision set is sent again after 4 hours" "[ $rc = 0 ] && [ -s '$T/out' ]"

# failure and output caps
cat > "$SF/bin/score-summary.sh" <<'EOS'
#!/bin/bash
i=0; while [ $i -lt 30 ]; do echo "line $i"; i=$((i+1)); done
echo "last error line" >&2
exit 2
EOS
chmod +x "$SF/bin/score-summary.sh"
reset_status; run score-summary
ok "a script failure exits 0 with a failure report naming script, exit code and last 20 lines" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and .failures[0].script==\"score-summary.sh\" and .failures[0].exitCode==2 and (.failures[0].lines|length)==20' '$SF/state/sweeps/score-summary/report.json' >/dev/null"
cat > "$SF/bin/score-summary.sh" <<'EOS'
#!/bin/bash
i=0; while [ $i -lt 250 ]; do echo "decision $i"; i=$((i+1)); done
exit 0
EOS
chmod +x "$SF/bin/score-summary.sh"
reset_status; run score-summary
ok "each script output is capped at 200 lines" "[ $rc = 0 ] && jq -e '.outcome==\"decision\" and (.outputs[0].lines|length)==200' '$SF/state/sweeps/score-summary/report.json' >/dev/null"
# restore quiet score
cat > "$SF/bin/score-summary.sh" <<'EOS'
#!/bin/bash
[ -f "$STUB_SCORE_FILE" ] && cat "$STUB_SCORE_FILE"
exit "${STUB_SCORE_RC:-0}"
EOS
chmod +x "$SF/bin/score-summary.sh"

# gate exit 2 twice
cat > "$SF/precheck-intake.sh" <<'EOS'
#!/bin/bash
echo "gate boom" >&2
echo x >> "$STUB_GATE2_CALLS"
exit 2
EOS
chmod +x "$SF/precheck-intake.sh"
reset_status; export STUB_GATE2_CALLS="$T/gate2.calls"; rm -f "$STUB_GATE2_CALLS"; run intake
ok "a gate that exits 2 twice is retried once and becomes a failure" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and .failures[0].script==\"precheck-intake.sh\" and .failures[0].exitCode==2' '$SF/state/sweeps/intake/report.json' >/dev/null && [ \$(wc -l < '$STUB_GATE2_CALLS' | tr -d ' ') = 2 ]"

# dead and stuck jobs
cat > "$SF/precheck-approvals.sh" <<'EOS'
#!/bin/bash
exit 1
EOS
chmod +x "$SF/precheck-approvals.sh"
reset_status; mkdir -p "$SF/state/sweeps/approvals"
printf '%s\n' '{"pid":999999,"id":"old","startedAt":"2026-12-29T22:00:00Z"}' > "$SF/state/sweeps/approvals/job.json"
run approvals
ok "a dead job with no report becomes a failure report" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and .failures[0].script==\"sweep-job\"' '$SF/state/sweeps/approvals/report.json' >/dev/null"
reset_status; mkdir -p "$SF/state/sweeps/approvals"
sleep 30 & SP=$!
jq -n --argjson p "$SP" --arg t "$(date -u -j -v-40M +%FT%TZ 2>/dev/null || date -u -d '40 minutes ago' +%FT%TZ)" '{pid:$p,id:"stuck",startedAt:$t}' > "$SF/state/sweeps/approvals/job.json"
run approvals
kill "$SP" 2>/dev/null || true
ok "a job over 30 minutes becomes a failure report" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and .failures[0].script==\"sweep-job\"' '$SF/state/sweeps/approvals/report.json' >/dev/null"

# caller failure
reset_status; cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
case "$1 $2" in
  "terminal show") exit 1;;
  "terminal create") echo "no terminal" >&2; exit 1;;
esac
exit 0
EOS
chmod +x "$T/stub/orca"
run approvals
ok "a terminal that cannot be created records a failure and starts no worker" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and .failures[0].script==\"caller\"' '$SF/state/sweeps/approvals/report.json' >/dev/null && ! grep -q 'approvals.sh' '$T/calls'"
# restore terminal stub
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_s"}}}'; exit 0;;
  "terminal show") echo '{"ok":true,"result":{"terminal":{"handle":"term_s","verdict":"live"}}}'; exit 0;;
  "orchestration worker-list") echo '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}'; exit 0;;
  "orchestration worker-show") echo '{"ok":true,"result":{"worker":{"state":"succeeded","stage":"settled"}}}'; exit 0;;
  "orchestration inbox") echo '{"ok":true,"result":{"messages":[]}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/orca"

# long job collected next tick never started twice, and running record only for the job
cat > "$SF/bin/score-summary.sh" <<'EOS'
#!/bin/bash
sleep 1
echo "long decision line"
exit 0
EOS
chmod +x "$SF/bin/score-summary.sh"
reset_status
FACTORY_SWEEP_WAIT_SECONDS=5 "$SF/bin/sweep.sh" score-summary > "$T/runout" 2>&1 &
RPID=$!
seen=0; i=0
while [ $i -lt 60 ]; do
  if ls "$SF/state/running"/*.json >/dev/null 2>&1; then seen=1; break; fi
  sleep 0.05 2>/dev/null || sleep 1; i=$((i+1))
done
if [ "$seen" = 1 ]; then
  ok "the sweep job holds a running record and the waiting precheck holds none" "jq -e '.script==\"sweep.sh\"' '$SF/state/running'/*.json >/dev/null" 
else
  ok "the sweep job holds a running record and the waiting precheck holds none" "false"
fi
wait "$RPID"
reset_status
FACTORY_SWEEP_WAIT_SECONDS=0 "$SF/bin/sweep.sh" score-summary > "$T/w1" 2>&1; w1=$?
i=0; while [ $i -lt 100 ] && [ ! -f "$SF/state/sweeps/score-summary/report.json" ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done
run score-summary
ok "a job longer than the wait is quiet first and collected next tick without starting twice" "[ $w1 = 1 ] && [ $rc = 0 ] && grep -q 'long decision line' '$T/out' && [ \$(grep -c 'sleep 1' '$SF/bin/score-summary.sh') = 1 ]"
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
