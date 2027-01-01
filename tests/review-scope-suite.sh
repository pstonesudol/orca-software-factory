#!/bin/bash
# tests/review-scope-suite.sh [REPO_DIR]
# Tests for bin/review-scope.sh: approved base lookup, findings, range shape, fail closed and
# code/skip classification, line limit, state file handling and held verdicts. Uses a fake HOME,
# throwaway git repositories with a local bare origin, and stub gh/orca; never touches the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-scope.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
exit 0
EOS
chmod +x "$T/stub/"*
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true | .review.shortReview.enabled=true | .review.shortReview.maxChangedLines=100 | .review.shortReview.trialCount=10' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
mkdir -p "$SF/state" "$HOME/orca/workspaces/test-app"

setup_case() { # KEY
  local k=$1
  O="$T/origin-$k.git"; SEED="$T/seed-$k"
  git init -q --bare -b main "$O"
  git init -q -b main "$SEED"
  git -C "$SEED" config user.email factory@example.com
  git -C "$SEED" config user.name "Software Factory"
  printf 'base\n' > "$SEED/base.sh"
  git -C "$SEED" add base.sh
  git -C "$SEED" commit -q -m init
  git -C "$SEED" remote add origin "$O"
  git -C "$SEED" push -q origin main
  W="$HOME/orca/workspaces/test-app/$(printf '%s' "$k" | tr '[:upper:]' '[:lower:]')-wt"
  rm -rf "$W"
  git clone -q "$O" "$W"
  git -C "$W" config user.email factory@example.com
  git -C "$W" config user.name "Software Factory"
  BASE=$(git -C "$W" rev-parse HEAD)
}

commit_all() { # W MESSAGE
  git -C "$1" add -A
  git -C "$1" commit -q -m "$2"
  git -C "$1" rev-parse HEAD
}

claim_ok() { # KEY APPROVED [EXTRA_JQ]
  local k=$1 a=$2 extra=${3:-}
  mkdir -p "$SF/state/claims/test-app/$k"
  jq -n --arg k "$k" --arg a "$a" '{issue:$k,stage:"review",reviewApproved:false,reviewRounds:{pr:5,rounds:[{round:1,verdict:"APPROVED",head:$a}],findings:[]}}' > "$SF/state/claims/test-app/$k/state.json"
  if [ -n "$extra" ]; then
    jq "$extra" "$SF/state/claims/test-app/$k/state.json" > "$T/c.tmp" && mv "$T/c.tmp" "$SF/state/claims/test-app/$k/state.json"
  fi
}
claim_file() { printf '%s\n' "$SF/state/claims/test-app/$1/state.json"; }
decide_out() { # KEY HEAD
  "$SF/bin/review-scope.sh" decide "$1" 5 "$2" 2>&1
}
lines_out() { # KEY BASE HEAD
  "$SF/bin/review-scope.sh" lines "$1" "$2" "$3" 2>&1
}

echo "--- approved base comes from the latest recorded round, never reviewApproved"
setup_case C1
( cd "$W" && printf 'echo one\n' >> base.sh ) && H=$(commit_all "$W" "small change")
claim_ok C1 "$BASE" '.reviewApproved=false | .reviewPostedHead=null'
out=$(decide_out C1 "$H"); rc=$?
ok "approved base: small linear change is short" "[ $rc = 0 ] && [ \"\$out\" = 'short $BASE' ]"
ok "approved base: records reviewMode, head and base" "jq -e --arg h '$H' --arg b '$BASE' '.reviewMode==\"short\" and .reviewScopeHead==\$h and .reviewShortBase==\$b' \"\$(claim_file C1)\" >/dev/null"
ok "approved base: writes non-empty scope files" "[ -s '$SF/tmp/C1-short-scope.tsv' ] && [ -s '$SF/tmp/C1-short-scope.diff' ]"

claim_ok C1 "$H" '.reviewApproved=true | .reviewPostedHead="'$H'"'
out=$(decide_out C1 "$H")
ok "re-reviewing the already approved head is full and not a short empty range" "[ \"\$out\" = 'full same-head' ] && jq -e '.reviewMode==\"full\" and (has(\"reviewShortBase\")|not)' \"\$(claim_file C1)\" >/dev/null"

# latest round changes requested, even with APPROVED fullVerdict metadata
setup_case C2
( cd "$W" && printf 'echo two\n' >> base.sh ) && H=$(commit_all "$W" "small change")
mkdir -p "$SF/state/claims/test-app/C2"
jq -n --arg b "$BASE" '{issue:"C2",stage:"review",reviewRounds:{pr:5,rounds:[{round:1,verdict:"CHANGES_REQUESTED",fullVerdict:"APPROVED",head:$b}],findings:[]}}' > "$SF/state/claims/test-app/C2/state.json"
out=$(decide_out C2 "$H")
ok "changes requested latest round is never a short base" "printf '%s\n' \"\$out\" | grep -q '^full ' && jq -e '.reviewMode==\"full\" and (has(\"reviewShortBase\")|not)' \"\$(claim_file C2)\" >/dev/null"
# missing or unreadable reviewRounds
jq 'del(.reviewRounds)' "$(claim_file C2)" > "$T/c.tmp" && mv "$T/c.tmp" "$(claim_file C2)"
out=$(decide_out C2 "$H")
ok "missing reviewRounds is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- findings: only an open blocking finding forces full"
setup_case C3
( cd "$W" && printf 'echo three\n' >> base.sh ) && H=$(commit_all "$W" "small change")
claim_ok C3 "$BASE" '.reviewRounds.findings=[{"id":"F1","status":"open","blocking":false,"text":"minor"}]'
out=$(decide_out C3 "$H")
ok "open minor finding alone stays short" "printf '%s\n' \"\$out\" | grep -q '^short '"
claim_ok C3 "$BASE" '.reviewRounds.findings=[{"id":"F1","status":"open","blocking":true,"text":"blocking"}]'
out=$(decide_out C3 "$H")
ok "open blocking finding forces full" "printf '%s\n' \"\$out\" | grep -q '^full '"
claim_ok C3 "$BASE" '.reviewRounds.findings="not-an-array"'
out=$(decide_out C3 "$H")
ok "unreadable findings forces full" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- range shapes"
# clean base merge only
setup_case C4
( cd "$W" && printf 'own\n' > own.sh && git add own.sh && git commit -q -m "own" ) && A=$(git -C "$W" rev-parse HEAD)
BASE_CLONE="$T/base-C4"; git clone -q "$O" "$BASE_CLONE"; git -C "$BASE_CLONE" config user.email factory@example.com; git -C "$BASE_CLONE" config user.name "Software Factory"
printf 'other\n' >> "$BASE_CLONE/base.sh"; git -C "$BASE_CLONE" add base.sh; git -C "$BASE_CLONE" commit -q -m "base moves"; git -C "$BASE_CLONE" push -q origin main
git -C "$W" fetch -q origin main
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" merge -q --no-edit origin/main
M=$(git -C "$W" rev-parse HEAD)
claim_ok C4 "$A"
out=$(decide_out C4 "$M")
ok "clean base merge only is short" "printf '%s\n' \"\$out\" | grep -q '^short $A$'"
LINES_C4=$("$SF/bin/review-scope.sh" lines C4 "$A" "$M")
ok "base merge only has zero lines and an empty file list" "[ '$LINES_C4' = 0 ] && [ ! -s '$SF/tmp/C4-short-scope.tsv' ]"

# small fix then clean base merge
setup_case C5
( cd "$W" && printf 'own\n' > own.sh && git add own.sh && git commit -q -m "own" ) && A=$(git -C "$W" rev-parse HEAD)
( cd "$W" && printf 'fix\n' >> own.sh && git add own.sh && git commit -q -m "fix" )
BASE_CLONE="$T/base-C5"; git clone -q "$O" "$BASE_CLONE"; git -C "$BASE_CLONE" config user.email factory@example.com; git -C "$BASE_CLONE" config user.name "Software Factory"
printf 'other\n' >> "$BASE_CLONE/base.sh"; git -C "$BASE_CLONE" add base.sh; git -C "$BASE_CLONE" commit -q -m "base moves"; git -C "$BASE_CLONE" push -q origin main
git -C "$W" fetch -q origin main
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" merge -q --no-edit origin/main
M=$(git -C "$W" rev-parse HEAD)
claim_ok C5 "$A"
out=$(decide_out C5 "$M")
ok "small fix then base merge is full mixed-range" "printf '%s\n' \"\$out\" | grep -q '^full mixed-range$'"

# clean base merge then small fix
setup_case C6
( cd "$W" && printf 'own\n' > own.sh && git add own.sh && git commit -q -m "own" ) && A=$(git -C "$W" rev-parse HEAD)
BASE_CLONE="$T/base-C6"; git clone -q "$O" "$BASE_CLONE"; git -C "$BASE_CLONE" config user.email factory@example.com; git -C "$BASE_CLONE" config user.name "Software Factory"
printf 'other\n' >> "$BASE_CLONE/base.sh"; git -C "$BASE_CLONE" add base.sh; git -C "$BASE_CLONE" commit -q -m "base moves"; git -C "$BASE_CLONE" push -q origin main
git -C "$W" fetch -q origin main
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" merge -q --no-edit origin/main
( cd "$W" && printf 'fix\n' >> own.sh && git add own.sh && git commit -q -m "fix" ) && M=$(git -C "$W" rev-parse HEAD)
claim_ok C6 "$A"
out=$(decide_out C6 "$M")
ok "base merge then small fix is full mixed-range" "printf '%s\n' \"\$out\" | grep -q '^full mixed-range$'"

# hand resolved base merge
setup_case C7
( cd "$W" && printf 'one\n' > conflict.sh && git add conflict.sh && git commit -q -m "own conflict file" ) && A=$(git -C "$W" rev-parse HEAD)
BASE_CLONE="$T/base-C7"; git clone -q "$O" "$BASE_CLONE"; git -C "$BASE_CLONE" config user.email factory@example.com; git -C "$BASE_CLONE" config user.name "Software Factory"
printf 'base version\n' > "$BASE_CLONE/conflict.sh"; git -C "$BASE_CLONE" add conflict.sh; git -C "$BASE_CLONE" commit -q -m "base conflict"; git -C "$BASE_CLONE" push -q origin main
git -C "$W" fetch -q origin main
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" merge origin/main >/dev/null 2>&1 || true
printf 'resolved\n' > "$W/conflict.sh"; git -C "$W" add conflict.sh
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" commit -q -m "resolve"
M=$(git -C "$W" rev-parse HEAD)
claim_ok C7 "$A"
out=$(decide_out C7 "$M")
ok "hand resolved base merge is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

# merge of a branch other than base
setup_case C8
( cd "$W" && printf 'own\n' > own.sh && git add own.sh && git commit -q -m "own" ) && A=$(git -C "$W" rev-parse HEAD)
git -C "$W" checkout -q -b other
( cd "$W" && printf 'other\n' > other.sh && git add other.sh && git commit -q -m "other branch" )
git -C "$W" checkout -q main
git -C "$W" -c user.email=factory@example.com -c user.name="Software Factory" merge -q --no-ff --no-edit other
M=$(git -C "$W" rev-parse HEAD)
claim_ok C8 "$A"
out=$(decide_out C8 "$M")
ok "merge of another branch is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

# rewritten history and missing object
setup_case C9
( cd "$W" && printf 'one\n' > one.sh && git add one.sh && git commit -q -m "one" ) && A=$(git -C "$W" rev-parse HEAD)
( cd "$W" && printf 'two\n' >> one.sh && git add one.sh && git commit -q --amend -m "amended" ) && H=$(git -C "$W" rev-parse HEAD)
claim_ok C9 "$A"
out=$(decide_out C9 "$H")
ok "rewritten history is full" "printf '%s\n' \"\$out\" | grep -q '^full '"
claim_ok C9 1111111111111111111111111111111111111111
out=$(decide_out C9 "$H")
ok "missing approved object is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- fail closed patterns"
setup_case C10
claim_ok C10 "$BASE"
for p in db/migration/x.sh src/migration/x.sh migrations/x.sh migrate/x.sh x_migration.sql docs/migration/notes.md .github/workflows/ci.yml .gitlab-ci.yml .gitlab/ci/deploy.yml nested/.gitlab-ci.yml notes.txt.secret key.pem secrets/prod.json config/secrets/db.yml credentials/token.sh .claude/settings.json .claude/settings.local.json opencode.json nested/opencode.jsonc .claude.json .mcp.json .cursorrules .windsurfrules; do
  git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
  mkdir -p "$W/$(dirname "$p")"; printf 'x\n' > "$W/$p"
  H=$(commit_all "$W" "add $p")
  out=$(decide_out C10 "$H")
  ok "fail closed pattern is full: $p" "printf '%s\n' \"\$out\" | grep -q '^full '"
done
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
chmod +x "$W/base.sh"; H=$(commit_all "$W" "mode change")
out=$(decide_out C10 "$H")
ok "mode change is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- code list and line counting"
setup_case C11
claim_ok C11 "$BASE"
mkdir -p "$W/shim" "$W/docs/assets/src" "$W/docs/status-examples" "$W/policy" "$W/automations"
printf '#!/bin/bash\necho 1\necho 2\n' > "$W/one.sh"
printf 'a\nb\n' > "$W/two.mjs"
printf '#!/bin/sh\nexit 0\n' > "$W/shim/gh"
printf 'x\ny\nz\nw\n' > "$W/docs/assets/build-hero.sh"
printf 'ofk\n' > "$W/docs/assets/src/roles.ofk"
printf '{}\n' > "$W/docs/status-examples/working.json"
printf '{}\n' > "$W/policy/intake-policy.example.json"
printf 'k: v\n' > "$W/config.yml"
printf 'prompt line\n' > "$W/automations/health-sweep.txt"
H=$(commit_all "$W" "code list files")
out=$(decide_out C11 "$H")
ok "code list files are short below the limit" "printf '%s\n' \"\$out\" | grep -q '^short '"
count=$(lines_out C11 "$BASE" "$H")
ok "lines counts every listed code file (16 lines)" "[ \"$count\" = 16 ]"

setup_case C12
claim_ok C12 "$BASE"
mkdir -p "$W/docs/assets"
i=1; : > "$W/docs/assets/big.sh"; while [ $i -le 150 ]; do printf 'echo %s\n' "$i" >> "$W/docs/assets/big.sh"; i=$((i+1)); done
H=$(commit_all "$W" "big docs script")
out=$(decide_out C12 "$H")
ok "a 150 line script under docs is full on the line limit" "printf '%s\n' \"\$out\" | grep -q '^full '"
ok "lines reports 150 for the docs script" "[ \"\$(lines_out C12 \"$BASE\" \"$H\")\" = 150 ]"

echo "--- skip list"
setup_case C13
claim_ok C13 "$BASE"
i=1; : > "$W/big.md"; while [ $i -le 500 ]; do printf 'line %s\n' "$i" >> "$W/big.md"; i=$((i+1)); done
printf 'rst\n' > "$W/notes.rst"; printf 'txt\n' > "$W/notes.txt"
printf '<svg></svg>\n' > "$W/pic.svg"; printf '\377PNG\r\n' > "$W/pic.png"
printf 'echo 1\necho 2\necho 3\necho 4\necho 5\n' > "$W/five.sh"
H=$(commit_all "$W" "docs and images plus small script")
ok "skip list adds zero lines and a 500 line md plus 5 line sh counts 5" "[ \"\$(lines_out C13 \"$BASE\" \"$H\")\" = 5 ]"
out=$(decide_out C13 "$H")
ok "documentation and image changes stay short" "printf '%s\n' \"\$out\" | grep -q '^short '"

echo "--- neither list"
setup_case C14
claim_ok C14 "$BASE"
for p in LICENSE VERSION Makefile yarn.lock thing.xyz foo blob.bin; do
  git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
  if [ "$p" = blob.bin ]; then printf '\000\001\002' > "$W/$p"; else printf 'x\n' > "$W/$p"; fi
  H=$(commit_all "$W" "add $p")
  out=$(decide_out C14 "$H")
  ok "unclassified file is full: $p" "printf '%s\n' \"\$out\" | grep -q '^full unclassified'"
done
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
printf '1\n2\n3\n' > "$W/package-lock.json"; H=$(commit_all "$W" "lock json")
ok "package-lock.json counts as code" "[ \"\$(lines_out C14 \"$BASE\" \"$H\")\" = 3 ]"
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
printf 'move\n' > "$W/oldfile.sh"; H0=$(commit_all "$W" "add old"); claim_ok C14 "$H0"
git -C "$W" mv oldfile.sh newfile.sh; H=$(commit_all "$W" "rename")
out=$(decide_out C14 "$H")
ok "rename is full" "printf '%s\n' \"\$out\" | grep -q '^full '"
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
ln -s base.sh "$W/link"; H=$(commit_all "$W" "symlink")
out=$(decide_out C14 "$H")
ok "symlink is full" "printf '%s\n' \"\$out\" | grep -q '^full '"
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
git -C "$W" update-index --add --cacheinfo "160000,$BASE,submod"; H=$(git -C "$W" commit -q -m "submodule" && git -C "$W" rev-parse HEAD)
out=$(decide_out C14 "$H")
ok "submodule change is full" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- line limit"
setup_case C15
claim_ok C15 "$BASE"
i=1; : > "$W/ninety-nine.sh"; while [ $i -le 99 ]; do printf 'echo %s\n' "$i" >> "$W/ninety-nine.sh"; i=$((i+1)); done
H=$(commit_all "$W" "99 lines")
out=$(decide_out C15 "$H")
ok "99 counted lines is short with max 100" "printf '%s\n' \"\$out\" | grep -q '^short '"
git -C "$W" reset -q --hard "$BASE"; git -C "$W" clean -fdq
i=1; : > "$W/hundred.sh"; while [ $i -le 100 ]; do printf 'echo %s\n' "$i" >> "$W/hundred.sh"; i=$((i+1)); done
H=$(commit_all "$W" "100 lines")
out=$(decide_out C15 "$H")
ok "100 counted lines is full with max 100" "printf '%s\n' \"\$out\" | grep -q '^full '"

echo "--- state file"
setup_case C16
claim_ok C16 "$BASE"
( cd "$W" && printf 'echo one\n' >> base.sh ) && H=$(commit_all "$W" "small change")
STATE="$SF/state/short-review.json"
rm -f "$STATE"
out=$(decide_out C16 "$H")
ok "missing state file is fresh zero state and stays short" "printf '%s\n' \"\$out\" | grep -q '^short '"
ok "decide does not create the missing state file" "[ ! -e '$STATE' ]"
for content in "" "not json" "[]" '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":"no","scopes":[]}' '{"shortReviewsUsed":-1,"missesTotal":0,"sameMisses":{},"stopped":false,"scopes":[]}' '{"shortReviewsUsed":"0","missesTotal":0,"sameMisses":{},"stopped":false,"scopes":[]}'; do
  printf '%s' "$content" > "$STATE"; cp "$STATE" "$T/state.before"
  out=$(decide_out C16 "$H")
  if [ "$content" = "" ]; then label=empty; elif [ "$content" = "not json" ]; then label=invalid; elif [ "$content" = "[]" ]; then label=array; elif [[ "$content" == *'"stopped":"no"'* ]]; then label=stopped-string; elif [[ "$content" == *'-1'* ]]; then label=negative; else label=used-string; fi
  ok "malformed state file is full stopped and unchanged: $label" "printf '%s\n' \"\$out\" | grep -q '^full stopped' && cmp -s '$STATE' '$T/state.before'"
done
printf '%s' '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":true,"stoppedReason":"two-misses","stoppedAt":"2026-01-01T00:00:00Z","scopes":[]}' > "$STATE"
out=$(decide_out C16 "$H")
ok "stopped state is full" "printf '%s\n' \"\$out\" | grep -q '^full stopped'"
printf '%s' '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[],"pendingReports":[{"key":"C16","kind":"miss","file":"/tmp/report.md","pr":"5","head":"abc"}]}' > "$STATE"
out=$(decide_out C16 "$H")
ok "pending owner report forces a full review" "printf '%s\n' \"\$out\" | grep -q '^full owner-report-pending'"
printf '%s' '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[],"pendingReports":"bad"}' > "$STATE"
out=$(decide_out C16 "$H")
ok "malformed pending owner reports are full stopped" "printf '%s\n' \"\$out\" | grep -q '^full stopped'"
if [ "$(id -u)" != 0 ]; then
  printf '%s' '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":false,"scopes":[]}' > "$STATE"; chmod 000 "$STATE"; cp "$STATE" "$T/state.before" 2>/dev/null || true
  out=$(decide_out C16 "$H")
  ok "unreadable state file is full stopped" "printf '%s\n' \"\$out\" | grep -q '^full stopped'"
  chmod 644 "$STATE"
fi
rm -f "$STATE"

echo "--- switch and held verdict"
setup_case C17
( cd "$W" && printf 'echo one\n' >> base.sh ) && H=$(commit_all "$W" "small change")
claim_ok C17 "$BASE"
jq '.review.shortReview.enabled=false' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
out=$(decide_out C17 "$H")
ok "disabled feature is full" "printf '%s\n' \"\$out\" | grep -q '^full '"
jq 'del(.review.shortReview.enabled)' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
out=$(decide_out C17 "$H")
ok "absent feature switch is full" "printf '%s\n' \"\$out\" | grep -q '^full '"
jq '.review.shortReview.enabled=true' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
printf 'finding text\n' > "$T/pending-findings.md"
claim_ok C17 "$BASE" ".shortReviewPending={head:\"$H\",shortBase:\"$BASE\",verdict:\"APPROVED\",findingsFile:\"$T/pending-findings.md\",at:\"2026-01-01T00:00:00Z\"}"
out=$(decide_out C17 "$H")
ok "held verdict for the current head gives full companion and keeps pending" "printf '%s\n' \"\$out\" | grep -q '^full companion' && jq -e '.reviewMode==\"full\" and .shortReviewPending.head==\"'$H'\"' \"\$(claim_file C17)\" >/dev/null"
claim_ok C17 "$BASE" ".shortReviewPending={head:\"$BASE\",shortBase:\"$BASE\",verdict:\"APPROVED\",findingsFile:\"$T/pending-findings.md\",at:\"2026-01-01T00:00:00Z\"}"
out=$(decide_out C17 "$H"); : "$out"
ok "held verdict for an old head is deleted and the retry decides short" "printf '%s\n' \"\$out\" | grep -q '^short $BASE$' && jq -e 'has(\"shortReviewPending\")|not' \"\$(claim_file C17)\" >/dev/null"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
