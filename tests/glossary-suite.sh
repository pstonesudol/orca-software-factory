#!/bin/bash
# tests/glossary-suite.sh
# Checks docs/GLOSSARY.md: required headings, one row per required term in alphabetical
# order, every policy and optional setting key with a destination, installer and app/script
# rows, no README label used as a term, working relative links and anchors, no em or en
# dashes, safe defaults and unread key notes.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-glossary.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

required_terms() {
  cat <<'EOF'
owner
bot
Factory Lead
worker
stage
worktree
checkout
forge
live factory
template
claim
held claim
lock
sweep
precheck
event automation
overlap gate
merge queue
merge mode
owner approval
review comment
idea lane
project mode
escalation
watched pull request
policy
playbook
SOUL.md
FACTORY_PLAN.md
snapshot
shim
label
scorer
OFS
triage
architect
spec
dev
qa
review
fix
EOF
}

optional_setting_paths() {
  cat <<'EOF'
repositories.<project>.forge
repositories.<project>.host
repositories.<project>.project
repositories.<project>.mergeMode
repositories.<project>.testCommands
repositories.<project>.prTitleRule
repositories.<project>.prScreenshots
repositories.<project>.draftDuringQa
repositories.<project>.allowBotMergeLocked
repositories.<project>.reviewWait
repositories.<project>.batch
repositories.<project>.batch.enabled
repositories.<project>.batch.maxSize
repositories.<project>.batch.testWhileWaiting
repositories.<project>.batch.checksRe
repositories.<project>.batch.requiredCheckCount
repositories.<project>.overlap.enabled
repositories.<project>.approval.command
merge.batch
merge.batch.testWhileWaiting
merge.batch.checksRe
merge.batch.requiredCheckCount
merge.reviewWait
merge.ciTotalWaitMaxMinutes
merge.queue.maxPassOvers
merge.approval.commandByForge
scoring.judgeModels
EOF
}

installer_values() {
  cat <<'EOF'
PROJECT_NAME
GITHUB_REPO
TEAM
CHECKOUT_PATH
LINEAR_WORKSPACE
CHECKS_RE
PROJECT_SLUG
FACTORY_LEAD_BOT_ID
EOF
}

app_item_patterns() {
  cat <<'EOF'
bot's model
soul.md
sweep schedules and event automations
claude_review_enabled
stage prompts
worktree folder
hardcoded label names
EOF
}

unread_keys() {
  cat <<'EOF'
linear.requiredLabels
linear.minPriority
linear.order
limits.hours
reconciliation.intakeEveryMinutes
reconciliation.healthEveryMinutes
prComments.signature
prComments.noEmDashes
merge.humanApprovalRequired
EOF
}

reconciliation_keys() {
  cat <<'EOF'
reconciliation.intakeEveryMinutes
reconciliation.healthEveryMinutes
EOF
}

term_rows() { # GLOSSARY   term<TAB>meaning<TAB>more
  awk '
    /^## Terms$/ { inside=1; next }
    inside && /^## / { exit }
    inside && /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n < 3) next
      term=c[1]; meaning=c[2]; more=c[3]
      gsub(/`/, "", term); gsub(/\*/, "", term)
      gsub(/^[[:space:]]+/, "", term); gsub(/[[:space:]]+$/, "", term)
      gsub(/^[[:space:]]+/, "", meaning); gsub(/[[:space:]]+$/, "", meaning)
      gsub(/^[[:space:]]+/, "", more); gsub(/[[:space:]]+$/, "", more)
      if (term == "") next
      if (tolower(term) == "term") next
      if (term ~ /^:?-+:?$/) next
      printf "%s\t%s\t%s\n", term, meaning, more
    }
  ' "$1"
}

term_keys() { # GLOSSARY
  term_rows "$1" | cut -f1 | tr '[:upper:]' '[:lower:]'
}

settings_rows() { # GLOSSARY   setting<TAB>what<TAB>default<TAB>where
  awk '
    /^## Settings$/ { inside=1; next }
    inside && /^## / { exit }
    inside && /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n < 4) next
      for (i = 1; i <= 4; i++) {
        gsub(/^[[:space:]]+/, "", c[i])
        gsub(/[[:space:]]+$/, "", c[i])
      }
      key=c[1]
      gsub(/`/, "", key)
      gsub(/\*/, "", key)
      gsub(/^[[:space:]]+/, "", key); gsub(/[[:space:]]+$/, "", key)
      if (key == "") next
      if (tolower(key) == "setting") next
      if (key ~ /^:?-+:?$/) next
      printf "%s\t%s\t%s\t%s\n", key, c[2], c[3], c[4]
    }
  ' "$1"
}

structure_problems() { # GLOSSARY README
  local g=$1 readme=$2
  [ -f "$g" ] || { echo "missing $g"; return 0; }
  grep -qx '## Terms' "$g" || echo "missing ## Terms"
  grep -qx '## Settings' "$g" || echo "missing ## Settings"
  grep -Fq '(docs/GLOSSARY.md)' "$readme" || echo "README.md does not link to docs/GLOSSARY.md"
}

term_row_problems() { # GLOSSARY
  local g=$1 rows term key matches n meaning
  rows=$(term_rows "$g")
  while IFS= read -r term; do
    [ -n "$term" ] || continue
    key=$(printf '%s' "$term" | tr '[:upper:]' '[:lower:]')
    matches=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" 'tolower($1) == k { print $0 }')
    n=$(printf '%s\n' "$matches" | grep -c . || true)
    if [ "$n" != 1 ]; then
      printf '%s: %s rows\n' "$term" "$n"
      continue
    fi
    meaning=$(printf '%s\n' "$matches" | head -n 1 | cut -f2)
    if [ -z "$(printf '%s' "$meaning" | tr -d '[:space:]')" ]; then
      printf '%s: empty meaning\n' "$term"
    fi
  done < <(required_terms)
}

term_order_problems() { # GLOSSARY
  local g=$1 actual sorted dups
  actual=$(term_keys "$g")
  sorted=$(printf '%s\n' "$actual" | LC_ALL=C sort)
  if [ "$actual" != "$sorted" ]; then
    echo "Terms rows are not in alphabetical order"
  fi
  dups=$(printf '%s\n' "$actual" | LC_ALL=C sort | uniq -d | grep . || true)
  [ -z "$dups" ] || printf 'duplicate Terms rows: %s\n' "$dups"
}

policy_setting_paths() { # EXAMPLE_JSON
  jq -r 'paths(type != "object") | map(tostring) | join(".")' "$1" \
    | sed -E 's/\.[0-9]+$//' \
    | sed -E 's/^repositories\.[^.]+\./repositories.<project>./' \
    | sed -E 's/^scoring\.families\..*$/scoring.families.<family>/' \
    | sed -E 's/^scoring\.judgeFor\..*$/scoring.judgeFor.<family>/' \
    | LC_ALL=C sort -u
}

required_setting_paths() {
  {
    policy_setting_paths "$D/policy/intake-policy.example.json"
    optional_setting_paths
  } | LC_ALL=C sort -u
}

setting_row_problems() { # GLOSSARY PATH
  local g=$1 path=$2 rows count where
  rows=$(settings_rows "$g")
  count=$(printf '%s\n' "$rows" | awk -F'\t' -v p="$path" '$1 == p { n++ } END { print n + 0 }')
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$path" "$count"
    return 0
  fi
  where=$(printf '%s\n' "$rows" | awk -F'\t' -v p="$path" '$1 == p { print $4; exit }')
  if [ -z "$(printf '%s' "$where" | tr -d '[:space:]')" ]; then
    printf '%s: empty Where to change it\n' "$path"
  fi
}

setting_paths_problems() { # GLOSSARY PATHS_FILE
  local g=$1 paths=$2 path
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    setting_row_problems "$g" "$path"
  done < "$paths"
}

required_items_problems() { # GLOSSARY
  local g=$1 rows keys lowered k pat
  rows=$(settings_rows "$g")
  keys=$(printf '%s\n' "$rows" | cut -f1)
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    if ! printf '%s\n' "$keys" | grep -Fqx -- "$k"; then
      printf 'missing installer row: %s\n' "$k"
    fi
  done < <(installer_values)
  lowered=$(printf '%s\n' "$keys" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r pat; do
    [ -n "$pat" ] || continue
    if ! printf '%s\n' "$lowered" | grep -Fq -- "$pat"; then
      printf 'missing app or script row: %s\n' "$pat"
    fi
  done < <(app_item_patterns)
}

label_as_term_problems() { # GLOSSARY README
  local g=$1 readme=$2 labels label
  labels=$(awk '/^## Labels$/{f=1;next} f&&/^## /{exit} f' "$readme" | sed -nE 's/^\| `([^`]+)` \|.*/\1/p')
  [ -n "$labels" ] || return 0
  while IFS= read -r label; do
    [ -n "$label" ] || continue
    if term_keys "$g" | grep -Fqx -- "$label"; then
      printf 'README label used as a term: %s\n' "$label"
    fi
  done <<< "$labels"
}

slugify() {
  tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 -]//g; s/^ +//; s/ +$//; s/ +/ /g; s/ /-/g'
}

slugs_of() { # FILE
  awk '/^#{1,6} / { line=$0; sub(/^#{1,6} /, "", line); print line }' "$1" | slugify
}

broken_links() { # GLOSSARY
  local g=$1 base links link path anchor target
  base=$(cd "$(dirname "$g")" && pwd)
  links=$(grep -oE '\]\([^)]*\)' "$g" | sed -E 's/^\]\(//; s/\)$//' || true)
  [ -n "$links" ] || return 0
  while IFS= read -r link; do
    [ -n "$link" ] || continue
    case "$link" in
      http://*|https://*|mailto:*) continue ;;
    esac
    path=${link%%#*}
    anchor=""
    case "$link" in
      *#*) anchor=${link#*#} ;;
    esac
    if [ -n "$path" ]; then target="$base/$path"; else target="$g"; fi
    if [ ! -e "$target" ]; then
      printf 'missing file for link %s: %s\n' "$link" "$path"
      continue
    fi
    if [ -n "$anchor" ]; then
      if ! slugs_of "$target" | grep -Fqx -- "$anchor"; then
        printf 'missing heading anchor for link %s: #%s\n' "$link" "$anchor"
      fi
    fi
  done <<< "$links"
}

dash_problems() { # GLOSSARY
  LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$1" || true
}

default_cell_problems() { # GLOSSARY KEY EXPECTED
  local g=$1 key=$2 want=$3 rows count def norm
  rows=$(settings_rows "$g")
  count=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }')
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$key" "$count"
    return 0
  fi
  def=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { print $3; exit }')
  norm=$(printf '%s' "$def" | sed -E 's/`//g' | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  if [ "$norm" != "$want" ]; then
    printf '%s: default is %s, expected %s\n' "$key" "$def" "$want"
  fi
}

unread_cell_problems() { # GLOSSARY KEY
  local g=$1 key=$2 rows count what
  rows=$(settings_rows "$g")
  count=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }')
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$key" "$count"
    return 0
  fi
  what=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { print $2; exit }')
  if ! printf '%s' "$what" | grep -Fq -- 'No script reads this.'; then
    printf '%s: missing No script reads this.\n' "$key"
  fi
}

reconcile_cell_problems() { # GLOSSARY KEY
  local g=$1 key=$2 rows count what lowered
  rows=$(settings_rows "$g")
  count=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }')
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$key" "$count"
    return 0
  fi
  what=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$key" '$1 == k { print $2; exit }')
  lowered=$(printf '%s' "$what" | tr '[:upper:]' '[:lower:]')
  if ! printf '%s' "$lowered" | grep -Fq -- 'automation'; then
    printf '%s: does not name the automation that sets the schedule\n' "$key"
  fi
  if ! printf '%s' "$lowered" | grep -Fq -- 'sweep schedule'; then
    printf '%s: does not say it does not change the sweep schedule\n' "$key"
  fi
}

sorted_required_terms() {
  required_terms | awk '{ print tolower($0) "\t" $0 }' | LC_ALL=C sort | cut -f2
}

make_fixture_readme() { # FILE
  cat > "$1" <<'EOF'
# Fixture

This is a fixture README.

## Labels

### Linear labels, on tickets

| Label | What it means | Who adds it |
| -- | -- | -- |
| `agent-ready` | Fixture label. | Owner |

See [the glossary](docs/GLOSSARY.md).
EOF
}

make_good_glossary() { # GLOSSARY
  local g=$1 term p what def v
  mkdir -p "$(dirname "$g")"
  {
    echo "# Glossary"
    echo
    echo "Fixture glossary; labels live in [the labels](../README.md#labels) and terms below at [the terms](#terms)."
    echo
    echo "## Terms"
    echo
    echo "| Term | Meaning | More |"
    echo "| --- | --- | --- |"
    while IFS= read -r term; do
      [ -n "$term" ] || continue
      printf '| %s | Fixture meaning for %s. | - |\n' "$term" "$term"
    done < <(sorted_required_terms)
    echo
    echo "## Settings"
    echo
    echo "### Policy"
    echo
    echo "| Setting | What it does | Default | Where to change it |"
    echo "| --- | --- | --- | --- |"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      what='Fixture setting.'
      def='x'
      case "$p" in
        enabled|merge.allowBotMerge)
          def='false' ;;
        reconciliation.intakeEveryMinutes|reconciliation.healthEveryMinutes)
          what='Fixture setting. The Orca automation sets the sweep schedule. No script reads this.' ;;
        linear.requiredLabels|linear.minPriority|linear.order|limits.hours|prComments.signature|prComments.noEmDashes|merge.humanApprovalRequired)
          what='Fixture setting. No script reads this.' ;;
      esac
      printf '| `%s` | %s | %s | ~/.orca/software-factory/intake-policy.json |\n' "$p" "$what" "$def"
    done < <(required_setting_paths)
    echo
    echo "### Installer values"
    echo
    echo "| Setting | What it does | Default | Where to change it |"
    echo "| --- | --- | --- | --- |"
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      printf '| `%s` | Fixture installer value. | x | setup/init.sh |\n' "$v"
    done < <(installer_values)
    echo
    echo "### Settings made in an app"
    echo
    echo "| Setting | What it does | Default | Where to change it |"
    echo "| --- | --- | --- | --- |"
    echo "| Each bot's model | Fixture app setting. | x | Orca app |"
    echo "| Each bot's SOUL.md | Fixture app setting. | x | ~/.orca/bots/<bot folder>/SOUL.md |"
    echo "| Sweep schedules and event automations | Fixture app setting. | x | Orca automations |"
    echo "| CLAUDE_REVIEW_ENABLED repository variable | Fixture app setting. | x | GitHub repository variables |"
    echo
    echo "### Script edits"
    echo
    echo "| Setting | What it does | Default | Where to change it |"
    echo "| --- | --- | --- | --- |"
    echo "| Stage prompts | Fixture script edit. | x | bin/stage.sh |"
    echo "| Worktree folder | Fixture script edit. | x | bin/lib.sh |"
    echo "| Hardcoded label names | Fixture script edit. | x | README Labels |"
  } > "$g"
}

clone_good() { # NAME
  local n=$1
  mkdir -p "$T/$n/docs"
  make_fixture_readme "$T/$n/README.md"
  cp "$T/good/docs/GLOSSARY.md" "$T/$n/docs/GLOSSARY.md"
}

echo "--- synthetic fixtures"
mkdir -p "$T/good/docs"
make_fixture_readme "$T/good/README.md"
make_good_glossary "$T/good/docs/GLOSSARY.md"
required_setting_paths > "$T/required-paths"

clone_good missing-term
grep -v '^| architect |' "$T/missing-term/docs/GLOSSARY.md" > "$T/missing-term/docs/GLOSSARY.md.tmp"
mv "$T/missing-term/docs/GLOSSARY.md.tmp" "$T/missing-term/docs/GLOSSARY.md"

clone_good duplicate-term
awk '
  /^## Settings$/ { print "| architect | Duplicate meaning. | - |" }
  { print }
' "$T/duplicate-term/docs/GLOSSARY.md" > "$T/duplicate-term/docs/GLOSSARY.md.tmp"
mv "$T/duplicate-term/docs/GLOSSARY.md.tmp" "$T/duplicate-term/docs/GLOSSARY.md"

clone_good order
awk '
  /^\| architect \|/ { arch=$0; next }
  /^\| bot \|/ { print; print arch; next }
  { print }
' "$T/order/docs/GLOSSARY.md" > "$T/order/docs/GLOSSARY.md.tmp"
mv "$T/order/docs/GLOSSARY.md.tmp" "$T/order/docs/GLOSSARY.md"

clone_good missing-setting
grep -vF '| `merge.mode` |' "$T/missing-setting/docs/GLOSSARY.md" > "$T/missing-setting/docs/GLOSSARY.md.tmp"
mv "$T/missing-setting/docs/GLOSSARY.md.tmp" "$T/missing-setting/docs/GLOSSARY.md"

clone_good empty-where
awk '
  /^\| `merge.mode` \|/ { print "| `merge.mode` | Fixture setting. | x |  |"; next }
  { print }
' "$T/empty-where/docs/GLOSSARY.md" > "$T/empty-where/docs/GLOSSARY.md.tmp"
mv "$T/empty-where/docs/GLOSSARY.md.tmp" "$T/empty-where/docs/GLOSSARY.md"

clone_good label-term
awk '
  /^## Settings$/ { print "| agent-ready | Fixture label meaning. | - |" }
  { print }
' "$T/label-term/docs/GLOSSARY.md" > "$T/label-term/docs/GLOSSARY.md.tmp"
mv "$T/label-term/docs/GLOSSARY.md.tmp" "$T/label-term/docs/GLOSSARY.md"

clone_good dangling-link
echo 'See [missing](no-such-file.md).' >> "$T/dangling-link/docs/GLOSSARY.md"

clone_good bad-anchor
echo 'See [bad anchor](../README.md#no-such-anchor).' >> "$T/bad-anchor/docs/GLOSSARY.md"

clone_good em-dash
EMDASH=$(printf '\342\200\224')
awk -v d="$EMDASH" '{ print } END { print "A line with an " d " mark." }' \
  "$T/em-dash/docs/GLOSSARY.md" > "$T/em-dash/docs/GLOSSARY.md.tmp"
mv "$T/em-dash/docs/GLOSSARY.md.tmp" "$T/em-dash/docs/GLOSSARY.md"

clone_good wrong-default
awk '
  /^\| `enabled` \|/ { print "| `enabled` | Fixture setting. | true | ~/.orca/software-factory/intake-policy.json |"; next }
  { print }
' "$T/wrong-default/docs/GLOSSARY.md" > "$T/wrong-default/docs/GLOSSARY.md.tmp"
mv "$T/wrong-default/docs/GLOSSARY.md.tmp" "$T/wrong-default/docs/GLOSSARY.md"

clone_good missing-unread
awk '
  /^\| `linear.requiredLabels` \|/ { print "| `linear.requiredLabels` | Fixture setting. | x | ~/.orca/software-factory/intake-policy.json |"; next }
  { print }
' "$T/missing-unread/docs/GLOSSARY.md" > "$T/missing-unread/docs/GLOSSARY.md.tmp"
mv "$T/missing-unread/docs/GLOSSARY.md.tmp" "$T/missing-unread/docs/GLOSSARY.md"

clone_good bad-structure
awk '!/^## Terms$/' "$T/bad-structure/docs/GLOSSARY.md" > "$T/bad-structure/docs/GLOSSARY.md.tmp"
mv "$T/bad-structure/docs/GLOSSARY.md.tmp" "$T/bad-structure/docs/GLOSSARY.md"
awk '{ gsub(/\(docs\/GLOSSARY\.md\)/, "(missing.md)"); print }' \
  "$T/bad-structure/README.md" > "$T/bad-structure/README.md.tmp"
mv "$T/bad-structure/README.md.tmp" "$T/bad-structure/README.md"

clone_good missing-required-items
awk '
  /^\| `PROJECT_NAME` \|/ { next }
  /^\| Each bot.s model \|/ { next }
  { print }
' "$T/missing-required-items/docs/GLOSSARY.md" > "$T/missing-required-items/docs/GLOSSARY.md.tmp"
mv "$T/missing-required-items/docs/GLOSSARY.md.tmp" "$T/missing-required-items/docs/GLOSSARY.md"

clone_good bad-reconcile-cell
awk '
  /^\| `reconciliation.intakeEveryMinutes` \|/ { print "| `reconciliation.intakeEveryMinutes` | Fixture setting. | x | ~/.orca/software-factory/intake-policy.json |"; next }
  { print }
' "$T/bad-reconcile-cell/docs/GLOSSARY.md" > "$T/bad-reconcile-cell/docs/GLOSSARY.md.tmp"
mv "$T/bad-reconcile-cell/docs/GLOSSARY.md.tmp" "$T/bad-reconcile-cell/docs/GLOSSARY.md"

out="$(structure_problems "$T/good/docs/GLOSSARY.md" "$T/good/README.md")"
ok "good fixture passes the structure check" '[ -z "$out" ]'
out="$(term_row_problems "$T/good/docs/GLOSSARY.md")"
ok "good fixture has one non-empty row per required term" '[ -z "$out" ]'
out="$(term_order_problems "$T/good/docs/GLOSSARY.md")"
ok "good fixture has alphabetical Terms rows" '[ -z "$out" ]'
out="$(setting_paths_problems "$T/good/docs/GLOSSARY.md" "$T/required-paths")"
ok "good fixture has a row with a destination for every policy and optional key" '[ -z "$out" ]'
out="$(required_items_problems "$T/good/docs/GLOSSARY.md")"
ok "good fixture has rows for all installer, app and script items" '[ -z "$out" ]'
out="$(label_as_term_problems "$T/good/docs/GLOSSARY.md" "$T/good/README.md")"
ok "good fixture uses no README label as a term" '[ -z "$out" ]'
out="$(broken_links "$T/good/docs/GLOSSARY.md")"
ok "good fixture passes the link and anchor check" '[ -z "$out" ]'
out="$(dash_problems "$T/good/docs/GLOSSARY.md")"
ok "good fixture passes the dash check" '[ -z "$out" ]'
out="$(default_cell_problems "$T/good/docs/GLOSSARY.md" enabled false)"
ok "good fixture shows the enabled default false" '[ -z "$out" ]'
out="$(default_cell_problems "$T/good/docs/GLOSSARY.md" merge.allowBotMerge false)"
ok "good fixture shows the merge.allowBotMerge default false" '[ -z "$out" ]'
out="$(unread_cell_problems "$T/good/docs/GLOSSARY.md" linear.requiredLabels)"
ok "good fixture notes that no script reads an unread key" '[ -z "$out" ]'
out="$(reconcile_cell_problems "$T/good/docs/GLOSSARY.md" reconciliation.intakeEveryMinutes)"
ok "good fixture says the automation sets the sweep schedule" '[ -z "$out" ]'

out="$(term_row_problems "$T/missing-term/docs/GLOSSARY.md")"
ok "missing term row is reported with the term" 'printf "%s\n" "$out" | grep -q "architect"'
out="$(term_row_problems "$T/duplicate-term/docs/GLOSSARY.md")"
ok "duplicated term row is reported with its count" 'printf "%s\n" "$out" | grep -q "architect: 2 rows"'
out="$(term_order_problems "$T/order/docs/GLOSSARY.md")"
ok "out-of-order terms are reported" '[ -n "$out" ]'
out="$(setting_row_problems "$T/missing-setting/docs/GLOSSARY.md" merge.mode)"
ok "missing setting path is reported" 'printf "%s\n" "$out" | grep -q "merge.mode: 0 rows"'
out="$(setting_row_problems "$T/empty-where/docs/GLOSSARY.md" merge.mode)"
ok "empty Where to change it cell is reported" 'printf "%s\n" "$out" | grep -q "empty Where to change it"'
out="$(label_as_term_problems "$T/label-term/docs/GLOSSARY.md" "$T/label-term/README.md")"
ok "README label used as a term is reported" 'printf "%s\n" "$out" | grep -q "agent-ready"'
out="$(broken_links "$T/dangling-link/docs/GLOSSARY.md")"
ok "dangling relative link is reported" 'printf "%s\n" "$out" | grep -q "no-such-file"'
out="$(broken_links "$T/bad-anchor/docs/GLOSSARY.md")"
ok "bad heading anchor is reported" 'printf "%s\n" "$out" | grep -q "no-such-anchor"'
out="$(dash_problems "$T/em-dash/docs/GLOSSARY.md")"
ok "an em dash is reported" 'printf "%s\n" "$out" | grep -q "A line with an"'
out="$(default_cell_problems "$T/wrong-default/docs/GLOSSARY.md" enabled false)"
ok "wrong enabled default is reported" 'printf "%s\n" "$out" | grep -q "enabled"'
out="$(unread_cell_problems "$T/missing-unread/docs/GLOSSARY.md" linear.requiredLabels)"
ok "missing No script reads this. note is reported" 'printf "%s\n" "$out" | grep -q "linear.requiredLabels"'
out="$(structure_problems "$T/bad-structure/docs/GLOSSARY.md" "$T/bad-structure/README.md")"
ok "missing structure heading and README link are reported" 'printf "%s\n" "$out" | grep -q "missing ## Terms" && printf "%s\n" "$out" | grep -q "README.md does not link"'
out="$(required_items_problems "$T/missing-required-items/docs/GLOSSARY.md")"
ok "missing installer and app rows are reported" 'printf "%s\n" "$out" | grep -q "missing installer row: PROJECT_NAME" && printf "%s\n" "$out" | grep -q "missing app or script row: bot.s model"'
out="$(reconcile_cell_problems "$T/bad-reconcile-cell/docs/GLOSSARY.md" reconciliation.intakeEveryMinutes)"
ok "reconciliation row without the automation note is reported" 'printf "%s\n" "$out" | grep -q "does not name the automation"'

echo "--- real glossary"
G="$D/docs/GLOSSARY.md"
out="$(structure_problems "$G" "$D/README.md")"
ok "docs/GLOSSARY.md exists with ## Terms and ## Settings and README links to it" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(term_row_problems "$G")"
ok "every required term has exactly one row with a non-empty meaning" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(term_order_problems "$G")"
ok "Terms rows are alphabetical with no duplicate rows" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
required_setting_paths > "$T/real-paths"
out="$(setting_paths_problems "$G" "$T/real-paths")"
ok "every policy and optional setting key has one row with a non-empty Where to change it" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(required_items_problems "$G")"
ok "all installer values, app settings and script edits have a row" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(label_as_term_problems "$G" "$D/README.md")"
ok "no README label is the first cell of a Terms row" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(broken_links "$G")"
ok "every relative link and heading anchor in the glossary resolves" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(dash_problems "$G")"
ok "the glossary contains no em dash or en dash" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(default_cell_problems "$G" enabled false)"
ok "the enabled row shows false as the default" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(default_cell_problems "$G" merge.allowBotMerge false)"
ok "the merge.allowBotMerge row shows false as the default" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
while IFS= read -r key; do
  [ -n "$key" ] || continue
  out="$(unread_cell_problems "$G" "$key")"
  ok "the $key row says no script reads it" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
done < <(unread_keys)
while IFS= read -r key; do
  [ -n "$key" ] || continue
  out="$(reconcile_cell_problems "$G" "$key")"
  ok "the $key row says the automation sets the sweep schedule" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
done < <(reconciliation_keys)

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
