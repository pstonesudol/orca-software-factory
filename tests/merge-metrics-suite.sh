#!/bin/bash
# tests/merge-metrics-suite.sh [REPO_DIR]
# Stub test suite for bin/merge-metrics.sh. Uses a fake HOME, a fixture policy, fixture logs and stub gh, glab and
# orca that record every call. Real tools, network and the real ~/.orca are untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-metrics-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.orca/software-factory/logs" "$T/stub" "$T/log" "$T/fix"
export HOME="$T/home"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
export CALL_LOG="$T/log/calls"
SFT="$HOME/.orca/software-factory"
FIX="$T/fix"
EP=$(date -u +%s)
ts() { epoch_to_iso $((EP + $1)); }

echo "--- fixture setup"
jq -nc '{enabled:false,linear:{projects:["Acme"]},repositories:{"Acme":{github:"acme/app",slug:"app",baseBranch:"main",path:"/tmp/acme"}},merge:{approval:{approvedLabel:"merge-approved",command:"/merge"}}}' > "$SFT/intake-policy.json"

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$CALL_LOG"
JQEXPR=""; LIMIT=""; prev=""
for a in "$@"; do
  [ "$prev" = "--jq" ] && JQEXPR="$a"
  [ "$prev" = "--limit" ] && LIMIT="$a"
  prev="$a"
done
case "$1 $2" in
  "pr list")
    [ "$STUB_FAIL" = list ] && { echo "stub list read failed" >&2; exit 1; }
    raw=$(cat "$STUB_FIX/list.json")
    if [ -n "$LIMIT" ]; then raw=$(printf '%s' "$raw" | jq -c --argjson n "$LIMIT" '.[0:$n]'); fi
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s' "$raw"; fi
    exit 0;;
  "pr view")
    num=$3
    raw=$(jq -nc --arg b "factory/pr-$num" --arg s "sha$num" '{headRefName:$b,headRefOid:$s,isCrossRepository:false}')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -r "$JQEXPR"; else printf '%s' "$raw"; fi
    exit 0;;
esac
case "$*" in
  "api user --jq .login")
    echo "owner"; exit 0;;
  "api repos/acme/app/pulls/"*"/commits --paginate --jq "*)
    [ "$STUB_FAIL" = commits ] && { echo "stub commits read failed" >&2; exit 1; }
    num=$(printf '%s' "$*" | sed -nE 's#.*pulls/([0-9]+)/commits.*#\1#p')
    file="$STUB_FIX/commits-$num.json"; [ -f "$file" ] || file="$STUB_FIX/commits-1.json"
    printf '%s' "$(cat "$file")" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/app/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    [ "$STUB_FAIL" = jobs ] && { echo "stub jobs read failed" >&2; exit 1; }
    runid=$(printf '%s' "$*" | sed -nE 's#.*actions/runs/([0-9]+)/jobs.*#\1#p')
    file="$STUB_FIX/jobs-$runid.json"; [ -f "$file" ] || file="$STUB_FIX/jobs-1.json"
    printf '%s' "$(cat "$file")" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/app/actions/runs?branch="*)
    [ "$STUB_FAIL" = runs ] && { echo "${STUB_RUNS_ERR:-stub runs read failed}" >&2; exit 1; }
    branch=$(printf '%s' "$*" | sed -nE 's#.*actions/runs\?branch=([^& ]+)&per_page=100.*#\1#p' | sed 's/%2F/\//g')
    num=${branch#factory/pr-}
    file="$STUB_FIX/runs-$num.json"; [ -f "$file" ] || file="$STUB_FIX/runs-1.json"
    printf '%s' "$(cat "$file")" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/app/actions/runs?head_sha="*)
    [ "$STUB_FAIL" = runs ] && { echo "${STUB_RUNS_ERR:-stub runs read failed}" >&2; exit 1; }
    printf '%s' "$(cat "$STUB_FIX/runs-fork.json")" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/app/issues/"*"/events --paginate --jq "*)
    [ "$STUB_FAIL" = events ] && { echo "stub events read failed" >&2; exit 1; }
    num=$(printf '%s' "$*" | sed -nE 's#.*issues/([0-9]+)/events.*#\1#p')
    file="$STUB_FIX/labels-$num.json"; [ -f "$file" ] || file="$STUB_FIX/labels-1.json"
    printf '%s' "$(cat "$file")" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/app/issues/"*"/comments --paginate --jq "*)
    [ "$STUB_FAIL" = comments ] && { echo "stub comments read failed" >&2; exit 1; }
    num=$(printf '%s' "$*" | sed -nE 's#.*issues/([0-9]+)/comments.*#\1#p')
    file="$STUB_FIX/comments-$num.json"; [ -f "$file" ] || file="$STUB_FIX/comments-1.json"
    printf '%s' "$(cat "$file")" | jq -c "$JQEXPR"; exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$CALL_LOG.bad"; exit 99
EOF
cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$CALL_LOG"
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*) case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson" >&2; exit 1;; esac;; esac
case "$*" in
  "api projects/acme%2Fapp/merge_requests?per_page=100&state=merged --hostname gitlab.example.com")
    [ "$STUB_GL_FAIL" = list ] && { echo "stub glab list failed" >&2; exit 1; }
    cat "$STUB_FIX/gl-list.json"; exit 0;;
  "api projects/acme%2Fapp/merge_requests/1/pipelines?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    if [ "$STUB_GL_FAIL" = pipelines ]; then
      if [ -n "$STUB_GL_PIPELINES_ERR" ]; then echo "$STUB_GL_PIPELINES_ERR" >&2; exit 1; fi
      echo '{"message":"403 Forbidden"}'; echo "glab: 403 Forbidden (HTTP 403)" >&2; exit 1
    fi
    jq -c '.[]' "$STUB_FIX/gl-pipelines.json"; exit 0;;
  "api projects/acme%2Fapp/merge_requests/1/resource_label_events?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    jq -c '.[]' "$STUB_FIX/gl-labels.json"; exit 0;;
  "api projects/acme%2Fapp/merge_requests/1/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    jq -c '.[]' "$STUB_FIX/gl-notes.json"; exit 0;;
  "api user --hostname gitlab.example.com")
    echo '{"username":"owner"}'; exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$CALL_LOG.bad"; exit 99
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$CALL_LOG"
exit 1
EOF
chmod +x "$T/stub/"*

# Main fixture: three merged pull requests with known timestamps and counts.
jq -n --arg c1 "$(ts -36000)" --arg m1 "$(ts -7200)" \
      --arg c2 "$(ts -72000)" --arg m2 "$(ts -18000)" \
      --arg c3 "$(ts -108000)" --arg m3 "$(ts -3600)" '
  [{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
   {number:2,createdAt:$c2,mergedAt:$m2,headRefName:"factory/pr-2"},
   {number:3,createdAt:$c3,mergedAt:$m3,headRefName:"factory/pr-3"}]' > "$FIX/list.json"
jq -n --arg t "$(ts -34000)" --arg t2 "$(ts -20000)" '
  [{sha:"c1a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}},
   {sha:"c1b",parents:[{sha:"base"},{sha:"main"}],commit:{message:"update from main",committer:{date:$t2}}}]' > "$FIX/commits-1.json"
jq -n --arg t "$(ts -60000)" --arg t2 "$(ts -40000)" --arg t3 "$(ts -30000)" '
  [{sha:"c2a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}},
   {sha:"c2b",parents:[{sha:"base"},{sha:"main"}],commit:{message:"update 1",committer:{date:$t2}}},
   {sha:"c2c",parents:[{sha:"base"},{sha:"main"}],commit:{message:"update 2",committer:{date:$t3}}}]' > "$FIX/commits-2.json"
jq -n --arg t "$(ts -80000)" '
  [{sha:"c3a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}}]' > "$FIX/commits-3.json"
jq -n --arg c1 "$(ts -34000)" --arg c2 "$(ts -20000)" '
  {total_count:2,workflow_runs:[
    {id:101,name:"CI",created_at:$c1,run_started_at:$c1,updated_at:$c1,head_sha:"sha1",conclusion:"success"},
    {id:102,name:"CI",created_at:$c2,run_started_at:$c2,updated_at:$c2,head_sha:"sha1",conclusion:"success"}]}' > "$FIX/runs-1.json"
jq -n --arg c1 "$(ts -60000)" --arg c2 "$(ts -40000)" --arg c3 "$(ts -30000)" --arg old "$(ts -90000)" '
  {total_count:4,workflow_runs:[
    {id:204,name:"CI",created_at:$old,run_started_at:$old,updated_at:$old,head_sha:"sha2",conclusion:"success"},
    {id:201,name:"CI",created_at:$c1,run_started_at:$c1,updated_at:$c1,head_sha:"sha2",conclusion:"success"},
    {id:202,name:"CI",created_at:$c2,run_started_at:$c2,updated_at:$c2,head_sha:"sha2",conclusion:"success"},
    {id:203,name:"CI",created_at:$c3,run_started_at:$c3,updated_at:$c3,head_sha:"sha2",conclusion:"success"}]}' > "$FIX/runs-2.json"
jq -n --arg c1 "$(ts -20000)" '
  {total_count:1,workflow_runs:[
    {id:301,name:"CI",created_at:$c1,run_started_at:$c1,updated_at:$c1,head_sha:"sha3",conclusion:"success"}]}' > "$FIX/runs-3.json"
jq_n() { jq -n --arg c "$1" --arg s "$2" --arg u "$3" --argjson id "$4" \
  '{total_count:1,jobs:[{id:$id,name:"test",created_at:$c,started_at:$s,completed_at:$u,conclusion:"success"}]}'; }
# The six jobs wait 120, 300, 60, 600, 180 and 1000 seconds. A skipped job (created_at equal to started_at, as GitHub
# reports it) must not count as a zero-second wait, and a re-run job whose created_at was rewritten to the re-run time
# later than its earlier started_at gives a negative wait and must not count either.
jq_n "$(ts -34000)" "$(ts -33880)" "$(ts -30000)" 101 > "$FIX/jobs-101.json"
jq -n --arg c "$(ts -20000)" --arg s "$(ts -19700)" --arg u "$(ts -18000)" --arg sc "$(ts -20000)" \
  --arg rc "$(ts -10000)" --arg rs "$(ts -10600)" --arg ru "$(ts -9000)" \
  '{total_count:3,jobs:[{id:102,name:"test",created_at:$c,started_at:$s,completed_at:$u,conclusion:"success"},
    {id:103,name:"Label by CI result",created_at:$sc,started_at:$sc,completed_at:$sc,conclusion:"skipped"},
    {id:104,name:"test",created_at:$rc,started_at:$rs,completed_at:$ru,conclusion:"success"}]}' > "$FIX/jobs-102.json"
jq_n "$(ts -60000)" "$(ts -59940)" "$(ts -50000)" 201 > "$FIX/jobs-201.json"
# A workflow run before the pull request opened must not contribute to its queue wait (or its CI run count).
jq_n "$(ts -90000)" "$(ts -85000)" "$(ts -80000)" 204 > "$FIX/jobs-204.json"
jq_n "$(ts -40000)" "$(ts -39400)" "$(ts -35000)" 202 > "$FIX/jobs-202.json"
jq_n "$(ts -30000)" "$(ts -29820)" "$(ts -25000)" 203 > "$FIX/jobs-203.json"
jq_n "$(ts -20000)" "$(ts -19000)" "$(ts -17000)" 301 > "$FIX/jobs-301.json"
jq -n --arg t "$(ts -7800)" '
  [{event:"labeled",label:{name:"merge-approved"},created_at:$t},
   {event:"labeled",label:{name:"other"},created_at:$t}]' > "$FIX/labels-1.json"
echo '[]' > "$FIX/labels-2.json"
jq -n --arg t "$(ts -8600)" '
  [{event:"labeled",label:{name:"merge-approved"},created_at:$t}]' > "$FIX/labels-3.json"
jq -n --arg t "$(ts -7500)" '
  [{id:11,body:"not the command",created_at:$t,user:{login:"owner",type:"User"}}]' > "$FIX/comments-1.json"
jq -n --arg t "$(ts -19800)" '
  [{id:21,body:"/merge",created_at:$t,user:{login:"owner",type:"User"}},
   {id:22,body:"/merge please",created_at:$t,user:{login:"owner",type:"User"}}]' > "$FIX/comments-2.json"
jq -n --arg t "$(ts -4000)" '
  [{id:31,body:"  /merge  ",created_at:$t,user:{login:"owner",type:"User"}}]' > "$FIX/comments-3.json"
{
  jq -nc --arg t "$(ts -10000)" '{time:$t,project:"Acme",issue:"DEV-1",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -9000)" '{time:$t,project:"Acme",issue:"DEV-1",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -20000)" '{time:$t,project:"Acme",issue:"DEV-2",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -30000)" '{time:$t,project:"Acme",issue:"DEV-3",stage:"merge",result:"approval voided: PR diff changed (head moved)"}'
  jq -nc --arg t "$(ts -40000)" '{time:$t,project:"Acme",issue:"DEV-4",stage:"clear-approval",result:"approval cleared: PR diff changed (base moved) (PR 3)"}'
  jq -nc --arg t "$(ts -50000)" '{time:$t,project:"Acme",issue:"DEV-5",stage:"merge",result:"merged PR 3"}'
  jq -nc --arg t "$(ts -60000)" '{time:$t,project:"Other",issue:"OTH-1",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -2592000)" '{time:$t,project:"Acme",issue:"DEV-6",stage:"merge",result:"approval kept: only base moved"}'
} > "$SFT/logs/factory.jsonl"

pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
run() { env FACTORY_SF="$SFT" STUB_FIX="$FIX" "$D/bin/merge-metrics.sh" "$@"; }
: > "$CALL_LOG"

echo "--- 1. every number from the three-pull-request fixture"
run --json > "$T/j1" 2>"$T/e1"; rc=$?
ok "the report exits 0 and is valid JSON" "[ $rc = 0 ] && jq -e 'type==\"object\"' '$T/j1' >/dev/null"
ok "updates from main: mean 1, total 3, max 2" "jq -e '.updates_from_main.value==1 and .updates_from_main.total==3 and .updates_from_main.max==2 and .updates_from_main.n==3 and .updates_from_main.missing==false' '$T/j1' >/dev/null"
ok "CI runs per pull request: mean 2, total 6" "jq -e '.ci_runs.value==2 and .ci_runs.total==6 and .ci_runs.n==3 and .ci_runs.missing==false' '$T/j1' >/dev/null"
ok "runner queue wait: mean 376.67, median 180, slowest tenth 1000, skipped and negative re-run waits left out" "jq -e '.runner_queue_wait_seconds.mean==376.67 and .runner_queue_wait_seconds.median==180 and .runner_queue_wait_seconds.p90==1000 and .runner_queue_wait_seconds.n==6' '$T/j1' >/dev/null"
ok "approvals kept and cancelled come from the log for this project and window, counting a kept retry once" "jq -e '.approvals.kept==2 and .approvals.cancelled==2 and .approvals.skipped==0 and .approvals.value=={\"kept\":2,\"cancelled\":2} and .approvals.missing==false' '$T/j1' >/dev/null"
ok "opening to merge: median 54000, slowest tenth 104400" "jq -e '.open_to_merge_seconds.median==54000 and .open_to_merge_seconds.p90==104400 and .open_to_merge_seconds.value==54000 and .open_to_merge_seconds.n==3' '$T/j1' >/dev/null"
ok "last approval to merge: median 600, slowest tenth 1800" "jq -e '.approval_to_merge_seconds.median==600 and .approval_to_merge_seconds.p90==1800 and .approval_to_merge_seconds.value==600 and .approval_to_merge_seconds.n==3 and .missing.approval==0' '$T/j1' >/dev/null"
run > "$T/t1" 2>"$T/te1"; rc=$?
ok "plain text report exits 0 and names every number" "[ $rc = 0 ] && grep -q 'Updates from main per merged pull request: mean 1, total 3, max 2 (n=3)' '$T/t1' && grep -q 'CI runs per merged pull request: mean 2, total 6 (n=3)' '$T/t1' && grep -q 'Wait for a free test machine (seconds): mean 376.67, median 180, slowest tenth 1000 (n=6)' '$T/t1' && grep -q 'Approvals kept and cancelled: kept 2, cancelled 2' '$T/t1' && grep -q 'Opening to merge (seconds): median 54000, slowest tenth 104400 (n=3)' '$T/t1' && grep -q 'Last approval to merge (seconds): median 600, slowest tenth 1800 (n=3)' '$T/t1'"
ok "the report is not truncated when fewer than --limit pull requests were fetched" "jq -e '.truncated==false and .missing.truncated==false' '$T/j1' >/dev/null"

echo "--- 2. approval precedence and both signal shapes"
jq -n --arg c "$(ts -36000)" --arg m "$(ts -7200)" '[{number:1,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-1"}]' > "$FIX/list.json"
run --json > "$T/j2a" 2>"$T/e2a"; rc=$?
ok "an approval label event supplies the last approval signal (pull request 1, 600 seconds)" "[ $rc = 0 ] && jq -e '.approval_to_merge_seconds.value==600 and .approval_to_merge_seconds.n==1' '$T/j2a' >/dev/null"
jq -n --arg c "$(ts -72000)" --arg m "$(ts -18000)" '[{number:2,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-2"}]' > "$FIX/list.json"
run --json > "$T/j2b" 2>"$T/e2b"; rc=$?
ok "an exact approval command comment supplies the signal when there is no label event (pull request 2, 1800 seconds)" "[ $rc = 0 ] && jq -e '.approval_to_merge_seconds.value==1800 and .approval_to_merge_seconds.n==1' '$T/j2b' >/dev/null"
jq -n --arg c "$(ts -108000)" --arg m "$(ts -3600)" '[{number:3,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-3"}]' > "$FIX/list.json"
run --json > "$T/j2c" 2>"$T/e2c"; rc=$?
ok "the newer approval command comment outranks an older label event (pull request 3, 400 seconds)" "[ $rc = 0 ] && jq -e '.approval_to_merge_seconds.value==400 and .approval_to_merge_seconds.p90==400 and .approval_to_merge_seconds.n==1' '$T/j2c' >/dev/null"

echo "--- 3. empty period"
jq -n --arg c "$(ts -2678400)" --arg m "$(ts -2592000)" \
  '[{number:9,createdAt:$c,mergedAt:$m,headRefName:"factory/old"}]' > "$FIX/list.json"
run > "$T/t3" 2>"$T/e3"; rc=$?
ok "plain text prints the empty-period message and exits 0" "[ $rc = 0 ] && grep -q 'No merged pull requests in the last 7 days.' '$T/t3'"
ok "plain text shows no data with a reason and no zeros" "grep -q 'no data (' '$T/t3' && ! grep -q 'mean 0' '$T/t3' && ! grep -q 'kept 0' '$T/t3'"
run --json > "$T/j3" 2>"$T/e3"; rc=$?
ok "JSON empty period reports all six values as null with reasons" "[ $rc = 0 ] && jq -e '.empty==true and ([.updates_from_main,.ci_runs,.runner_queue_wait_seconds,.approvals,.open_to_merge_seconds,.approval_to_merge_seconds] | all(.value==null and .missing==true and (.reason|type)==\"string\" and (.reason|length)>0))' '$T/j3' >/dev/null"

# Restore the main fixture for the remaining GitHub checks.
jq -n --arg c1 "$(ts -36000)" --arg m1 "$(ts -7200)" \
      --arg c2 "$(ts -72000)" --arg m2 "$(ts -18000)" \
      --arg c3 "$(ts -108000)" --arg m3 "$(ts -3600)" '
  [{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
   {number:2,createdAt:$c2,mergedAt:$m2,headRefName:"factory/pr-2"},
   {number:3,createdAt:$c3,mergedAt:$m3,headRefName:"factory/pr-3"}]' > "$FIX/list.json"

echo "--- 4. failed reads exit 1 with the reason on stderr and no numbers on stdout"
for what in list commits runs events; do
  STUB_FAIL="$what" run > "$T/out4" 2> "$T/err4"; rc=$?
  ok "a failed $what read exits 1, prints the reason on stderr and nothing on stdout" "[ $rc = 1 ] && [ ! -s '$T/out4' ] && grep -q 'stub $what read failed' '$T/err4'"
done

echo "--- 5. missing data is named, never zero"
# 5a. a pull request with no approval signal.
echo '[]' > "$FIX/labels-4.json"
jq -n --arg t "$(ts -5000)" '[{id:41,body:"routine comment",created_at:$t,user:{login:"owner",type:"User"}}]' > "$FIX/comments-4.json"
jq -n --arg c "$(ts -7200)" --arg m "$(ts -3600)" '[{number:4,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-4"}]' > "$FIX/list.json"
run --json > "$T/j5a" 2>"$T/e5a"; rc=$?
ok "no approval signal is counted in missing.approval and reported as null" "[ $rc = 0 ] && jq -e '.missing.approval==1 and .approval_to_merge_seconds.value==null and .approval_to_merge_seconds.missing==true and (.approval_to_merge_seconds.reason|test(\"approval signal\"))' '$T/j5a' >/dev/null"
run > "$T/t5a" 2>&1
ok "plain text names no data and the missing approval signal" "grep -q 'Last approval to merge (seconds): no data (' '$T/t5a' && grep -q 'Pull requests with no approval signal: 1' '$T/t5a'"

# 5b. absent and unreadable logs/factory.jsonl.
mv "$SFT/logs/factory.jsonl" "$T/factory.saved"
run --json > "$T/j5b" 2>"$T/e5b"; rc=$?
ok "absent logs/factory.jsonl makes the approval counts null, not zero" "[ $rc = 0 ] && jq -e '.approvals.value==null and .approvals.missing==true and (.approvals.reason|test(\"factory.jsonl\"))' '$T/j5b' >/dev/null"
run > "$T/t5b" 2>&1
ok "plain text reports no data for the absent log" "grep -q 'Approvals kept and cancelled: no data (' '$T/t5b'"
printf 'not json\n' > "$SFT/logs/factory.jsonl"
run --json > "$T/j5c" 2>"$T/e5c"; rc=$?
ok "a log with nothing parseable makes the approval counts null, not zero" "[ $rc = 0 ] && jq -e '.approvals.value==null and .approvals.missing==true and (.approvals.reason|test(\"parseable\"))' '$T/j5c' >/dev/null"
run > "$T/t5c" 2>&1
ok "plain text reports no parseable lines for a log with only bad lines" "grep -q 'Approvals kept and cancelled: no data (' '$T/t5c' && grep -q 'parseable' '$T/t5c'"
# A mixed log: unparseable lines (including a pretty-printed multi-line object) are skipped and counted, and the
# good lines still produce both counts; a kept retry for the same ticket is counted once.
{
  jq -nc --arg t "$(ts -10000)" '{time:$t,project:"Acme",issue:"DEV-1",stage:"merge",result:"approval kept: only base moved"}'
  printf 'not json\n'
  jq -n --arg t "$(ts -10500)" '{time:$t,project:"Acme",issue:"DEV-9",stage:"health-sweep",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -11000)" '{time:$t,project:"Acme",issue:"DEV-2",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -12000)" '{time:$t,project:"Acme",issue:"DEV-1",stage:"merge",result:"approval kept: only base moved"}'
  jq -nc --arg t "$(ts -13000)" '{time:$t,project:"Acme",issue:"DEV-3",stage:"merge",result:"approval voided: PR diff changed (head moved)"}'
  printf '\n'
} > "$SFT/logs/factory.jsonl"
SKIPPED_EXPECT=$(awk 'NF { n++ } END { print n - 4 }' "$SFT/logs/factory.jsonl")
run --json > "$T/j5mixed" 2>"$T/e5mixed"; rc=$?
ok "mixed good and bad log lines skip the bad lines, count the good ones and report skipped" "[ $rc = 0 ] && jq -e --argjson skipped \"$SKIPPED_EXPECT\" '.approvals.kept==2 and .approvals.cancelled==1 and .approvals.skipped==\$skipped and .approvals.missing==false' '$T/j5mixed' >/dev/null"
run > "$T/t5mixed" 2>&1
ok "plain text reports the kept and cancelled counts and how many log lines were skipped" "grep -q 'Approvals kept and cancelled: kept 2, cancelled 1' '$T/t5mixed' && grep -q 'skipped $SKIPPED_EXPECT unparseable log line(s)' '$T/t5mixed'"
mv "$T/factory.saved" "$SFT/logs/factory.jsonl"

# 5c. a GitLab /pipelines style refusal.
mkdir -p "$T/glsf/logs"
jq -nc '{enabled:false,linear:{projects:["Gl"]},repositories:{"Gl":{forge:"gitlab",host:"gitlab.example.com",project:"acme/app",slug:"app",baseBranch:"main",path:"/tmp/app"}}}' > "$T/glsf/intake-policy.json"
jq -n --arg t "$(ts -3600)" '{time:$t,project:"Gl",issue:"DEV-1",stage:"merge",result:"approval kept: only base moved"}' > "$T/glsf/logs/factory.jsonl"
jq -n --arg c "$(ts -18000)" --arg m "$(ts -3600)" \
  '[{iid:1,created_at:$c,merged_at:$m,source_branch:"factory/pr-1"}]' > "$FIX/gl-list.json"
jq -n --arg c "$(ts -14400)" --arg u "$(ts -12600)" \
  '[{id:900,iid:12,sha:"abc123",status:"success",source:"push",created_at:$c,updated_at:$u}]' > "$FIX/gl-pipelines.json"
jq -n --arg t "$(ts -7200)" '[{action:"add",label:{name:"merge-approved"},created_at:$t}]' > "$FIX/gl-labels.json"
echo '[]' > "$FIX/gl-notes.json"
run_gl() { env FACTORY_SF="$T/glsf" STUB_FIX="$FIX" "$D/bin/merge-metrics.sh" "$@"; }
STUB_GL_FAIL=pipelines run_gl --json > "$T/j5d" 2>"$T/e5d"; rc=$?
ok "a GitLab pipelines 403 refusal reports CI runs as null with a reason and counts the left-out PR" "[ $rc = 0 ] && jq -e '.ci_runs.value==null and .ci_runs.missing==true and (.ci_runs.reason|test(\"403|refused\")) and (.ci_runs.reason|test(\"1 merged pull request\")) and .ci_runs.omitted==1 and .runner_queue_wait_seconds.omitted==1' '$T/j5d' >/dev/null"
STUB_GL_FAIL=pipelines run_gl > "$T/t5d" 2>&1
ok "plain text names the refusal as no data and says how many PRs were left out" "grep -q 'CI runs per merged pull request: no data (' '$T/t5d' && grep -q 'refused' '$T/t5d' && grep -q '1 merged pull request(s).*left out' '$T/t5d'"
ok "GitLab reports updates from main as no equivalent, not zero" "jq -e '.updates_from_main.value==null and (.updates_from_main.reason|test(\"no equivalent\"))' '$T/j5d' >/dev/null"
run_gl --json > "$T/j5e" 2>"$T/e5e"; rc=$?
ok "GitLab pipelines still count CI runs and report runner queue wait as no equivalent" "[ $rc = 0 ] && jq -e '.ci_runs.value==1 and .ci_runs.n==1 and .ci_runs.missing==false and .runner_queue_wait_seconds.value==null and (.runner_queue_wait_seconds.reason|test(\"no equivalent\")) and .open_to_merge_seconds.value==14400 and .approval_to_merge_seconds.value==3600' '$T/j5e' >/dev/null"
STUB_GL_FAIL=pipelines STUB_GL_PIPELINES_ERR='glab: 500 Internal Server Error' run_gl --json > "$T/o5f" 2>"$T/e5f"; rc=$?
ok "a GitLab pipelines 500 is a failed read (exit 1, no numbers), not a refusal" "[ $rc = 1 ] && [ ! -s '$T/o5f' ] && grep -q 'could not read CI runs' '$T/e5f'"

echo "--- 6. truncated period"
jq -n --arg c1 "$(ts -36000)" --arg m1 "$(ts -7200)" \
      --arg c2 "$(ts -72000)" --arg m2 "$(ts -18000)" \
      --arg c3 "$(ts -108000)" --arg m3 "$(ts -3600)" '
  [{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
   {number:2,createdAt:$c2,mergedAt:$m2,headRefName:"factory/pr-2"},
   {number:3,createdAt:$c3,mergedAt:$m3,headRefName:"factory/pr-3"}]' > "$FIX/list.json"
run --limit 2 --json > "$T/j6" 2>"$T/e6"; rc=$?
ok "a full page whose oldest mergedAt is inside the window is reported as truncated" "[ $rc = 0 ] && jq -e '.truncated==true and .missing.truncated==true and (.truncation_reason|test(\"truncated\"))' '$T/j6' >/dev/null"
run --limit 2 > "$T/t6" 2>&1
ok "plain text says the period is truncated" "grep -q 'truncated' '$T/t6'"
# A full page whose fetched entries all merged before the cutoff can still miss an older PR merged inside the window,
# because gh pr list is ordered by creation date. Any full page must be flagged.
jq -n --arg c1 "$(ts -36000)" --arg m1 "$(ts -7200)" \
      --arg c2 "$(ts -900000)" --arg m2 "$(ts -800000)" \
  '[{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
    {number:2,createdAt:$c2,mergedAt:$m2,headRefName:"factory/old"}]' > "$FIX/list.json"
run --limit 2 --json > "$T/j6b" 2>"$T/e6b"; rc=$?
ok "a full page is truncated even when every fetched PR merged before the cutoff" "[ $rc = 0 ] && jq -e '.truncated==true and .missing.truncated==true and .merged==1 and (.truncation_reason|test(\"truncated\"))' '$T/j6b' >/dev/null"
# Restore the main list for the sections below.
jq -n --arg c1 "$(ts -36000)" --arg m1 "$(ts -7200)" \
      --arg c2 "$(ts -72000)" --arg m2 "$(ts -18000)" \
      --arg c3 "$(ts -108000)" --arg m3 "$(ts -3600)" '
  [{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
   {number:2,createdAt:$c2,mergedAt:$m2,headRefName:"factory/pr-2"},
   {number:3,createdAt:$c3,mergedAt:$m3,headRefName:"factory/pr-3"}]' > "$FIX/list.json"

echo "--- 7. read-only"
: > "$CALL_LOG"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
TREE0=$(tree_stat "$SFT")
run > "$T/t7" 2>&1; rc=$?
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
TREE1=$(tree_stat "$SFT")
ok "the run exits 0" "[ $rc = 0 ]"
ok "no write subcommand reached gh" "! grep -Eq 'pr edit|pr comment|pr merge|label create|api -X' '$CALL_LOG'"
ok "orca was never called" "! grep -q '^orca ' '$CALL_LOG'"
ok "the factory tree is unchanged" "[ \"\$TREE0\" = \"\$TREE1\" ]"

echo "--- 8. arguments"
run --help > "$T/o8" 2>&1; rc=$?
ok "--help exits 0 and prints usage" "[ $rc = 0 ] && grep -q 'usage: merge-metrics.sh' '$T/o8'"
run --bogus > "$T/o8" 2>&1; rc=$?
ok "an unknown argument exits 2" "[ $rc = 2 ] && grep -q 'unknown argument' '$T/o8'"
for bad in 0 -1 abc; do
  run --days "$bad" > "$T/o8" 2>&1; rc=$?
  ok "--days $bad exits 2" "[ $rc = 2 ] && grep -q 'must be a positive integer' '$T/o8'"
done
run --limit 0 > "$T/o8" 2>&1; rc=$?
ok "--limit 0 exits 2" "[ $rc = 2 ]"
run --project Acme --json > "$T/j8p" 2>"$T/e8p"; rc=$?
ok "--project selects the repository from the policy" "[ $rc = 0 ] && jq -e '.project==\"Acme\" and .updates_from_main.total==3' '$T/j8p' >/dev/null"
run --project Missing --json > "$T/o8" 2>"$T/e8p"; rc=$?
ok "an unknown --project exits 2" "[ $rc = 2 ]"

echo "--- 9. percentiles by nearest rank"
run --json > "$T/j9pre" 2>/dev/null
ok "p50 and p90 by nearest rank differ from the naive average of 62400" "jq -e '.open_to_merge_seconds.median==54000 and .open_to_merge_seconds.p90==104400 and .open_to_merge_seconds.median!=62400 and .open_to_merge_seconds.p90!=62400' '$T/j9pre' >/dev/null"
# Single-value fixture: one pull request, one CI run, one approval signal.
jq -n --arg c "$(ts -7200)" --arg m "$(ts -3600)" '[{number:1,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-1"}]' > "$FIX/list.json"
jq -n --arg t "$(ts -6000)" '[{sha:"c1a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}}]' > "$FIX/commits-1.json"
jq -n --arg c "$(ts -5400)" \
  '{total_count:1,workflow_runs:[{id:401,name:"CI",created_at:$c,run_started_at:$c,updated_at:$c,head_sha:"sha1",conclusion:"success"}]}' > "$FIX/runs-1.json"
jq_n "$(ts -5400)" "$(ts -5150)" "$(ts -5000)" 401 > "$FIX/jobs-401.json"
jq -n --arg t "$(ts -3700)" '[{event:"labeled",label:{name:"merge-approved"},created_at:$t}]' > "$FIX/labels-1.json"
echo '[]' > "$FIX/comments-1.json"
run --json > "$T/j9" 2>"$T/e9"; rc=$?
ok "a single value is its own p50 and p90" "[ $rc = 0 ] && jq -e '.open_to_merge_seconds.median==3600 and .open_to_merge_seconds.p90==3600 and .runner_queue_wait_seconds.mean==250 and .runner_queue_wait_seconds.median==250 and .runner_queue_wait_seconds.p90==250 and .approval_to_merge_seconds.median==100 and .approval_to_merge_seconds.p90==100' '$T/j9' >/dev/null"

echo "--- 10. reviewer findings: empty CI runs, approval author, refused reads"
# 10a. A merged PR with no CI runs counts as zero in the CI runs mean instead of being left out.
jq -n --arg c "$(ts -10000)" --arg m "$(ts -5000)" '[{number:5,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-5"}]' > "$FIX/list.json"
jq -n --arg t "$(ts -9000)" '[{sha:"c5a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}}]' > "$FIX/commits-5.json"
jq -n '{total_count:0,workflow_runs:[]}' > "$FIX/runs-5.json"
echo '[]' > "$FIX/labels-5.json"
echo '[]' > "$FIX/comments-5.json"
run --json > "$T/j10a" 2>"$T/e10a"; rc=$?
ok "a PR with no CI runs counts as zero in the CI runs mean (n=1, value 0, not missing)" "[ $rc = 0 ] && jq -e '.ci_runs.value==0 and .ci_runs.total==0 and .ci_runs.n==1 and .ci_runs.missing==false' '$T/j10a' >/dev/null"
jq -n --arg c1 "$(ts -7200)" --arg m1 "$(ts -3600)" --arg c5 "$(ts -10000)" --arg m5 "$(ts -5000)" \
  '[{number:1,createdAt:$c1,mergedAt:$m1,headRefName:"factory/pr-1"},
    {number:5,createdAt:$c5,mergedAt:$m5,headRefName:"factory/pr-5"}]' > "$FIX/list.json"
run --json > "$T/j10b" 2>"$T/e10b"; rc=$?
ok "an empty-runs PR lowers the CI runs mean (one PR with 1 run and one with 0 gives mean 0.5, n=2)" "[ $rc = 0 ] && jq -e '.ci_runs.value==0.5 and .ci_runs.total==1 and .ci_runs.n==2 and .ci_runs.missing==false' '$T/j10b' >/dev/null"

# 10b. Approval command comments count only from the factory account, like bin/approval.sh.
jq -n --arg c "$(ts -7200)" --arg m "$(ts -3600)" '[{number:6,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-6"}]' > "$FIX/list.json"
jq -n --arg t "$(ts -6000)" '[{sha:"c6a",parents:[{sha:"base"}],commit:{message:"one",committer:{date:$t}}}]' > "$FIX/commits-6.json"
jq -n '{total_count:0,workflow_runs:[]}' > "$FIX/runs-6.json"
echo '[]' > "$FIX/labels-6.json"
jq -n --arg t "$(ts -5000)" '
  [{id:61,body:"/merge",created_at:$t,user:{login:"someone",type:"User"}},
   {id:62,body:"/merge",created_at:$t,user:{login:"factory-bot",type:"Bot"}}]' > "$FIX/comments-6.json"
run --json > "$T/j10c" 2>"$T/e10c"; rc=$?
ok "an approval command from another account is ignored and counted as no approval signal" "[ $rc = 0 ] && jq -e '.missing.approval==1 and .approval_to_merge_seconds.value==null and .approval_to_merge_seconds.missing==true' '$T/j10c' >/dev/null"

# 10c. A GitHub 403 rate limit, a connection refused and a failed jobs read are failures, never a silent refusal.
for err in 'gh: HTTP 403: API rate limit exceeded' 'Get https://api.github.com: dial tcp: connection refused'; do
  STUB_FAIL=runs STUB_RUNS_ERR="$err" run --json > "$T/o10d" 2>"$T/e10d"; rc=$?
  ok "a failed GitHub runs read ($err) exits 1 with reasons on stderr and no numbers" "[ $rc = 1 ] && [ ! -s '$T/o10d' ] && grep -q 'could not read CI runs' '$T/e10d'"
done
jq -n --arg c "$(ts -7200)" --arg m "$(ts -3600)" '[{number:1,createdAt:$c,mergedAt:$m,headRefName:"factory/pr-1"}]' > "$FIX/list.json"
STUB_FAIL="jobs" run --json > "$T/o10e" 2>"$T/e10e"; rc=$?
ok "a failed workflow jobs read exits 1 with no numbers" "[ $rc = 1 ] && [ ! -s '$T/o10e' ] && grep -q 'could not read CI runs' '$T/e10e'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
