#!/bin/bash
# tests/status-examples-suite.sh [REPO_DIR]
# Runs bin/status.sh --json on invented fixtures, with and without --remote against stubs,
# unions the real field names and types from three runs into one reference shape and checks
# every docs/status-examples/*.json file against it. Each example must hold exactly one JSON
# document whose root is an object. A missing, extra or wrongly typed field fails; different
# values and documented null values do not. Also self-tests the comparison and the reference
# self-check with mutated copies in the work directory.
# Uses a fake HOME, stub gh, glab, orca and ps on PATH. Never touches real ~/.orca, Linear,
# a forge or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-examples-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
STATUS="$D/bin/status.sh"
EX="$D/docs/status-examples"
DOC="$D/docs/STATUS-JSON.md"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ -n "${STUB_GH_SLEEP:-}" ]; then sleep "$STUB_GH_SLEEP"; fi
JQEXPR=""; JSONFIELDS=""; prev=""
for a in "$@"; do
  [ "$prev" = "--jq" ] && JQEXPR="$a"
  [ "$prev" = "--json" ] && JSONFIELDS="$a"
  prev="$a"
done
if [ "$1 $2" != "pr view" ] || [ $# -ne 9 ] || [ "$4" != "-R" ] || [ "$6" != "--json" ] || [ "$8" != "--jq" ] || [ -z "$5" ] || [ -z "$9" ] || ! [[ "$3" =~ ^[0-9]+$ ]]; then
  echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99
fi
num=$3; repo=$5; key="$repo#$num"
entry=$(printf '%s' "${STUB_PR_MAP:-}" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
[ -n "$entry" ] || entry='{"state":"OPEN","isDraft":false,"statusCheckRollup":[]}'
if [ "$JSONFIELDS" = "state,isDraft,additions,deletions" ]; then
  if [ "${STUB_GH_FAIL_VIEW:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub view failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{state: (.state // "OPEN"), isDraft: (.isDraft // false), additions: (.additions // null), deletions: (.deletions // null)}')
elif [ "$JSONFIELDS" = "statusCheckRollup" ]; then
  if [ "${STUB_GH_FAIL_CHECKS:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub checks failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{statusCheckRollup: (.statusCheckRollup // [])}')
elif [ "$JSONFIELDS" = "headRefOid" ]; then
  if [ "${STUB_GH_FAIL_HEAD:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub head failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{headRefOid: (.headSha // null)}')
else
  echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99
fi
if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
STUB
cat > "$T/stub/glab" <<'STUB'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
echo "UNEXPECTED glab $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/orca" <<'STUB'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "automations list --json")
    if [ -n "${STUB_ORCA_AUTOMATIONS:-}" ]; then
      printf '%s\n' "$STUB_ORCA_AUTOMATIONS"
    else
      printf '%s\n' '{"ok":true,"result":{"automations":[]}}'
    fi
    ;;
  "automations runs --id "*" --limit 1 --json")
    id=$4
    if [ -n "${STUB_ORCA_RUNS_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_RUNS_MAP" | jq -c --arg id "$id" '.[$id] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '{"ok":true,"result":{"runs":%s}}\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"ok":true,"result":{"runs":[]}}'
    ;;
  "orchestration worker-show --dispatch "*" --json --full")
    disp=$4
    if [ -n "${STUB_ORCA_WORKER_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_WORKER_MAP" | jq -c --arg d "$disp" '.[$d] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then
        printf '%s\n' "$resp"
        if printf '%s' "$resp" | jq -e '.ok == false' >/dev/null 2>&1; then exit 1; fi
        exit 0
      fi
    fi
    printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
    ;;
  "bot item list --bot Factory Lead --status needs-you --limit 50 --json")
    if [ "${STUB_ORCA_QUESTIONS_FAIL:-0}" = "1" ]; then exit 1; fi
    if [ -n "${STUB_ORCA_QUESTIONS:-}" ]; then
      printf '%s\n' "$STUB_ORCA_QUESTIONS"
    else
      printf '%s\n' '{"ok":true,"result":{"botId":"factory-lead","items":[]}}'
    fi
    ;;
  "bot item show "*" --json")
    uid=$4
    if [ "${STUB_ORCA_QUESTIONS_FAIL:-0}" = "1" ]; then exit 1; fi
    if [ -n "${STUB_ORCA_QUESTION_SHOWS:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_QUESTION_SHOWS" | jq -c --arg u "$uid" '.[$u] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '%s\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"ok":true,"result":{"item":{},"events":[]}}'
    ;;
  "linear issue "*" --json")
    if [ "${STUB_LINEAR_FAIL:-0}" = "1" ]; then exit 1; fi
    key=$3
    if [ -n "${STUB_LINEAR_ISSUES:-}" ]; then
      resp=$(printf '%s' "$STUB_LINEAR_ISSUES" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '%s\n' "$resp"; exit 0; fi
    fi
    printf '{"result":{"issue":{"identifier":"%s","title":null,"url":null,"state":{"type":null},"labels":[]}}}\n' "$key"
    ;;
  "linear list-issues "*)
    if [ "${STUB_LINEAR_FAIL:-0}" = "1" ]; then exit 1; fi
    team=""; prev=""
    for a in "$@"; do [ "$prev" = "--team" ] && team="$a"; prev="$a"; done
    if [ -n "${STUB_NEEDS_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_NEEDS_MAP" | jq -c --arg t "$team" '.[$t] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '{"result":{"issues":%s}}\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"result":{"issues":[]}}'
    ;;
  "linear "*) echo "UNEXPECTED orca $*" >> "$STUB_LOG"; exit 99;;
  *) echo "UNEXPECTED orca $*" >> "$STUB_LOG"; exit 99;;
esac
STUB
cat > "$T/stub/ps" <<'STUB'
#!/bin/bash
# The merge line liveness check reads a process command line; answer as the fixture holder.
echo "ps $*" >> "$STUB_LOG"
if [ $# -eq 4 ] && [ "$1" = "-p" ] && [[ "$2" =~ ^[1-9][0-9]*$ ]] && [ "$3" = "-o" ] && [ "$4" = "command=" ]; then
  printf '/bin/bash /factory/bin/merge.sh FX-107 7\n'
else
  echo "UNEXPECTED ps $*" >> "$STUB_LOG"
  exit 99
fi
STUB
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
unset STUB_ORCA_AUTOMATIONS STUB_ORCA_WORKER_MAP STUB_ORCA_RUNS_MAP
unset STUB_ORCA_QUESTIONS STUB_ORCA_QUESTION_SHOWS STUB_ORCA_QUESTIONS_FAIL
unset STUB_LINEAR_ISSUES STUB_NEEDS_MAP STUB_PR_MAP STUB_LINEAR_FAIL
unset STUB_GH_FAIL_VIEW STUB_GH_FAIL_CHECKS STUB_GH_FAIL_HEAD STUB_GH_FAIL_ALL STUB_GH_SLEEP

NOW_EPOCH=$(date -u +%s)
ago() { epoch_to_iso $((NOW_EPOCH - $1 * 60)); }
RWU=$((NOW_EPOCH + 20 * 60))
PAUSE_SET=$(ago 10)
PAUSE_EXP=$(epoch_to_iso $((NOW_EPOCH + 3 * 3600)))

FX="$T/fx"
mkdir -p "$FX/state/claims/lumen-storefront" "$FX/state/claims/lumen-billing" \
  "$FX/logs" "$FX/state/merge-queue" "$FX/state/locks/merge-queue" "$FX/snapshot" \
  "$HOME/orca/workspaces/lumen-storefront/fx-101-live-dev"

jq -n '{
  enabled: true,
  linear: {teams: ["OPS"], projects: ["Lumen Storefront"], excludedProjects: ["Hidden Project"]},
  repositories: {
    "Lumen Storefront": {github: "example-org/lumen-storefront", slug: "lumen-storefront", mergeMode: "onApproval", allowBotMerge: true},
    "Lumen Billing": {github: "example-org/lumen-billing", slug: "lumen-billing", mergeMode: "auto", allowBotMerge: true}
  },
  limits: {maxConcurrentImplementations: 3, maxHeldClaims: 10, stageTimeoutMinutes: 45, ciWaitMaxMinutes: 60, maxRemediationAttempts: 3},
  models: {
    developer: ["acme/model-a"],
    architect: ["acme/model-c"],
    "spec-validator": ["acme/model-c"],
    "qa-validator": ["acme/model-b"],
    "code-reviewer": ["acme/model-b"],
    triage: ["acme/model-t"],
    "pr-maintenance": ["acme/model-p"]
  },
  merge: {allowBotMerge: true, mode: "onApproval", approval: {approvedLabel: "merge-approved", command: "/merge"}},
  stageRouting: {botReplyTimeoutMinutes: 10}
}' > "$FX/intake-policy.json"

mk_claim() { # SLUG KEY JSON
  mkdir -p "$FX/state/claims/$1/$2"
  printf '%s\n' "$3" > "$FX/state/claims/$1/$2/state.json"
}

mk_claim lumen-storefront FX-101 "$(jq -nc --arg st "$(ago 10)" --arg ss "$(ago 6)" --arg hb "$(ago 2)" '{
  issue: "FX-101", repo: "example-org/lumen-storefront", stage: "dev", attempts: 1,
  skipped: ["qa-skip", "lint-skip"], startedAt: $st, stageStartedAt: $ss, heartbeatAt: $hb,
  dispatchId: "disp-fx-101", prNumber: 101}')"
mk_claim lumen-billing FX-102 "$(jq -nc --arg st "$(ago 30)" --arg ss "$(ago 8)" '{
  issue: "FX-102", repo: "example-org/lumen-billing", stage: "awaiting-approval", attempts: 0,
  startedAt: $st, stageStartedAt: $ss, awaitingSince: $ss, prNumber: 102}')"
mk_claim lumen-storefront FX-103 "$(jq -nc --arg st "$(ago 15)" --arg ss "$(ago 7)" '{
  issue: "FX-103", repo: "example-org/lumen-storefront", stage: "dev", onHold: true,
  overlapPr: 42, overlapIssue: "FX-199", startedAt: $st, stageStartedAt: $ss}')"
mk_claim lumen-billing FX-104 "$(jq -nc --arg st "$(ago 20)" --arg ss "$(ago 9)" '{
  issue: "FX-104", repo: "example-org/lumen-billing", stage: "spec", onHold: true,
  blockerIssue: "FX-200", startedAt: $st, stageStartedAt: $ss}')"
mk_claim lumen-storefront FX-105 "$(jq -nc --arg st "$(ago 5)" --arg ss "$(ago 5)" '{
  issue: "FX-105", repo: "example-org/lumen-storefront", kind: "idea", stage: "idea-design",
  startedAt: $st, stageStartedAt: $ss}')"
mk_claim lumen-storefront FX-106 "$(jq -nc --arg st "$(ago 40)" --arg ss "$(ago 30)" --arg r "$(ago 5)" '{
  issue: "FX-106", repo: "example-org/lumen-storefront", stage: "released", attempts: 2,
  startedAt: $st, stageStartedAt: $ss, releasedAt: $r, prNumber: 106}')"
mk_claim lumen-storefront FX-107 "$(jq -nc --arg st "$(ago 10)" --arg ss "$(ago 4)" '{
  issue: "FX-107", repo: "example-org/lumen-storefront", stage: "merging",
  startedAt: $st, stageStartedAt: $ss, awaitingSince: $ss, prNumber: 7}')"
mk_claim lumen-storefront FX-108 "$(jq -nc --arg st "$(ago 15)" --arg ss "$(ago 3)" --argjson rw "$RWU" '{
  issue: "FX-108", repo: "example-org/lumen-storefront", stage: "review",
  reviewRoute: "bot", botVerdict: "APPROVED", reviewApproved: true, reviewWaitUntil: $rw,
  startedAt: $st, stageStartedAt: $ss, botSentAt: $ss, prNumber: 108}')"
mk_claim lumen-billing FX-109 "$(jq -nc --arg st "$(ago 10)" --arg ss "$(ago 3)" '{
  issue: "FX-109", repo: "example-org/lumen-billing", stage: "merge-queue",
  startedAt: $st, stageStartedAt: $ss, prNumber: 109}')"

printf '{"templateCommit":"abcdef123456","version":"1.2.3"}\n' > "$FX/snapshot/manifest.json"
jq -nc --arg o "owner" --arg reason "owner paused new work" --arg set "$PAUSE_SET" --arg exp "$PAUSE_EXP" \
  '{owner: $o, reason: $reason, setAt: $set, expiresAt: $exp}' > "$FX/state/intake-pause.json"
jq -nc --arg o "merge-FX-107-pr7-$$" --arg s "$(ago 4)" '{owner: $o, since: $s}' \
  > "$FX/state/locks/merge-queue/owner.json"
{
  printf '{"time":"%s","event":"worker_start","issue":"FX-101","stage":"dev","model":"acme/model-a"}\n' "$(ago 5)"
  printf '{"time":"%s","event":"merged","issue":"FX-106","stage":"merge","result":"invented"}\n' "$(ago 4)"
  printf '{"time":"%s","event":"merged","issue":"FX-120","pr":120,"project":"Lumen Storefront","title":"Ship the shipped list","repository":"lumen-storefront","url":"https://github.com/example-org/lumen-storefront/pull/120","mergedAt":"%s","additions":42,"deletions":7}\n' "$(ago 3)" "$(ago 3)"
  printf '{"time":"%s","issue":"FX-101","stage":"dev","result":"invented"}\n' "$(ago 3)"
} > "$FX/logs/factory.jsonl"

AUTO_MS1=$(((NOW_EPOCH - 600) * 1000))
AUTO_MS2=$(((NOW_EPOCH - 500) * 1000))
AUTO_MS3=$(((NOW_EPOCH - 400) * 1000))
AUTO_MS4=$(((NOW_EPOCH - 300) * 1000))
AUTO_MS5=$(((NOW_EPOCH - 200) * 1000))
STUB_ORCA_AUTOMATIONS=$(jq -nc \
  --argjson m1 "$AUTO_MS1" --argjson m2 "$AUTO_MS2" --argjson m3 "$AUTO_MS3" \
  --argjson m4 "$AUTO_MS4" --argjson m5 "$AUTO_MS5" '{
  ok: true,
  result: {automations: [
    {id: "auto-intake", name: "Factory intake sweep", enabled: true, lastRunAt: $m1},
    {id: "auto-health", name: "Factory health sweep", enabled: false, lastRunAt: $m2},
    {id: "auto-idea", name: "Factory idea sweep", enabled: true, lastRunAt: $m3},
    {id: "auto-approval", name: "Factory approval sweep", enabled: true, lastRunAt: $m4},
    {id: "auto-score", name: "Factory score summary", enabled: true, lastRunAt: $m5}
  ]}
}')
STUB_ORCA_RUNS_MAP=$(jq -nc \
  --argjson s1 "$AUTO_MS1" --argjson s2 "$AUTO_MS2" --argjson s3 "$AUTO_MS3" \
  --argjson s4 "$AUTO_MS4" --argjson s5 "$AUTO_MS5" '{
  "auto-intake": [{status: "completed", startedAt: $s1}],
  "auto-health": [{status: "completed", startedAt: $s2}],
  "auto-idea": [{status: "completed", startedAt: $s3}],
  "auto-approval": [{status: "completed", startedAt: $s4}],
  "auto-score": [{status: "completed", startedAt: $s5}]
}')
STUB_ORCA_WORKER_MAP=$(jq -nc '{"disp-fx-101": {ok: true, result: {stage: "running"}}}')
STUB_LINEAR_ISSUES=$(jq -nc '{
  "FX-101": {result: {issue: {identifier: "FX-101", title: "Add sparkle to the order summary", url: "https://linear.app/lumen/issue/FX-101", state: {name: "In Progress", type: "started"}, labels: []}}},
  "FX-102": {result: {issue: {identifier: "FX-102", title: "Rename the invoice export button", url: "https://linear.app/lumen/issue/FX-102", state: {name: "In Review", type: "started"}, labels: []}}},
  "FX-103": {result: {issue: {identifier: "FX-103", title: "Cache the catalog preview image", url: "https://linear.app/lumen/issue/FX-103", state: {name: "In Progress", type: "started"}, labels: []}}},
  "FX-104": {result: {issue: {identifier: "FX-104", title: "Tidy the refund status wording", url: "https://linear.app/lumen/issue/FX-104", state: {name: "In Progress", type: "started"}, labels: []}}},
  "FX-105": {result: {issue: {identifier: "FX-105", title: "Probe a saved cart idea", url: "https://linear.app/lumen/issue/FX-105", state: {name: "In Progress", type: "started"}, labels: []}}},
  "FX-106": {result: {issue: {identifier: "FX-106", title: "Retire the legacy coupon table", url: "https://linear.app/lumen/issue/FX-106", state: {name: "In Progress", type: "started"}, labels: [{name: "needs-human"}]}}},
  "FX-107": {result: {issue: {identifier: "FX-107", title: "Align the receipt footer text", url: "https://linear.app/lumen/issue/FX-107", state: {name: "In Progress", type: "started"}, labels: []}}},
  "FX-108": {result: {issue: {identifier: "FX-108", title: "Simplify the delivery window picker", url: "https://linear.app/lumen/issue/FX-108", state: {name: "In Review", type: "started"}, labels: []}}},
  "FX-109": {result: {issue: {identifier: "FX-109", title: "Sort the saved card list", url: "https://linear.app/lumen/issue/FX-109", state: {name: "In Review", type: "started"}, labels: []}}}
}')
STUB_NEEDS_MAP=$(jq -nc '{
  "OPS": [
    {identifier: "FX-106", title: "Retire the legacy coupon table", url: "https://linear.app/lumen/issue/FX-106", project: {name: "Lumen Storefront"}, labels: [{name: "needs-human"}]},
    {identifier: "FX-190", title: "Check the archived export", url: "https://linear.app/lumen/issue/FX-190", project: null, labels: [{name: "needs-human"}]}
  ]
}')
ASK1_MS=$(((NOW_EPOCH - 12 * 60) * 1000))
ASK2_MS=$(((NOW_EPOCH - 8 * 60) * 1000))
STUB_ORCA_QUESTIONS=$(jq -nc --argjson c1 "$ASK1_MS" --argjson c2 "$ASK2_MS" '{
  ok: true,
  result: {
    botId: "factory-lead",
    items: [
      {uid: "question-fx-101", number: 3, title: "Should the preview check gate the release?",
       question: {eventId: "evt-fx-101", gist: "Should the preview check gate the release?",
         decisions: [{question: "Should the preview check gate the release?",
                      replies: [{label: "Gate it", detail: "Wait for the preview check", recommended: true},
                                {label: "Ship without it"}]}]},
       links: [{kind: "url", ref: "https://linear.app/lumen/issue/FX-101"}], createdAt: $c1},
      {uid: "question-fx-102", number: 4, title: "Which default should the export use?",
       question: {eventId: "evt-fx-102", gist: "Which default should the export use?",
         decisions: [{question: "Which currency should the export default to?", multi: true,
                      replies: [{label: "USD", detail: "Use the billing currency", recommended: true},
                                {label: "EUR"}]},
                     {question: "Which format should the export default to?", replies: []}]},
       links: [{kind: "url", ref: "https://linear.app/lumen/issue/FX-102"}], createdAt: $c2}
    ]
  }
}')
STUB_ORCA_QUESTION_SHOWS=$(jq -nc --argjson a1 "$ASK1_MS" --argjson a2 "$ASK2_MS" '{
  "question-fx-101": {ok: true, result: {item: {}, events: [{id: "evt-fx-101", kind: "commented", at: $a1}]}},
  "question-fx-102": {ok: true, result: {item: {}, events: [{id: "evt-fx-102", kind: "commented", at: $a2}]}}
}')
STUB_PR_MAP=$(jq -nc '{
  "example-org/lumen-storefront#101": {state: "OPEN", isDraft: false, additions: 40, deletions: 12, statusCheckRollup: [{name: "build", conclusion: "SUCCESS"}, {name: "test", conclusion: "SUCCESS"}]},
  "example-org/lumen-billing#102": {state: "OPEN", isDraft: false, additions: 0, deletions: 0, statusCheckRollup: [{name: "build", conclusion: "SUCCESS"}]},
  "example-org/lumen-storefront#106": {state: "OPEN", isDraft: false, additions: 9, deletions: 4, statusCheckRollup: [{name: "build", conclusion: "FAILURE"}]},
  "example-org/lumen-storefront#7": {state: "OPEN", isDraft: false, additions: 5, deletions: 2, statusCheckRollup: [{name: "build", conclusion: "SUCCESS"}]},
  "example-org/lumen-storefront#108": {state: "OPEN", isDraft: false, additions: 13, deletions: 6, headSha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", statusCheckRollup: [{name: "build", conclusion: null, status: "IN_PROGRESS"}]},
  "example-org/lumen-billing#109": {state: "CLOSED", isDraft: false, additions: 1, deletions: 1, statusCheckRollup: []}
}')
export STUB_ORCA_AUTOMATIONS STUB_ORCA_RUNS_MAP STUB_ORCA_WORKER_MAP
export STUB_ORCA_QUESTIONS STUB_ORCA_QUESTION_SHOWS
export STUB_LINEAR_ISSUES STUB_NEEDS_MAP STUB_PR_MAP

cat > "$T/shape.jq" <<'JQ'
def types($p):
  (if $p == "" then empty else {k: $p, t: type} end),
  (if type == "object" then
     (to_entries[] | .key as $k | .value | types(if $p == "" then $k else $p + "." + $k end))
   elif type == "array" then
     (.[] | types($p + "[]"))
   else empty end);
def keysets($p):
  (if type == "object" then {k: $p, keys: (keys | sort)} else empty end),
  (if type == "object" then
     (to_entries[] | .key as $k | .value | keysets(if $p == "" then $k else $p + "." + $k end))
   elif type == "array" then
     (.[] | keysets($p + "[]"))
   else empty end);
{
  types: ([types("")] | group_by(.k) | map({key: .[0].k, value: (map(.t) | unique | sort)}) | from_entries),
  keysets: ([keysets("")] | group_by(.k) | map({key: .[0].k, value: (map(.keys) | unique)}) | from_entries)
}
JQ

# Documented nullable paths are derived from the field tables in docs/STATUS-JSON.md:
# a row is nullable when its Type column ends in " or null". Section headings name the
# path prefix for that table ("### Top level" is the root, backticked headings are paths).
awk -F'|' '
  /^### / {
    h = $0
    sub(/^### /, "", h)
    if (h == "Top level") {
      prefix = ""
    } else if (h ~ /^`/) {
      sub(/^`/, "", h)
      sub(/`.*/, "", h)
      prefix = h
    } else {
      prefix = ""
    }
    next
  }
  /^\| `/ {
    field = $2; type = $3
    gsub(/^ +| +$/, "", field)
    gsub(/^ +| +$/, "", type)
    gsub(/`/, "", field)
    if (type ~ / or null$/) {
      if (prefix == "") print field
      else print prefix "." field
    }
  }
' "$DOC" > "$T/nullable-paths.txt"
jq -R -s 'split("\n") | map(select(length > 0))' "$T/nullable-paths.txt" > "$T/nullable-paths.json"

cat > "$T/compare.jq" <<'JQ'
($ex[0]) as $e | ($ref[0]) as $r | ($nullable[0]) as $n |
(
  [ $e.types | keys[] as $p
    | select(($r.types | has($p)) | not)
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=missing" ]
  +
  [ $e.types | keys[] as $p
    | select(($e.types[$p] | index("null")) != null)
    | select(($n | index($p)) == null)
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=\($r.types[$p] // [] | tojson) null is not documented as nullable" ]
  +
  [ $e.types | keys[] as $p
    | select(($r.types | has($p))
        and (($e.types[$p] | map(select(. != "null"))
              | map(select(. as $t | (($r.types[$p] | map(select(. != "null")) | index($t)) == null)))
              | length) > 0))
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=\($r.types[$p] | tojson)" ]
  +
  [ $e.keysets | keys[] as $p
    | select(($r.keysets | has($p))
        and ((($e.keysets[$p] | length) != 1) or ($e.keysets[$p][0] != $r.keysets[$p][0])))
    | "\($file): \(if $p == "" then "<root>" else $p end) example keys=\($e.keysets[$p] | tojson) reference keys=\($r.keysets[$p] | tojson)" ]
) | .[]
JQ

compare_example() { # FILE
  local file=$1 base docs root
  base=${file##*/}
  if ! docs=$(jq -s 'length' "$file" 2>/dev/null); then
    printf '%s: invalid JSON\n' "$base"
    return 1
  fi
  if [ "$docs" != 1 ]; then
    printf '%s: expected exactly one JSON document, found %s\n' "$base" "$docs"
    return 1
  fi
  root=$(jq -r 'type' "$file" 2>/dev/null) || root=unreadable
  if [ "$root" != "object" ]; then
    printf '%s: root must be a JSON object, got %s\n' "$base" "$root"
    return 1
  fi
  if ! jq -c -f "$T/shape.jq" "$file" > "$T/cmp-shape.json" 2>/dev/null; then
    printf '%s: invalid JSON\n' "$base"
    return 1
  fi
  if ! jq -rn --arg file "$base" --slurpfile ref "$T/ref-shape.json" --slurpfile ex "$T/cmp-shape.json" \
      --slurpfile nullable "$T/nullable-paths.json" \
      -f "$T/compare.jq" > "$T/cmp-problems.txt" 2>/dev/null; then
    printf '%s: comparison failed\n' "$base"
    return 1
  fi
  if [ -s "$T/cmp-problems.txt" ]; then
    cat "$T/cmp-problems.txt"
    return 1
  fi
  return 0
}

check_reference() { # SHAPE_FILE
  local f=$1 base
  base=${f##*/}
  if ! jq -r --arg file "$base" '
    if type != "object" then
      "\($file): reference shape is not a JSON object"
    elif ((.types | type) != "object") or ((.keysets | type) != "object") then
      "\($file): reference shape is missing types or keysets"
    elif (.keysets | has("")) | not then
      "\($file): reference shape has no root keyset"
    else
      ( [ .keysets | to_entries[] | select((.value | length) != 1)
          | "\($file): reference keysets at \(if .key == "" then "<root>" else .key end) have \(.value | length) key lists, expected exactly one" ] )
      +
      ( [ .types | to_entries[] | select((.value | map(select(. != "null")) | length) == 0)
          | "\($file): reference path \(.key) is null in every run (types=\(.value | tojson))" ] )
      | .[]
    end
  ' "$f" 2>/dev/null; then
    printf '%s: reference shape is not valid JSON\n' "$base"
    return 1
  fi
}

echo "--- 1. three real runs on the invented fixture"
: > "$STUB_LOG"
"$STATUS" --json --sf "$FX" > "$T/log/run-a.json" 2> "$T/log/run-a.err"; rc=$?
ok "run A local exits 0" "[ $rc = 0 ]"
ok "run A local stderr is empty" "[ ! -s '$T/log/run-a.err' ]"
ok "run A local prints valid JSON" "jq -e 'type == \"object\"' '$T/log/run-a.json' >/dev/null 2>&1"

"$STATUS" --json --remote --sf "$FX" > "$T/log/run-b.json" 2> "$T/log/run-b.err"; rc=$?
ok "run B remote exits 0" "[ $rc = 0 ]"
ok "run B remote stderr is empty" "[ ! -s '$T/log/run-b.err' ]"
ok "run B remote prints valid JSON" "jq -e 'type == \"object\"' '$T/log/run-b.json' >/dev/null 2>&1"

STUB_LINEAR_FAIL=1 STUB_GH_FAIL_ALL=1 STUB_ORCA_QUESTIONS_FAIL=1 "$STATUS" --json --remote --sf "$FX" > "$T/log/run-c.json" 2> "$T/log/run-c.err"; rc=$?
ok "run C remote with failing sources exits 0" "[ $rc = 0 ]"
ok "run C remote with failing sources stderr is empty" "[ ! -s '$T/log/run-c.err' ]"
ok "run C remote with failing sources prints valid JSON" "jq -e 'type == \"object\"' '$T/log/run-c.json' >/dev/null 2>&1"

ok "run A local fills a non-empty questions list with documented row fields" "jq -e '.questions | type == \"array\" and length == 2 and all(.[]; (keys | sort) == [\"askCount\",\"asks\",\"botId\",\"issue\",\"number\",\"since\",\"text\",\"title\"] and (.botId | type) == \"string\" and (.number | type) == \"number\" and (.title | type) == \"string\" and (.text | type) == \"string\" and (.askCount | type) == \"number\" and (.issue | type) == \"string\" and (.since | type) == \"string\" and .askCount >= 1 and (.asks | type) == \"array\" and (.asks | length) > 0)' '$T/log/run-a.json' >/dev/null 2>&1"
ok "run B fills remote-only fields the local run leaves null" "jq -e '(.claims | any(.[]; (.title | type) == \"string\" and (.issueUrl | type) == \"string\")) and (.claims | any(.[]; (.pr.state | type) == \"string\" and (.pr.checks | type) == \"string\"))' '$T/log/run-b.json' >/dev/null 2>&1"
ok "run C reports failed linear and forge sources with messages" "jq -e '(.sources | any(.[]; .name == \"linear\" and .state == \"failed\" and .message == \"linear read failed\")) and (.sources | any(.[]; .name == \"forge\" and .state == \"failed\" and .message == \"github checks read failed\"))' '$T/log/run-c.json' >/dev/null 2>&1"
ok "run C reports the unreadable questions cards as null with a failed source message" "jq -e '.questions == null and (.sources | any(.[]; .name == \"orca-questions\" and .state == \"failed\" and .message == \"orca questions read failed\"))' '$T/log/run-c.json' >/dev/null 2>&1"

stub_unexpected() { # LOG_FILE
  grep '^UNEXPECTED ' "$1" 2>/dev/null || true
}
unexpected=$(stub_unexpected "$STUB_LOG")
if [ -z "$unexpected" ]; then
  ok "stub calls in all runs include no UNEXPECTED lines" "true"
else
  ok "stub calls in all runs include no UNEXPECTED lines" "false"
  printf '%s\n' "$unexpected" | sed 's/^/      /'
fi

for run in a b c; do
  if jq -e 'type == "object"' "$T/log/run-$run.json" >/dev/null 2>&1; then
    jq -c -f "$T/shape.jq" "$T/log/run-$run.json" > "$T/shape-$run.json" 2>/dev/null || printf '{"types":{},"keysets":{}}\n' > "$T/shape-$run.json"
  else
    printf '{"types":{},"keysets":{}}\n' > "$T/shape-$run.json"
  fi
done
if ! jq -s '
  reduce .[] as $d ({types: {}, keysets: {}};
    .types = (reduce ($d.types | to_entries[]) as $e (.types;
      .[$e.key] = (((.[$e.key] // []) + $e.value) | unique | sort)))
    | .keysets = (reduce ($d.keysets | to_entries[]) as $e (.keysets;
      .[$e.key] = (((.[$e.key] // []) + $e.value) | unique))))
' "$T/shape-a.json" "$T/shape-b.json" "$T/shape-c.json" > "$T/ref-shape.json" 2>/dev/null; then
  printf '{"types":{},"keysets":{}}\n' > "$T/ref-shape.json"
fi

echo "--- 2. reference self-check"
ref_problems=$(check_reference "$T/ref-shape.json")
if [ -z "$ref_problems" ]; then
  ok "reference self-check: every object path has one key list and every path has a non-null type" "true"
else
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf 'FAIL  %s\n' "$line"
    fail=$((fail+1))
  done <<EOF
$ref_problems
EOF
fi

jq '.keysets["claims[]"] = [["issue","title"],["issue","title","extra"]]' "$T/ref-shape.json" > "$T/bad-ref-keys.json"
bad_ref=$(check_reference "$T/bad-ref-keys.json")
if [ -n "$bad_ref" ] && printf '%s\n' "$bad_ref" | grep -q 'keysets at claims\[\]'; then
  ok "reference self-check detects two key lists at one object path" "true"
else
  ok "reference self-check detects two key lists at one object path" "false"
fi
jq '.types["claims[].title"] = ["null"]' "$T/ref-shape.json" > "$T/bad-ref-null.json"
bad_ref=$(check_reference "$T/bad-ref-null.json")
if [ -n "$bad_ref" ] && printf '%s\n' "$bad_ref" | grep -q 'null in every run'; then
  ok "reference self-check detects a path that is null in every run" "true"
else
  ok "reference self-check detects a path that is null in every run" "false"
fi

echo "--- 3. every example compared with the reference shape"
if [ ! -d "$EX" ] || [ ! -r "$EX" ] || [ ! -x "$EX" ]; then
  ok "docs/status-examples exists and is readable" "false"
else
  examples=()
  for f in "$EX"/*.json; do
    [ -e "$f" ] || continue
    examples+=("$f")
  done
  if [ "${#examples[@]}" -eq 0 ]; then
    ok "docs/status-examples contains at least one example" "false"
  else
    ok "docs/status-examples contains example files" "true"
    for f in "${examples[@]}"; do
      base=${f##*/}
      if compare_example "$f" > "$T/cmp.out" 2>&1; then
        if [ -s "$T/cmp.out" ]; then
          ok "$base matches the reference shape" "false"
          sed 's/^/      /' "$T/cmp.out"
        else
          ok "$base matches the reference shape" "true"
        fi
      else
        ok "$base matches the reference shape" "false"
        sed 's/^/      /' "$T/cmp.out"
      fi
    done
  fi
fi

echo "--- 4. self-test of the comparison on mutated copies"
BASE_EXAMPLE="$EX/working.json"
if [ ! -r "$BASE_EXAMPLE" ]; then
  ok "working.json is readable for the comparison self-test" "false"
else
  selftest_fail() { # NAME JQ_FILTER PATH_GREP
    local name=$1 filter=$2 path_pat=$3 f="$T/selftest.json"
    if ! jq "$filter" "$BASE_EXAMPLE" > "$f" 2>/dev/null; then
      ok "self-test: $name fails" "false"
      return
    fi
    if compare_example "$f" > "$T/selftest.out" 2>&1; then
      ok "self-test: $name fails" "false"
    else
      if [ -s "$T/selftest.out" ] && grep -q "$path_pat" "$T/selftest.out"; then
        ok "self-test: $name fails naming the path" "true"
      else
        ok "self-test: $name fails naming the path" "false"
      fi
    fi
  }
  selftest_pass() { # NAME JQ_FILTER
    local name=$1 filter=$2 f="$T/selftest.json"
    if ! jq "$filter" "$BASE_EXAMPLE" > "$f" 2>/dev/null; then
      ok "self-test: $name passes" "false"
      return
    fi
    if compare_example "$f" > "$T/selftest.out" 2>&1 && [ ! -s "$T/selftest.out" ]; then
      ok "self-test: $name passes" "true"
    else
      ok "self-test: $name passes" "false"
      sed 's/^/      /' "$T/selftest.out" 2>/dev/null
    fi
  }
  ok "nullable path list is derived from STATUS-JSON.md" "jq -e 'index(\"claims[].title\") != null and index(\"factory.enabled\") != null and index(\"ownerQueue\") != null and index(\"schemaVersion\") == null and index(\"factory\") == null and index(\"claims[].issue\") == null' '$T/nullable-paths.json' >/dev/null 2>&1"
  selftest_fail "an array root" '[]' '^selftest\.json: root must be a JSON object, got array$'
  selftest_fail "a null root" 'null' '^selftest\.json: root must be a JSON object, got null$'
  selftest_fail "a scalar root" '42' '^selftest\.json: root must be a JSON object, got number$'
  selftest_fail "an empty file" 'empty' '^selftest\.json: expected exactly one JSON document, found 0$'
  selftest_fail "two JSON documents" '., .' '^selftest\.json: expected exactly one JSON document, found 2$'
  selftest_fail "a field deleted from one claim row" 'del(.claims[0].title)' 'claims\[\]'
  selftest_fail "an undocumented field added to one claim row" '.claims[0].undocumentedField = "x"' 'undocumentedField'
  selftest_fail "a string field changed to a number" '.claims[0].title = 12345' 'claims\[\]\.title'
  selftest_fail "an undocumented null in claims[0].issue" '.claims[0].issue = null' 'claims\[\]\.issue'
  selftest_fail "an undocumented null in schemaVersion" '.schemaVersion = null' '^selftest.json: schemaVersion '
  selftest_fail "an undocumented null in factory" '.factory = null' '^selftest.json: factory '
  selftest_pass "only values changed" '.claims[0].issue = "FX-999" | .claims[0].title = "Another invented title" | .generatedAt = "2026-01-02T03:04:05Z"'
  selftest_pass "a documented nullable field set to null" '.claims[0].title = null'
  selftest_pass "a documented nested nullable field set to null" '.factory.enabled = null'
  selftest_pass "a documented top-level nullable field set to null" '.ownerQueue = null'
  selftest_pass "a documented nullable field given a non-null value of its documented type" '.claims[0].pr.number = 321'
fi

echo "--- 5. self-test of unexpected stub call detection"
unexpected_log="$T/log/selftest-unexpected"
check_unexpected_stub() { # NAME PATH PATTERN ARGS...
  local name=$1 stub=$2 pat=$3
  shift 3
  : > "$unexpected_log"
  STUB_LOG="$unexpected_log" "$stub" "$@" >/dev/null 2>&1 || true
  if grep -q "$pat" "$unexpected_log" 2>/dev/null; then
    ok "self-test: $name is detected in the call log" "true"
  else
    ok "self-test: $name is detected in the call log" "false"
  fi
}
check_unexpected_stub "an unexpected gh call" "$T/stub/gh" '^UNEXPECTED gh ' issue list
check_unexpected_stub "an unexpected glab call" "$T/stub/glab" '^UNEXPECTED glab ' mr view 1
check_unexpected_stub "an unexpected orca call outside linear" "$T/stub/orca" '^UNEXPECTED orca ' worktree list --json
check_unexpected_stub "an unexpected ps call" "$T/stub/ps" '^UNEXPECTED ps ' aux
: > "$unexpected_log"
STUB_LOG="$unexpected_log" "$T/stub/orca" automations list --json >/dev/null 2>&1 || true
if [ -z "$(stub_unexpected "$unexpected_log")" ]; then
  ok "self-test: an expected orca call outside linear logs no UNEXPECTED" "true"
else
  ok "self-test: an expected orca call outside linear logs no UNEXPECTED" "false"
fi

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
