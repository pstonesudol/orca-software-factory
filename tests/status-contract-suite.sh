#!/bin/bash
# tests/status-contract-suite.sh [REPO_DIR]
# Tests docs/STATUS-JSON.md and the invented example outputs under docs/status-examples/:
# shape, key sets, UTC timestamps, closed enums, unique owner queue rows, size cap,
# no real ticket data, doc links, scenario names, no em or en dash.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-contract-suite.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
DOC="$D/docs/STATUS-JSON.md"
EX="$D/docs/status-examples"
TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
EM_DASH=$(printf '\342\200\224')
EN_DASH=$(printf '\342\200\223')

echo "--- files"
ok "contract document exists" "[ -f '$DOC' ]"
ok "example directory exists" "[ -d '$EX' ]"
expected_names=(
  working.json
  at-risk.json
  stuck.json
  on-hold.json
  awaiting-approval.json
  gave-up.json
  nothing-active.json
  failed-source.json
)
example_count=$(ls -1 "$EX"/*.json 2>/dev/null | wc -l | tr -d ' ')
ok "exactly eight example files exist" "[ '$example_count' = 8 ]"
for base in "${expected_names[@]}"; do
  ok "example $base exists" "[ -f '$EX/$base' ]"
done

echo "--- contract document"
for base in "${expected_names[@]}"; do
  ok "doc links status-examples/$base" "grep -Eq '\]\(status-examples/$base\)' '$DOC'"
done
scenario_names=(
  "working"
  "at risk"
  "stuck"
  "on hold"
  "waiting for approval"
  "gave up"
  "nothing active"
  "failed source"
)
for name in "${scenario_names[@]}"; do
  ok "doc names scenario: $name" "grep -Fiq '$name' '$DOC'"
done
ok "doc has no em dash" "! grep -Fq '$EM_DASH' '$DOC'"
ok "doc has no en dash" "! grep -Fq '$EN_DASH' '$DOC'"
ok "doc mentions reviewWaitUntil" "grep -Fq 'reviewWaitUntil' '$DOC'"
ok "doc mentions pr-maintenance stage" "grep -Fq 'pr-maintenance' '$DOC'"
ok "doc documents repository mergeMode override" "grep -Fq 'per-repository \`mergeMode\` override' '$DOC'"
ok "doc documents per-ticket merge labels" "grep -Fq 'forceApproval' '$DOC' && grep -Fq 'forceAuto' '$DOC'"
ok "doc defines ci-wait deadline from push time with ciWaitStartedAt fallback" \
  "grep -Fq 'PR head push time' '$DOC' && grep -Fq 'ciWaitStartedAt' '$DOC'"
ok "doc documents claims cap" "grep -Fq '50 most recently updated' '$DOC'"
ok "doc documents active claim status fallback" "grep -Fq 'active claim, no earlier rule matched' '$DOC'"
ok "doc documents requeued status for an open released ticket" "grep -Fq 'requeued, ticket open without needs-human label' '$DOC'"
ok "doc mentions the requeued status in the closed list" "grep -Fq '\`working\`, \`requeued\`' '$DOC'"
ok "doc applies CI wait limit to any stage with pending checks" "grep -Fq 'any other active stage whose pull request has pending checks' '$DOC'"
ok "doc warns ownerQueue can be empty or partial on failed sources" "grep -Fq '\`ownerQueue\` can be \`[]\` or partial' '$DOC'"
ok "doc does not name hold time as a waitingSince source" "! grep -Fq 'hold time or stage start' '$DOC'"
ok "doc treats the requeued and extended working rules as settled" "grep -Fq 'settled parts of the contract' '$DOC' && grep -Fq 'not open proposals' '$DOC'"
ok "doc does not call the requeued and extended working rules proposed deviations" "! grep -Fq 'proposed deviations from the ticket' '$DOC' && ! grep -Fq 'owner has not confirmed them yet' '$DOC'"
ok "doc says a null review route means the default worker route" "grep -Fq 'a null \`route\` means the default worker route' '$DOC'"
ok "doc says the worker route stores no review verdict field" "grep -Fq 'the worker route stores no verdict field' '$DOC'"
ok "doc limits emitted review routes to worker-fallback or bot" "grep -Fq '\`claims[].review.route\`: \`worker-fallback\` or \`bot\`' '$DOC'"
ok "doc documents the manual merge owner action phrase" "grep -Fq '\`merge the pull request by hand\`' '$DOC'"
ok "doc selects ownerAction by repository mergeMode" "grep -Fq 'select it by the repository \`mergeMode\`' '$DOC'"
ok "doc documents configurable approval label and command" "grep -Fq 'merge.approval.approvedLabel' '$DOC' && grep -Fq '\`approval_cmd\` in \`bin/lib.sh\`' '$DOC'"
ok "doc says claims null means the claims source could not be read" "grep -Fq '\`claims\` is \`null\` only when the claims source could not be read' '$DOC'"
ok "doc says claims empty means claims were read and are empty" "grep -Fq '\`claims: []\` means the claims were read and there are none' '$DOC'"
ok "doc does not say claims empty with a failed source means the claims source could not be read" "! grep -Fq '\`claims: []\` together with a \`failed\` source means the claims source could not be read' '$DOC'"
ok "doc exempts pending CI within the limit from stuck" "grep -Fq 'pending checks within \`limits.ciWaitMaxMinutes\`' '$DOC'"
ok "doc documents the fresh-push exemption" "grep -Fq 'fresh-push exemption' '$DOC' && grep -Fq 'CI_PUSH_AGE' '$DOC'"
ok "doc ties the ciWaitStartedAt fallback to ciWaitHead" "grep -Fq '\`ciWaitStartedAt\` applies only when \`ciWaitHead\` equals the PR head' '$DOC'"
ok "doc lists ops-only needs-human tickets in ownerQueue" "grep -Fq 'ops-only child tickets created by \`bin/idea-split.sh\`' '$DOC'"
ok "doc does not limit needs-human ownerQueue rows to released gave-up claims" "! grep -Fq 'while it is in the released gave-up state' '$DOC'"
ok "doc includes blockerIssue in the waiting-other-work rule" "grep -Fq 'or \`blockerIssue\` non-null for a ticket dependency hold' '$DOC'"
ok "doc requires blockerIssue null for the needs-you-decision rule" "grep -Fq '\`overlapPr\`, \`overlapIssue\` and \`blockerIssue\` all null' '$DOC'"
ok "doc includes blockerIssue in blockedBy.issue" "grep -Fq 'from \`overlapIssue\` or, when that is null, \`blockerIssue\`' '$DOC'"
ok "doc bounds the bot review wait by the bot reply deadline" "grep -Fq 'still inside the bot reply timeout' '$DOC' && grep -Fq 'bot_reply_timeout' '$DOC'"
ok "doc lets merge-queue and merging reach stuck after their deadline" "grep -Fq 'not past its time limit' '$DOC' && grep -Fq 'these stages are not exempt from timing out' '$DOC'"
ok "doc states rule 10's CI and fresh-push exemptions are not proposals" "grep -Fq 'are not proposals' '$DOC'"
ok "doc adds rule 7b for a recorded wait hold" "grep -Fq '| 7b |' '$DOC' && grep -Fq 'on hold, waiting for a recorded pull request or ticket' '$DOC'"
ok "doc adds rule 9b for an approved review waiting for tests or merge" "grep -Fq '| 9b |' '$DOC' && grep -Fq 'review approved, waiting for the tests or the merge queue' '$DOC'"
ok "doc adds rule 9c for a draft pull request in QA" "grep -Fq '| 9c |' '$DOC' && grep -Fq 'draft pull request open while QA runs' '$DOC'"
ok "doc explains the letter suffix keeps the first numbering valid" "grep -Fq 'A letter suffix marks a rule added after the first numbering' '$DOC' && grep -Fq 'the existing numbers 1 to 12 and every reference to them stay valid' '$DOC'"
ok "doc documents waitingForPr and waitingForIssue in claims[].blockedBy" "grep -Fq '\`waitingForPr\`' '$DOC' && grep -Fq '\`waitingForIssue\`' '$DOC' && grep -Fq 'from \`overlapPr\` or, when that is null, \`waitingForPr\`' '$DOC' && grep -Fq 'or from \`waitingForIssue\` when both are null' '$DOC'"
ok "doc extends the needs-you-decision row to all five reason fields" "grep -Fq '\`overlapPr\`, \`overlapIssue\` and \`blockerIssue\` all null, and \`waitingForPr\` and \`waitingForIssue\` also null' '$DOC'"
ok "doc maps a really running review to its reviewer" "grep -Fq 'A review that is really running still shows the reviewer' '$DOC' && grep -Fq '\`worker.role\` \`code-reviewer\`' '$DOC'"
ok "doc names snapshot/manifest.json as the origin of factory.version" "grep -Fq 'read from \`version\` in \`snapshot/manifest.json\`' '$DOC'"
ok "doc states place is the order as things stand now" "grep -Fq 'the order as things stand now' '$DOC'"
ok "doc tells consumers to use status not place to tell what is merging" "grep -Fq 'use \`status\`, not \`place\`, to tell what is merging' '$DOC'"
ok "doc explains waitingSince counts from ready for approval and includes time until approval" "grep -Fq 'became ready for approval' '$DOC' && grep -Fq 'includes the time until the owner approved' '$DOC'"
ok "doc says unreadable mergeLine is null never empty" "grep -Fq '\`mergeLine: null\` means the line could not be read' '$DOC' && grep -Fq 'never an empty line' '$DOC'"
ok "doc says places count per repository and several entries can be merging" "grep -Fq 'places restart at \`1\` for each repository' '$DOC' && grep -Fq 'several entries can be merging at once' '$DOC'"
ok "doc says dead process entries are left out" "grep -Fq 'Entries of dead processes are left out' '$DOC'"
ok "doc documents dashboard.actions.approve and links OWNER-APPROVE-JSON.md" "grep -Fq 'dashboard.actions.approve' '$DOC' && grep -Fq '[OWNER-APPROVE-JSON.md](OWNER-APPROVE-JSON.md)' '$DOC'"
ok "doc documents the owner-release feature and links OWNER-RELEASE-JSON.md" "grep -Fq 'owner-release' '$DOC' && grep -Fq '[OWNER-RELEASE-JSON.md](OWNER-RELEASE-JSON.md)' '$DOC'"
ok "doc documents the reports feature and links REPORTS-JSON.md" "grep -Fq 'reports' '$DOC' && grep -Fq '[REPORTS-JSON.md](REPORTS-JSON.md)' '$DOC'"

echo "--- contract document questions and ownerQueue corrections"
ok "doc removes the Orca item claim from ownerQueue" "! grep -Fq 'Orca item' '$DOC'"
ok "doc does not tie ownerQueue availability to Orca" "! grep -Fq 'when Linear or Orca is unavailable' '$DOC'"
ok "doc drops the Orca failed clause from ownerQueue partials" "! grep -Fq 'or when Orca is \`failed\`' '$DOC'"
ok "doc removes the Orca question evidence from rule 6" "! grep -Fq 'an Orca item asks the owner a question' '$DOC'"
ok "doc removes the Orca item link from the ownerQueue url row" "! grep -Fq 'and no item link' '$DOC'"
ok "doc names claims on an owner hold in ownerQueue origin" "grep -Fq 'claims parked on an owner hold' '$DOC'"
ok "doc names the owner hold in ownerQueue decision rows and de-duplication" "grep -Fq 'a claim parked on \`onHold: true\`' '$DOC' && grep -Fq 'a claim in \`awaiting-approval\` or on an owner hold reports it' '$DOC'"
ok "doc says ownerQueue rows can be partial on failed Linear only" "grep -Fq '\`ownerQueue\` can be \`[]\` or partial when Linear is \`failed\` or \`not-requested\`' '$DOC' && grep -Fq 'Local claims still contribute rows that do not need Linear' '$DOC'"
ok "doc computes needsOwner from claims[].status alone" "grep -Fq 'It is computed from \`claims[].status\` alone' '$DOC'"
ok "doc documents the questions[] and questions rules headings" "grep -Fq '### \`questions[]\`' '$DOC' && grep -Fq '## \`questions\` rules' '$DOC'"
ok "doc documents the questions fields" "grep -Fq '| \`botId\` |' '$DOC' && grep -Fq '| \`since\` |' '$DOC'"
ok "doc names questions in the feature list" "grep -Fq '\`ticket-detail\`, \`merge-line\`, \`ticket-detail-remote\`, \`owner-approve\` and \`questions\`' '$DOC'"
ok "doc lists orca-questions in sources" "grep -Fq '\`factory-files\`, \`orca\`, \`orca-questions\`, \`linear\` or \`forge\`' '$DOC' && grep -Fq '\`factory-files\`, \`orca\`, \`orca-questions\`, \`linear\` and \`forge\`' '$DOC'"
ok "doc lists the orca questions failure message" "grep -Fq '\`orca questions read failed\`' '$DOC'"
ok "doc says an open Orca card is reported in questions only" "grep -Fq 'An open Orca card is reported in \`questions\` only' '$DOC' && grep -Fq 'never an \`ownerQueue\` row' '$DOC'"
ok "doc treats a repeated cursor as an incomplete read" "grep -Fq 'a repeated \`nextCursor\`' '$DOC' && grep -Fq 'treats a repeated cursor as an incomplete read' '$DOC'"

block_headings=(
  '### Top level'
  '### `factory`'
  '### `factory.intakePause`'
  '### `actions`'
  '### `limits`'
  '### `repositories[]`'
  '### `claims[]` identity'
  '### `claims[]` state'
  '### `claims[]` times'
  '### `claims[].blockedBy`'
  '### `claims[].review`'
  '### `claims[].pr`'
  '### `claims[].worker`'
  '### `claims[].workspace`'
  '### `mergeLine[]`'
  '### `ownerQueue[]`'
  '### `questions[]`'
  '### `questions[].asks[]`'
  '### `questions[].asks[].choices[]`'
  '### `sweeps[]`'
  '### `recent[]`'
  '### `shipped[]`'
  '### `sources[]`'
)
block_fields=(
  'schemaVersion generatedAt features actions factory limits repositories claims ownerQueue questions mergeLine sweeps recent shipped sources'
  'enabled intakePause templateCommit version'
  'owner reason setAt expiresAt'
  'approve'
  'slots slotsUsed held maxHeld stageTimeoutMinutes ciWaitMaxMinutes maxAttempts maxClashRounds'
  'name slug forge url mergeMode'
  'issue title issueUrl kind repository'
  'stage status statusReason needsOwner ownerAction attempts clashRounds skipped'
  'startedAt stageStartedAt lastProgressAt waitingSince timeoutAt'
  'pr issue'
  'route verdict approved waitUntil'
  'number url state checks additions deletions'
  'role live model'
  'name branch'
  'place status issue repository pr waitingSince'
  'type issue title since url'
  'botId number title text askCount issue since asks'
  'id text shortened choices multiple freeText'
  'label detail recommended shortened'
  'name enabled lastRunAt lastStatus'
  'time issue type stage'
  'issue title repository pr url mergedAt additions deletions'
  'name state readAt message'
)
for i in "${!block_headings[@]}"; do
  heading="${block_headings[$i]}"
  section_body=$(awk -v h="$heading" '
    $0 == h { on=1; next }
    on && /^##/ { exit }
    on { print }
  ' "$DOC")
  missing_fields=""
  for field in ${block_fields[$i]}; do
    if ! printf '%s\n' "$section_body" | grep -Fq "| \`$field\` |"; then
      missing_fields="$missing_fields $field"
    fi
  done
  ok "doc field table $heading documents every field" "[ -z '$missing_fields' ]"
done

echo "--- example shape"
shopt -s nullglob
files=("$EX"/*.json)
shopt -u nullglob
for f in "${files[@]}"; do
  base="${f##*/}"
  ok "$base: valid JSON object" "jq -e 'type == \"object\"' '$f' >/dev/null"
  ok "$base: schemaVersion is 1" "jq -e '.schemaVersion == 1' '$f' >/dev/null"
  ok "$base: features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, questions, actions, owner-release, reports, shipped and line-counts" \
    "jq -e '(.features | type == \"array\" and all(.[]; type == \"string\") and (index(\"ticket-detail\") != null) and (index(\"merge-line\") != null) and (index(\"ticket-detail-remote\") != null) and (index(\"owner-approve\") != null) and (index(\"questions\") != null) and (index(\"actions\") != null) and (index(\"owner-release\") != null) and (index(\"reports\") != null) and (index(\"shipped\") != null) and (index(\"line-counts\") != null))' '$f' >/dev/null"
  ok "$base: all top-level blocks present and no extra top-level keys" \
    "jq -e 'keys == [\"actions\",\"claims\",\"factory\",\"features\",\"generatedAt\",\"limits\",\"mergeLine\",\"ownerQueue\",\"questions\",\"recent\",\"repositories\",\"schemaVersion\",\"shipped\",\"sources\",\"sweeps\"]' '$f' >/dev/null"
  ok "$base: questions sits between ownerQueue and mergeLine and shipped between recent and sources" \
    "jq -e 'keys_unsorted == [\"schemaVersion\",\"generatedAt\",\"features\",\"actions\",\"factory\",\"limits\",\"repositories\",\"claims\",\"ownerQueue\",\"questions\",\"mergeLine\",\"sweeps\",\"recent\",\"shipped\",\"sources\"]' '$f' >/dev/null"
  ok "$base: actions follows features" \
    "jq -e '[keys_unsorted[]] | index(\"actions\") == (index(\"features\") + 1)' '$f' >/dev/null"
  ok "$base: features is an array of strings containing merge-line" \
    "jq -e '(.features | type == \"array\" and all(.[]; type == \"string\") and (index(\"merge-line\") != null))' '$f' >/dev/null"
  ok "$base: features is an array of strings containing merge-line and actions" \
    "jq -e '(.features | type == \"array\" and all(.[]; type == \"string\") and (index(\"merge-line\") != null) and (index(\"actions\") != null) and (index(\"owner-release\") != null))' '$f' >/dev/null"
  ok "$base: actions is an object with exactly approve as a boolean" \
    "jq -e '(.actions | type == \"object\" and keys == [\"approve\"] and (.approve | type == \"boolean\"))' '$f' >/dev/null"
  ok "$base: factory keys match documented set" \
    "jq -e '(.factory | type == \"object\" and (keys == [\"enabled\",\"intakePause\",\"templateCommit\",\"version\"]))' '$f' >/dev/null"
  ok "$base: limits keys match documented set" \
    "jq -e '(.limits | type == \"object\" and (keys == [\"ciWaitMaxMinutes\",\"held\",\"maxAttempts\",\"maxClashRounds\",\"maxHeld\",\"slots\",\"slotsUsed\",\"stageTimeoutMinutes\"]))' '$f' >/dev/null"
  ok "$base: repository rows match documented keys" \
    "jq -e '(.repositories == null) or (.repositories | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"forge\",\"mergeMode\",\"name\",\"slug\",\"url\"])))' '$f' >/dev/null"
  ok "$base: claim rows match documented keys" \
    "jq -e '(.claims == null) or (.claims | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"attempts\",\"blockedBy\",\"clashRounds\",\"issue\",\"issueUrl\",\"kind\",\"lastProgressAt\",\"needsOwner\",\"ownerAction\",\"pr\",\"repository\",\"review\",\"skipped\",\"stage\",\"stageStartedAt\",\"startedAt\",\"status\",\"statusReason\",\"timeoutAt\",\"title\",\"waitingSince\",\"worker\",\"workspace\"])))' '$f' >/dev/null"
  ok "$base: claim blockedBy keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.blockedBy | type == \"object\" and (keys == [\"issue\",\"pr\"]))))' '$f' >/dev/null"
  ok "$base: claim review keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.review | type == \"object\" and (keys == [\"approved\",\"route\",\"verdict\",\"waitUntil\"]))))' '$f' >/dev/null"
  ok "$base: claim pr keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.pr | type == \"object\" and (keys == [\"additions\",\"checks\",\"deletions\",\"number\",\"state\",\"url\"]))))' '$f' >/dev/null"
  ok "$base: shipped rows match documented keys" \
    "jq -e '(.shipped == null) or (.shipped | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"additions\",\"deletions\",\"issue\",\"mergedAt\",\"pr\",\"repository\",\"title\",\"url\"])))' '$f' >/dev/null"
  ok "$base: claim worker keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.worker | type == \"object\" and (keys == [\"live\",\"model\",\"role\"]))))' '$f' >/dev/null"
  ok "$base: claim workspace keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.workspace | type == \"object\" and (keys == [\"branch\",\"name\"]))))' '$f' >/dev/null"
  ok "$base: mergeLine rows match documented keys" \
    "jq -e '(.mergeLine == null) or (.mergeLine | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"issue\",\"place\",\"pr\",\"repository\",\"status\",\"waitingSince\"])))' '$f' >/dev/null"
  ok "$base: ownerQueue rows match documented keys" \
    "jq -e '(.ownerQueue == null) or (.ownerQueue | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"issue\",\"since\",\"title\",\"type\",\"url\"])))' '$f' >/dev/null"
  ok "$base: questions rows match documented keys" \
    "jq -e '(.questions == null) or (.questions | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"askCount\",\"asks\",\"botId\",\"issue\",\"number\",\"since\",\"text\",\"title\"])))' '$f' >/dev/null"
  ok "$base: question asks and choices match documented keys" \
    "jq -e '(.questions // []) | all(.[]; (.asks == null) or (.asks | type == \"array\" and all(.[]; (keys == [\"choices\",\"freeText\",\"id\",\"multiple\",\"shortened\",\"text\"]) and (.choices | type == \"array\" and all(.[]; keys == [\"detail\",\"label\",\"recommended\",\"shortened\"])))))' '$f' >/dev/null"
  ok "$base: questions fields have documented types and limits" \
    "jq -e '
      def str_or_null: . == null or type == \"string\";
      (.questions == null) or (.questions | type == \"array\" and all(.[];
        (.botId | type == \"string\" and length > 0 and length <= 64 and test(\"^[A-Za-z0-9_.:-]{1,64}\$\")) and
        (.number | type == \"number\" and . == floor and . >= 1) and
        (.title | type == \"string\" and length <= 200) and
        (.text | str_or_null) and ((.text == null) or (.text | length <= 500)) and
        (.askCount | type == \"number\" and . == floor and . >= 1) and
        (.issue | str_or_null) and
        (.since == null or (.since | type == \"string\" and test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\$\"))) and
        (.asks == null or (.asks | type == \"array\" and all(.[];
          (.id | type == \"string\" and test(\"^[0-9a-f]{32}\$\")) and
          (.text | str_or_null) and ((.text == null) or (.text | length <= 500)) and
          (.shortened | type == \"boolean\") and
          (.choices | type == \"array\" and all(.[];
            (.label | str_or_null) and ((.label == null) or (.label | length <= 200)) and
            (.detail | str_or_null) and ((.detail == null) or (.detail | length <= 500)) and
            (.recommended | type == \"boolean\") and
            (.shortened | type == \"boolean\"))) and
          (.multiple | type == \"boolean\") and
          (.freeText | type == \"boolean\") and (.freeText == true))))
      ))' '$f' >/dev/null"
  ok "$base: each ask recommends at most one choice and all ask ids are unique" \
    "jq -e '
      ((.questions // []) | all(.[]; (.asks == null) or (.asks | all(.[]; ([.choices[] | select(.recommended == true)] | length) <= 1)))) and
      (((.questions // []) | map(.asks // []) | flatten | map(.id) | length) == ((.questions // []) | map(.asks // []) | flatten | map(.id) | unique | length))
    ' '$f' >/dev/null"
  ok "$base: questions botId and number pairs are unique" \
    "jq -e '((.questions // []) | map([.botId,.number]) | length) == ((.questions // []) | map([.botId,.number]) | unique | length)' '$f' >/dev/null"
  ok "$base: questions are oldest first with null since rows last" \
    "jq -e '
      (.questions // []) as \$q |
      \$q == ((\$q | map(select(.since != null)) | sort_by([.since, .number])) + (\$q | map(select(.since == null)) | sort_by(.number)))
    ' '$f' >/dev/null"
  ok "$base: questions carry no control characters or absolute paths" \
    "jq -e '(.questions // []) | all(.[]; ((.title // \"\") + (.text // \"\") | test(\"[[:cntrl:]]\") | not) and (((.title // \"\") + (.text // \"\")) | contains(\"/Users/\") | not))' '$f' >/dev/null"
  ok "$base: asks and choices carry no control characters or absolute paths" \
    "jq -e '
      (.questions // [])
      | all(.[];
          ((.asks // [])
           | all(.[];
               (((.text // \"\") + ([.choices[] | ((.label // \"\") + (.detail // \"\"))] | join(\"\"))) as \$t
                | ((\$t | test(\"[[:cntrl:]]\") | not) and (\$t | contains(\"/Users/\") | not)))))
        )
    ' '$f' >/dev/null"
  ok "$base: sweeps rows match documented keys" \
    "jq -e '(.sweeps == null) or (.sweeps | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"enabled\",\"lastRunAt\",\"lastStatus\",\"name\"])))' '$f' >/dev/null"
  ok "$base: recent rows match documented keys" \
    "jq -e '(.recent == null) or (.recent | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"issue\",\"stage\",\"time\",\"type\"])))' '$f' >/dev/null"
  ok "$base: sources rows match documented keys" \
    "jq -e '(.sources | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"message\",\"name\",\"readAt\",\"state\"])))' '$f' >/dev/null"

  ok "$base: every timestamp is null or UTC YYYY-MM-DDTHH:MM:SSZ" \
    "jq -e --arg re '$TS_RE' '
      def ts_ok: . == null or (type == \"string\" and test(\$re));
      (.generatedAt | type == \"string\" and test(\$re)) and
      ((.claims // []) | all(.[];
        (.startedAt | ts_ok) and (.stageStartedAt | ts_ok) and (.lastProgressAt | ts_ok) and
        (.waitingSince | ts_ok) and (.timeoutAt | ts_ok) and (.review.waitUntil | ts_ok))) and
      ((.ownerQueue // []) | all(.[]; (.since | ts_ok))) and
      ((.questions // []) | all(.[]; (.since | ts_ok))) and
      ((.mergeLine // []) | all(.[]; (.waitingSince | ts_ok))) and
      ((.sweeps // []) | all(.[]; (.lastRunAt | ts_ok))) and
      ((.recent // []) | all(.[]; (.time | ts_ok))) and
      ((.shipped // []) | all(.[]; (.mergedAt | ts_ok))) and
      ((.sources // []) | all(.[]; (.readAt | ts_ok)))
    ' '$f' >/dev/null"

  ok "$base: sources state is in closed list" \
    "jq -e '[.sources[]?.state] | all(.[]; . == \"ok\" or . == \"failed\" or . == \"not-requested\")' '$f' >/dev/null"
  ok "$base: sources name is in closed list" \
    "jq -e '[.sources[]?.name] | all(.[]; . == \"factory-files\" or . == \"orca\" or . == \"orca-questions\" or . == \"linear\" or . == \"forge\")' '$f' >/dev/null"
  ok "$base: sources name is the closed set in order" \
    "jq -e '(.sources | map(.name)) == [\"factory-files\",\"orca\",\"orca-questions\",\"linear\",\"forge\"]' '$f' >/dev/null"
  ok "$base: sources message is null when ok and otherwise a fixed phrase" \
    "jq -e '(.sources // []) | all(.[];
      (if .state == \"ok\" then .message == null
       else (.message == null or .message == \"factory files read failed\" or .message == \"orca not reachable\" or .message == \"orca questions read failed\" or .message == \"linear read failed\" or .message == \"github checks read failed\" or .message == \"gitlab checks read failed\" or .message == \"remote not requested\") end))' '$f' >/dev/null"
  ok "$base: claim stage is null or in known stage list" \
    "jq -e '(.claims // []) | all(.[]; (.stage == null) or (.stage as \$v | [\"claimed\",\"triage\",\"architect\",\"spec\",\"dev\",\"qa\",\"review\",\"fix\",\"ci-wait\",\"pr-maintenance\",\"merge-queue\",\"merging\",\"awaiting-approval\",\"done\",\"released\",\"idea-design\",\"idea-criteria\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: claim status is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.status == null) or (.status as \$v | [\"done\",\"needs-you-gave-up\",\"needs-you-approve-merge\",\"needs-you-decision\",\"waiting-other-work\",\"waiting-reviews\",\"merging\",\"stuck\",\"at-risk\",\"working\",\"requeued\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: claim review route is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.review.route == null) or (.review.route as \$v | [\"worker-fallback\",\"bot\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: claim review verdict is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.review.verdict == null) or (.review.verdict as \$v | [\"approved\",\"changes-requested\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: worker routes carry no review verdict; only the bot route carries botVerdict" \
    "jq -e '(.claims // []) | all(.[]; (.review.verdict == null) or (.review.route == \"bot\"))' '$f' >/dev/null"
  ok "$base: claim pr state is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.pr.state == null) or (.pr.state as \$v | [\"open\",\"merged\",\"closed\",\"draft\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: claim pr checks is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.pr.checks == null) or (.pr.checks as \$v | [\"passing\",\"pending\",\"failing\",\"none\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: claim worker role is null or in closed list" \
    "jq -e '(.claims // []) | all(.[]; (.worker.role == null) or (.worker.role as \$v | [\"triage\",\"architect\",\"spec-validator\",\"developer\",\"qa-validator\",\"code-reviewer\",\"pr-maintenance\",\"factory-lead\",\"installer\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: repository mergeMode is null or in closed list" \
    "jq -e '(.repositories // []) | all(.[]; (.mergeMode == null) or (.mergeMode as \$v | [\"auto\",\"onApproval\",\"never\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: ownerQueue type is in closed list" \
    "jq -e '(.ownerQueue // []) | all(.[]; .type as \$v | [\"needs-human\",\"decision\",\"approve-merge\"] | index(\$v) != null)' '$f' >/dev/null"
  ok "$base: sweeps lastStatus is null or in closed list" \
    "jq -e '(.sweeps // []) | all(.[]; (.lastStatus == null) or (.lastStatus as \$v | [\"ok\",\"failed\",\"skipped\",\"running\"] | index(\$v) != null))' '$f' >/dev/null"
  ok "$base: recent type is in closed list" \
    "jq -e '(.recent // []) | all(.[]; .type as \$v | [\"worker_start\",\"merged\",\"action\"] | index(\$v) != null)' '$f' >/dev/null"
  ok "$base: field value types match documented types" \
    "jq -e '
      def int_or_null: . == null or (type == \"number\" and . == floor);
      def str_or_null: . == null or type == \"string\";
      def bool_or_null: . == null or type == \"boolean\";
      def str: type == \"string\";
      (.schemaVersion | type == \"number\" and . == 1) and
      (.actions | type == \"object\" and (.approve | type == \"boolean\")) and
      (.factory | (.enabled | bool_or_null) and (.templateCommit | str_or_null) and (.version | str_or_null) and
        (.intakePause == null or (.intakePause | type == \"object\" and
          (.owner | str) and (.reason | str_or_null) and (.setAt | str_or_null) and (.expiresAt | str)))) and
      (.limits | (.slots | int_or_null) and (.slotsUsed | int_or_null) and (.held | int_or_null) and
        (.maxHeld | int_or_null) and (.stageTimeoutMinutes | int_or_null) and
        (.ciWaitMaxMinutes | int_or_null) and (.maxAttempts | int_or_null) and
        (.maxClashRounds | int_or_null)) and
      (.repositories == null or (.repositories | all(.[];
        (.name | str) and (.slug | str_or_null) and (.forge | str_or_null) and
        (.url | str_or_null) and (.mergeMode | str_or_null)))) and
      (.claims == null or (.claims | all(.[];
        (.issue | str) and (.title | str_or_null) and (.issueUrl | str_or_null) and
        (.kind | str_or_null) and (.repository | str_or_null) and
        (.stage | str_or_null) and (.status | str_or_null) and (.statusReason | str_or_null) and
        (.needsOwner | bool_or_null) and (.ownerAction | str_or_null) and
        (.attempts | int_or_null) and
        (.clashRounds | int_or_null) and
        (.skipped == null or (.skipped | type == \"array\" and all(.[]; type == \"string\"))) and
        (.blockedBy | (.pr | int_or_null) and (.issue | str_or_null)) and
        (.review | (.route | str_or_null) and (.verdict | str_or_null) and (.approved | bool_or_null)) and
        (.pr | (.number | int_or_null) and (.url | str_or_null) and (.state | str_or_null) and (.checks | str_or_null) and (.additions | int_or_null) and (.deletions | int_or_null)) and
        (.worker | (.role | str_or_null) and (.live | bool_or_null) and (.model | str_or_null)) and
        (.workspace | (.name | str_or_null) and (.branch | str_or_null))))) and
      (.ownerQueue == null or (.ownerQueue | all(.[];
        (.type | str) and (.issue | str) and (.title | str_or_null) and (.url | str_or_null)))) and
      (.questions == null or (.questions | all(.[];
        (.botId | str) and (.number | int_or_null) and
        (.title | str) and (.text | str_or_null) and
        (.askCount | int_or_null) and (.issue | str_or_null) and (.since | str_or_null) and
        (.asks == null or (.asks | all(.[];
          (.id | str) and (.text | str_or_null) and (.shortened | type == \"boolean\") and
          (.choices | type == \"array\" and all(.[];
            (.label | str_or_null) and (.detail | str_or_null) and
            (.recommended | type == \"boolean\") and (.shortened | type == \"boolean\"))) and
          (.multiple | type == \"boolean\") and (.freeText | type == \"boolean\"))))))) and
      (.mergeLine == null or (.mergeLine | all(.[];
        ((.place | type) == \"number\" and .place == (.place | floor) and .place >= 1) and
        (.status | type == \"string\" and (. == \"merging\" or . == \"waiting\")) and
        (.issue | str) and (.repository | str_or_null) and
        ((.pr | type) == \"number\" and .pr == (.pr | floor)) and
        (.waitingSince | str_or_null)))) and
      (.sweeps == null or (.sweeps | all(.[];
        (.name | str) and (.enabled | bool_or_null) and (.lastStatus | str_or_null)))) and
      (.recent == null or (.recent | all(.[];
        (.issue | str_or_null) and (.type | str) and (.stage | str_or_null)))) and
      (.shipped == null or (.shipped | all(.[];
        (.issue | str) and (.title | str_or_null) and (.repository | str_or_null) and
        ((.pr | type) == \"number\" and .pr == (.pr | floor) and .pr >= 1) and
        (.url | str_or_null) and (.mergedAt | str) and
        (.additions | int_or_null) and (.deletions | int_or_null)))) and
      (.sources | all(.[]; (.name | str) and (.state | str) and (.message | str_or_null)))
    ' '$f' >/dev/null"
  ok "$base: review stage claims have no merge wait deadline" \
    "jq -e '(.claims // []) | all(.[]; (.stage != \"review\") or (.review.waitUntil == null))' '$f' >/dev/null"
  ok "$base: ownerQueue issues are unique" \
    "jq -e '((.ownerQueue // []) | map(.issue) | length) == ((.ownerQueue // []) | map(.issue) | unique | length)' '$f' >/dev/null"
  ok "$base: claim ownerAction is a documented phrase or null" \
    "jq -e '(.claims // []) | all(.[];
      (.ownerAction == null) or
      (.ownerAction == \"answer the open question on the ticket\") or
      (.ownerAction == \"review the needs-human label\") or
      (.ownerAction == \"merge the pull request by hand\") or
      ((.ownerAction | type) == \"string\" and (.ownerAction | test(\"^add .+ or comment .+$\")))
    )' '$f' >/dev/null"
  ok "$base: claim ownerAction matches owner status" \
    "jq -e '(.claims // []) | all(.[];
      if .status == \"needs-you-approve-merge\" then
        (.ownerAction == \"merge the pull request by hand\") or
        ((.ownerAction | type) == \"string\" and (.ownerAction | test(\"^add .+ or comment .+$\")))
      elif .status == \"needs-you-gave-up\" then .ownerAction == \"review the needs-human label\"
      elif .status == \"needs-you-decision\" then .ownerAction == \"answer the open question on the ticket\"
      else .ownerAction == null end
    )' '$f' >/dev/null"
  ok "$base: awaiting-approval ownerAction matches repository mergeMode" \
    "jq -e '
      (.repositories // []) as \$repos |
      (.claims // []) | all(.[];
        . as \$c |
        ((\$repos | map(select(.slug == \$c.repository)) | .[0].mergeMode) // null) as \$mm |
        if \$c.stage == \"awaiting-approval\" then
          (if \$mm == \"never\" then \$c.ownerAction == \"merge the pull request by hand\"
           else ((\$c.ownerAction | type) == \"string\" and (\$c.ownerAction | test(\"^add .+ or comment .+$\"))) end)
        else true end
      )' '$f' >/dev/null"
  ok "$base: awaiting-approval claims have a null or never-empty ownerAction regardless of repository mergeMode" \
    "jq -e '
      (.claims // []) | all(.[];
        if .stage == \"awaiting-approval\" then (.ownerAction | type) == \"string\" and (.ownerAction | length) > 0
        else true end
      )' '$f' >/dev/null"
  ok "$base: recent has at most 20 entries" \
    "jq -e '(.recent == null) or (.recent | type == \"array\" and length <= 20)' '$f' >/dev/null"
  ok "$base: shipped has at most 50 rows, newest first, with paired integer or null counts" \
    "jq -e '
      (.shipped == null) or (.shipped |
        (length <= 50) and
        ([.[].mergedAt] == ([.[].mergedAt] | sort | reverse)) and
        all(.[]; ((.additions == null and .deletions == null) or
          ((.additions | type) == \"number\" and .additions == (.additions | floor) and .additions >= 0 and
           (.deletions | type) == \"number\" and .deletions == (.deletions | floor) and .deletions >= 0))))
    ' '$f' >/dev/null"
  ok "$base: no DEV- ticket key appears" "! grep -q 'DEV-' '$f'"
  ok "$base: no pstonesudol string appears" "! grep -q 'pstonesudol' '$f'"
  ok "$base: no em dash appears" "! grep -Fq '$EM_DASH' '$f'"
  ok "$base: no en dash appears" "! grep -Fq '$EN_DASH' '$f'"
  ok "$base: statusReason is in the documented list for its status" \
    "jq -e '
      (.claims // []) | all(.[];
        .status as \$s | .statusReason as \$r |
        if \$s == null then \$r == null
        elif \$s == \"done\" then (\$r == \"stage is done\" or \$r == \"released, ticket closed\")
        elif \$s == \"needs-you-gave-up\" then \$r == \"released, ticket open with needs-human label\"
        elif \$s == \"requeued\" then \$r == \"requeued, ticket open without needs-human label\"
        elif \$s == \"needs-you-approve-merge\" then \$r == \"stage is awaiting-approval\"
        elif \$s == \"needs-you-decision\" then \$r == \"on hold, no overlap or blocker recorded\"
        elif \$s == \"waiting-other-work\" then (\$r == \"on hold, overlap or blocker recorded\" or \$r == \"on hold, waiting for a recorded pull request or ticket\")
        elif \$s == \"waiting-reviews\" then (\$r == \"review wait still running\" or \$r == \"bot review requested, no reply yet\")
        elif \$s == \"merging\" then (\$r == \"stage is merge-queue\" or \$r == \"stage is merging\" or \$r == \"review approved, waiting for the tests or the merge queue\")
        elif \$s == \"stuck\" then (\$r == \"worker stage with no live worker\" or \$r == \"past the time limit\")
        elif \$s == \"at-risk\" then (\$r == \"past 70 percent of the stage time limit\" or \$r == \"past 70 percent of the CI wait limit\")
        elif \$s == \"working\" then (\$r == \"worker live\" or \$r == \"active claim, no earlier rule matched\" or \$r == \"handing over to the next worker\" or \$r == \"draft pull request open while QA runs\")
        else true end
      )
    ' '$f' >/dev/null"
  ok "$base: limits.held and slotsUsed match the claims" \
    "jq -e '
      ((.claims // []) | map(select(.kind == \"impl\"))) as \$impl |
      (\$impl | map(select(.status == \"needs-you-decision\" or .status == \"waiting-other-work\")) | length) as \$held |
      (\$impl | map(select(.stage == \"done\" or .stage == \"released\")) | length) as \$terminal |
      ((\$impl | length) - \$held - \$terminal) as \$active |
      (.limits.held == null or .limits.held == \$held) and
      (.limits.slotsUsed == null or .limits.slotsUsed == \$active)
    ' '$f' >/dev/null"
  ok "$base: a healthy bot review wait has timeoutAt no more than 30 minutes after generatedAt" \
    "jq -e '
      def epoch: fromdateiso8601;
      (.generatedAt | epoch) as \$gen |
      (.claims // []) | all(.[];
        if .stage == \"review\" and .review.route == \"bot\" and .review.waitUntil == null and .status == \"waiting-reviews\"
        then (.timeoutAt != null) and (((.timeoutAt | epoch) - \$gen) >= 0) and (((.timeoutAt | epoch) - \$gen) <= 1800)
        else true end
      )
    ' '$f' >/dev/null"
done

echo "--- scenario coverage"
ok "working.json has a working claim" "jq -e 'any(.claims[]; .status == \"working\")' '$EX/working.json' >/dev/null"
ok "working.json has a waiting-reviews claim with a UTC waitUntil" \
  "jq -e 'any(.claims[]; .status == \"waiting-reviews\" and (.review.waitUntil | type) == \"string\")' '$EX/working.json' >/dev/null"
ok "working.json has a bot review waiting for its reply with no review wait deadline" \
  "jq -e 'any(.claims[]; .status == \"waiting-reviews\" and .stage == \"review\" and .review.route == \"bot\" and .review.waitUntil == null and .statusReason == \"bot review requested, no reply yet\")' '$EX/working.json' >/dev/null"
ok "at-risk.json has an at-risk claim" "jq -e 'any(.claims[]; .status == \"at-risk\")' '$EX/at-risk.json' >/dev/null"
ok "stuck.json has a stuck claim" "jq -e 'any(.claims[]; .status == \"stuck\")' '$EX/stuck.json' >/dev/null"
ok "on-hold.json has a needs-you-decision claim" "jq -e 'any(.claims[]; .status == \"needs-you-decision\")' '$EX/on-hold.json' >/dev/null"
ok "on-hold.json has a waiting-other-work claim blocked by a file overlap" \
  "jq -e 'any(.claims[]; .status == \"waiting-other-work\" and .blockedBy.pr != null)' '$EX/on-hold.json' >/dev/null"
ok "on-hold.json has a waiting-other-work claim blocked by a ticket dependency" \
  "jq -e 'any(.claims[]; .status == \"waiting-other-work\" and .blockedBy.pr == null and .blockedBy.issue != null)' '$EX/on-hold.json' >/dev/null"
ok "on-hold.json has a recorded wait claim with the new reason and blockedBy.pr set" \
  "jq -e 'any(.claims[]; .status == \"waiting-other-work\" and .statusReason == \"on hold, waiting for a recorded pull request or ticket\" and .blockedBy.pr != null and .needsOwner == false)' '$EX/on-hold.json' >/dev/null"
ok "working.json has an approved review waiting for tests or merge" \
  "jq -e 'any(.claims[]; .stage == \"review\" and .review.approved == true and .worker.live == false and .status == \"merging\" and .statusReason == \"review approved, waiting for the tests or the merge queue\")' '$EX/working.json' >/dev/null"
ok "awaiting-approval.json has a needs-you-approve-merge claim" \
  "jq -e 'any(.claims[]; .status == \"needs-you-approve-merge\")' '$EX/awaiting-approval.json' >/dev/null"
ok "awaiting-approval.json has a needs-you-approve-merge claim on an auto repository" \
  "jq -e '
    (.repositories // []) as \$repos |
    any(.claims[]; . as \$c | \$c.stage == \"awaiting-approval\" and
      ((\$repos | map(select(.slug == \$c.repository)) | .[0].mergeMode) == \"auto\"))
  ' '$EX/awaiting-approval.json' >/dev/null"
ok "gave-up.json has a needs-you-gave-up claim" "jq -e 'any(.claims[]; .status == \"needs-you-gave-up\")' '$EX/gave-up.json' >/dev/null"
ok "nothing-active.json has claims: [] and every source ok" \
  "jq -e '.claims == [] and (.sources | length > 0 and all(.[]; .state == \"ok\"))' '$EX/nothing-active.json' >/dev/null"
ok "failed-source.json has a failed linear source with the fixed phrase" \
  "jq -e 'any(.sources[]; .name == \"linear\" and .state == \"failed\" and .message == \"linear read failed\")' '$EX/failed-source.json' >/dev/null"
ok "failed-source.json has claims present with null title and issueUrl" \
  "jq -e '(.claims | length > 0) and all(.claims[]; .title == null and .issueUrl == null)' '$EX/failed-source.json' >/dev/null"
ok "exactly one example carries a live intakePause object" \
  "[ \"\$(jq -s '[.[] | select(.factory.intakePause != null and (.factory.intakePause | type) == \"object\")] | length' '$EX'/*.json)\" = 1 ]"
ok "nothing-active.json carries the live owner pause" \
  "jq -e '.factory.intakePause.owner == \"owner\" and .factory.intakePause.reason == \"owner paused new work\" and (.factory.intakePause.setAt | type) == \"string\" and (.factory.intakePause.expiresAt | type) == \"string\"' '$EX/nothing-active.json' >/dev/null"
ok "awaiting-approval.json has open question rows" \
  "jq -e '(.questions | type == \"array\" and length > 0 and all(.[]; .since != null and .issue != null))' '$EX/awaiting-approval.json' >/dev/null"
ok "on-hold.json has open question rows including a null ticket and null since" \
  "jq -e '(.questions | type == \"array\" and length > 0 and any(.[]; .issue == null and .since == null))' '$EX/on-hold.json' >/dev/null"
ok "failed-source.json has questions null and the orca-questions source failed" \
  "jq -e '.questions == null and any(.sources[]; .name == \"orca-questions\" and .state == \"failed\" and .message == \"orca questions read failed\")' '$EX/failed-source.json' >/dev/null"
ok "working.json has a full shipped row and an older-style null title and counts row inside 3 days of generatedAt" \
  "jq -e '
    def epoch: fromdateiso8601;
    (.generatedAt | epoch) as \$g |
    (.shipped | any(.[]; .title != null and .repository != null and .url != null and .additions != null and .deletions != null and ((\$g - (.mergedAt | epoch)) <= 259200))) and
    (.shipped | any(.[]; .title == null and .additions == null and .deletions == null and ((\$g - (.mergedAt | epoch)) <= 259200)))
  ' '$EX/working.json' >/dev/null"
ok "working.json has non-null line counts on its open pull requests" \
  "jq -e '(.claims | map(select(.pr.state == \"open\")) | length > 0) and (.claims | map(select(.pr.state == \"open\")) | all(.[]; (.pr.additions | type) == \"number\" and (.pr.deletions | type) == \"number\"))' '$EX/working.json' >/dev/null"
ok "nothing-active.json has shipped []" \
  "jq -e '.shipped == []' '$EX/nothing-active.json' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
