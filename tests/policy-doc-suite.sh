#!/bin/bash
# tests/policy-doc-suite.sh
# Checks docs/POLICY.md: every policy key in the example, every key read by a script and
# every optional key has exactly one row with a type, default, meaning and reader list;
# Validated values, safe defaults, unread notes, reader samples, Override order rows,
# glossary coverage, links, anchors, dashes and the README/GUIDE/INIT pointers.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-policy-doc.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

jq -r 'keys_unsorted[]' "$D/policy/intake-policy.example.json" > "$T/roots"

policy_key_paths() { # EXAMPLE_JSON
  jq -r 'paths(type != "object") | map(tostring) | join(".")' "$1" \
    | sed -E 's/\.[0-9]+$//' \
    | sed -E 's/^repositories\.[^.]+\./repositories.<project>./' \
    | sed -E 's/^scoring\.families\..*$/scoring.families.<family>/' \
    | sed -E 's/^scoring\.judgeFor\..*$/scoring.judgeFor.<family>/'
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
repositories.<project>.reviewWait.checks
repositories.<project>.reviewWait.bots
repositories.<project>.reviewWait.maxMinutes
repositories.<project>.batch
repositories.<project>.batch.enabled
repositories.<project>.batch.maxSize
repositories.<project>.batch.testWhileWaiting
repositories.<project>.batch.checksRe
repositories.<project>.batch.requiredCheckCount
merge.batch
merge.batch.testWhileWaiting
merge.batch.checksRe
merge.batch.requiredCheckCount
repositories.<project>.overlap.enabled
repositories.<project>.approval.command
merge.reviewWait
merge.ciTotalWaitMaxMinutes
merge.queue.maxPassOvers
merge.approval.commandByForge
scoring.judgeModels
merge.reviewWait.checks
merge.reviewWait.bots
merge.reviewWait.maxMinutes
merge.approval.commandByForge.<forge>
EOF
}

ignored_script_paths() {
  cat <<'EOF'
# setup/init.sh, setup/doctor.sh and setup/orca-factory.sh read .version from the snapshot manifest or the VERSION file, not the policy.
version
EOF
}

all_script_lines() { # ROOT
  local root=$1 f
  for f in "$root"/bin/*.sh "$root"/prechecks/*.sh "$root"/setup/*.sh "$root"/automations/*.sh; do
    [ -f "$f" ] || continue
    grep -hvE '^[[:space:]]*#' "$f" 2>/dev/null || true
  done
}

dot_paths_from_text() {
  grep -ohE '\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*' \
    | sed -E 's/^\.//; s/\.[0-9]+$//' || true
}

map_repo_placeholder() {
  sed -E 's/^repositories\.__project__\./repositories.<project>./; s/^repositories\.__project__$/repositories.<project>/'
}

normalise_repo_brackets() {
  sed -E \
    -e 's/\.repositories\[[^][]*\]/.repositories.__project__/g' \
    -e 's/\.repositories\.__project__[[:space:]]*\|[[:space:]]*\(?[[:space:]]*\./.repositories.__project__./g'
}

# generic_script_paths ROOT: every dotted path whose first segment is a root of the example policy,
# after rewriting .repositories[$p].x (and .repositories[.repository].x) to repositories.<project>.x.
generic_script_paths() { # ROOT
  all_script_lines "$1" \
    | normalise_repo_brackets \
    | dot_paths_from_text \
    | sed -E 's/^merge\.approval\.commandByForge\..+$/merge.approval.commandByForge.<forge>/' \
    | awk -F. 'NR == FNR { roots[$1] = 1; next } { if ($1 in roots) print }' "$T/roots" - \
    | map_repo_placeholder \
    | LC_ALL=C sort -u || true
}

helper_args() { # ROOT HELPER_NAME
  local name=$2
  all_script_lines "$1" \
    | grep -hoE "(^|[^A-Za-z0-9_])${name}[[:space:]]+'[^']*'" \
    | sed -E "s/^.*${name}[[:space:]]+'//; s/'\$//" || true
  all_script_lines "$1" \
    | grep -hoE "(^|[^A-Za-z0-9_])${name}[[:space:]]+\"[^\"]*\"" \
    | sed -E "s/^.*${name}[[:space:]]+\"//; s/\"\$//" || true
}

# policy '...' helper (bin/lib.sh): its argument is a jq filter rooted at the policy file.
policy_helper_paths() { # ROOT
  {
    helper_args "$1" policy \
      | sed -E 's/"[^"]*"//g' \
      | normalise_repo_brackets \
      | dot_paths_from_text \
      | map_repo_placeholder
  } | LC_ALL=C sort -u || true
}

# repo_value '...' (bin/projects.sh) and field '...' (setup/doctor.sh): their argument is a jq
# filter rooted at one repository object; $policy.x inside it still reads the global policy.
repo_helper_paths() { # ROOT
  local raw="$T/repo-helper-args.tmp" clean="$T/repo-helper-clean.tmp"
  {
    helper_args "$1" repo_value
    helper_args "$1" field
  } > "$raw"
  sed -E 's/"[^"]*"//g' "$raw" > "$clean"
  {
    grep -ohE '\$(policy|pol)\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*' "$clean" 2>/dev/null \
      | sed -E 's/^\$(policy|pol)\.//'
    sed -E 's/\$(policy|pol)\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*//g' "$clean" \
      | normalise_repo_brackets \
      | dot_paths_from_text \
      | sed -E 's/^/repositories.<project>./'
  } | LC_ALL=C sort -u || true
}

# Direct $policy.x and $pol.x references in jq filters, including new top-level sections.
policy_var_paths() { # ROOT
  all_script_lines "$1" \
    | grep -ohE '\$(policy|pol)\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*' \
    | sed -E 's/^\$(policy|pol)\.//' \
    | LC_ALL=C sort -u || true
}

# jq filters whose input is the policy ($POL, $P, $POLICY, $POLICY_FILE, intake-policy.json or
# --argjson policy): take the leading path so a new top-level section read that way is caught.
jq_policy_paths() { # ROOT
  local root=$1 f
  for f in "$root"/bin/*.sh "$root"/prechecks/*.sh "$root"/setup/*.sh "$root"/automations/*.sh; do
    [ -f "$f" ] || continue
    grep -hvE '^[[:space:]]*#' "$f" 2>/dev/null | awk '
      { src = src $0 "\n" }
      END {
        n = length(src); i = 1; cmd = ""; last = ""
        while (i <= n) {
          c = substr(src, i, 1)
          if (c == "#" && (last == "" || last ~ /[ \t\n;|&(]/)) {
            j = index(substr(src, i), "\n")
            if (j == 0) { i = n + 1 } else { i = i + j - 1 }
            last = "\n"; cmd = ""
            continue
          }
          if (c == "\\" && substr(src, i + 1, 1) == "\n") {
            cmd = cmd " "; i += 2; last = " "
            continue
          }
          if (c == "\n" || c == ";" || c == "|") {
            cmd = ""; last = c; i++
            continue
          }
          if (c == "\047" || c == "\"") {
            q = c; pre = cmd; tok = ""; i++
            while (i <= n) {
              d = substr(src, i, 1)
              if (q == "\"" && d == "\\") {
                tok = tok d substr(src, i + 1, 1); i += 2; continue
              }
              if (d == q) { i++; break }
              tok = tok d; i++
            }
            rest = substr(src, i)
            p = index(rest, "\n"); s = index(rest, ";")
            if (p == 0) p = length(rest) + 1
            if (s == 0) s = length(rest) + 1
            if (s < p) p = s
            suf = substr(rest, 1, p - 1)
            if (pre ~ /(^|[^A-Za-z0-9_])jq[[:space:]]/ && (suf ~ /"\$(POL|P|POLICY|POLICY_FILE)"/ || suf ~ /intake-policy\.json/ || pre ~ /--argjson[[:space:]]+policy/ || pre ~ /--slurpfile[[:space:]]+policy/)) {
              s2 = tok
              while (substr(s2, 1, 1) ~ /[ \t\n(]/) s2 = substr(s2, 2)
              if (s2 ~ /^\.[A-Za-z_]/ && match(s2, /^\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*/)) {
                print substr(s2, RSTART + 1, RLENGTH - 1)
              }
            }
            cmd = ""; last = q
            continue
          }
          cmd = cmd c; last = c; i++
        }
      }
    ' || true
  done | LC_ALL=C sort -u || true
}

# $lin.x and $repo.x inside a quoted jq filter, where that filter bound the alias to
# $policy.linear or $policy.repositories[$p] on an earlier line of the same filter.
alias_var_paths() { # ROOT
  local root=$1 f
  for f in "$root"/bin/*.sh "$root"/prechecks/*.sh "$root"/setup/*.sh "$root"/automations/*.sh; do
    [ -f "$f" ] || continue
    awk '
      function process_segment(seg,   lines, n, i, line, tmp, off, m, abs, pre, alias, base, rest, p) {
        n = split(seg, lines, "\n")
        split("", baseof)
        for (i = 1; i <= n; i++) {
          line = lines[i]
          tmp = line
          off = 0
          while (match(tmp, /as[ \t]+\$[A-Za-z_][A-Za-z0-9_]*/)) {
            m = substr(tmp, RSTART, RLENGTH)
            abs = off + RSTART
            pre = substr(line, 1, abs - 1)
            alias = m
            sub(/^as[ \t]+\$/, "", alias)
            base = ""
            if (pre ~ /(^|[^A-Za-z0-9_])\.linear([^A-Za-z0-9_]|$)/ || pre ~ /\$policy\.linear([^A-Za-z0-9_]|$)/) {
              base = "linear"
            } else if (pre ~ /(^|[^A-Za-z0-9_])repositories\[[^]]*\]/) {
              base = "repositories.<project>"
            }
            if (base != "") baseof[alias] = base
            off += RSTART + RLENGTH - 1
            tmp = substr(tmp, RSTART + RLENGTH)
          }
          for (alias in baseof) {
            rest = line
            while (match(rest, "\\$" alias "\\.[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z_][A-Za-z0-9_]*)*")) {
              p = substr(rest, RSTART, RLENGTH)
              sub(/^\$[A-Za-z_][A-Za-z0-9_]*\./, "", p)
              print baseof[alias] "." p
              rest = substr(rest, RSTART + RLENGTH)
            }
          }
        }
      }
      { src = src $0 "\n" }
      END {
        n = length(src); i = 1; last = ""
        while (i <= n) {
          c = substr(src, i, 1)
          if (c == "#" && (last == "" || last ~ /[ \t\n;|&(]/)) {
            j = index(substr(src, i), "\n")
            if (j == 0) { i = n + 1 } else { i = i + j - 1 }
            last = "\n"
            continue
          }
          if (c == "\047" || c == "\"") {
            q = c; tok = ""; i++
            while (i <= n) {
              d = substr(src, i, 1)
              if (q == "\"" && d == "\\") {
                tok = tok d substr(src, i + 1, 1); i += 2; continue
              }
              if (d == q) { i++; break }
              tok = tok d; i++
            }
            process_segment(tok)
            last = q
            continue
          }
          if (c == "\\" && substr(src, i + 1, 1) == "\n") { i += 2; last = " "; continue }
          last = c; i++
        }
      }
    ' "$f"
  done | LC_ALL=C sort -u || true
}

# prefix="... .repositories[$project] | " is prepended to "$prefix"'...' jq filters in
# setup/validate-policy.sh; their relative reads are per-repository keys.
prefix_var_paths() { # ROOT
  local root=$1 f
  for f in "$root"/bin/*.sh "$root"/prechecks/*.sh "$root"/setup/*.sh "$root"/automations/*.sh; do
    [ -f "$f" ] || continue
    grep -qE 'prefix="[^"]*\.repositories\[[^]]+\]' "$f" 2>/dev/null || continue
    awk '
      BEGIN { marker = "\"$prefix\"" }
      {
        if ($0 ~ /^[ \t]*#/) next
        pos = index($0, marker)
        if (pos == 0) next
        rest = substr($0, pos + length(marker))
        while ((q1 = index(rest, "\047")) > 0) {
          rest = substr(rest, q1 + 1)
          q2 = index(rest, "\047")
          if (q2 == 0) break
          expr = substr(rest, 1, q2 - 1)
          rest = substr(rest, q2 + 1)
          gsub(/\$(root|policy|pol|top)\.[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*/, "", expr)
          print expr
        }
      }
    ' "$f"
  done | dot_paths_from_text | sed -E 's/^/repositories.<project>./' | LC_ALL=C sort -u || true
}

raw_script_paths() { # [ROOT]
  local root=${1:-$D}
  {
    generic_script_paths "$root"
    policy_helper_paths "$root"
    repo_helper_paths "$root"
    policy_var_paths "$root"
    jq_policy_paths "$root"
    alias_var_paths "$root"
    prefix_var_paths "$root"
  } | LC_ALL=C sort -u || true
}

script_read_paths() { # [ROOT]
  local root=${1:-$D} raw="$T/script-raw" union="$T/script-union" ign="$T/script-ignore"
  raw_script_paths "$root" > "$raw"
  {
    policy_key_paths "$D/policy/intake-policy.example.json"
    optional_setting_paths
    cat "$raw"
  } | LC_ALL=C sort -u > "$union"
  ignored_script_paths | grep -vE '^[[:space:]]*#' | grep -vE '^[[:space:]]*$' > "$ign" || true
  awk -v ignfile="$ign" '
    BEGIN {
      while ((getline line < ignfile) > 0) {
        if (line != "") ign[line] = 1
      }
    }
    NR == FNR { all[$1] = 1; next }
    {
      p = $1
      if (p in ign) next
      skip = 0
      for (q in all) {
        if (q != p && index(q, p ".") == 1) { skip = 1; break }
      }
      if (!skip) print p
    }
  ' "$union" "$raw"
}

required_key_paths() {
  {
    policy_key_paths "$D/policy/intake-policy.example.json"
    script_read_paths
    optional_setting_paths
  } | LC_ALL=C sort -u
}

unread_keys() {
  cat <<'EOF'
mode
linear.requiredLabels
linear.assigneeNote
linear.minPriority
linear.order
limits.hours
reconciliation.intakeEveryMinutes
reconciliation.healthEveryMinutes
prComments.signature
prComments.noEmDashes
merge.humanApprovalRequired
watch.note
stageRouting.codeReviewer
ideas.output
modelNotes.architect
scoring.note
promptCache.note
EOF
}

policy_sections() {
  cat <<'EOF'
Top level
dashboard
stages
overlap
linear
repositories
limits
heldAnswers
reconciliation
models
promptCache
prComments
merge
watch
stageRouting
ideas
modelNotes
scoring
Override order
EOF
}

override_expectations() {
  cat <<'EOF'
prScreenshots|repositories.<project>.prScreenshots|-
merge.mode|repositories.<project>.mergeMode|-
merge.allowBotMerge|repositories.<project>.allowBotMerge|-
merge.requiredCheckCount|repositories.<project>.requiredCheckCount|-
merge.reviewWait|repositories.<project>.reviewWait|-
stages.skip|repositories.<project>.stages.skip|-
overlap.enabled|repositories.<project>.overlap.enabled|-
merge.approval.command|repositories.<project>.approval.command|merge.approval.commandByForge.<forge>
linear.teams[0]|repositories.<project>.team|-
EOF
}

# Rows where the example value and the absent-key fallback differ, or where a script has no
# fallback at all, must name both sides in their Default cell (lowercase tokens to find).
default_expectations() {
  cat <<'EOF'
merge.mode|onapproval|auto
limits.maxConcurrentImplementations|3|5
linear.excludedTitlePrefixes|[]|throwaway
repositories.<project>.allowBotMerge|false|merge.allowbotmerge
repositories.<project>.baseBranch|main|no script fallback
forbiddenProviders|[]|providers or harnesses
linear.workspace|empty|linear-workspace-slug
linear.excludedProjects|[]|project the factory must never touch
repositories.<project>.path|no script fallback|repo-checkout
repositories.<project>.github|no script fallback|github-owner
repositories.<project>.slug|derived|project-slug
repositories.<project>.team|linear.teams[0]|<team>
repositories.<project>.checksRe|empty|<checks_re>
repositories.<project>.requiredCheckCount|merge.requiredcheckcount|2
repositories.<project>.stages.skip|stages.skip|[]
repositories.<project>.mergeMode|merge.mode|auto
repositories.<project>.prScreenshots|prscreenshots|off
repositories.<project>.reviewWait|merge.reviewwait|unset
repositories.<project>.overlap.enabled|overlap.enabled|true
repositories.<project>.approval.command|commandbyforge|forge default
scoring.families.<family>|built-in|placeholder map
scoring.judgeFor.<family>|built-in|placeholder map
EOF
}

rows() { # FILE  key<TAB>type<TAB>default<TAB>what<TAB>read<TAB>validated
  awk '
    /^## / { next }
    /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n != 6) next
      for (i = 1; i <= 6; i++) {
        gsub(/^[[:space:]]+/, "", c[i])
        gsub(/[[:space:]]+$/, "", c[i])
      }
      key=c[1]
      gsub(/`/, "", key)
      gsub(/^[[:space:]]+/, "", key)
      gsub(/[[:space:]]+$/, "", key)
      if (key == "") next
      if (key == "Key") next
      if (key ~ /^:?-+:?$/) next
      printf "%s\t%s\t%s\t%s\t%s\t%s\n", key, c[2], c[3], c[4], c[5], c[6]
    }
  ' "$1"
}

override_rows() { # FILE  key<TAB>order
  awk '
    /^## Override order$/ { inside=1; next }
    inside && /^## / { exit }
    inside && /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n != 2) next
      for (i = 1; i <= 2; i++) {
        gsub(/^[[:space:]]+/, "", c[i])
        gsub(/[[:space:]]+$/, "", c[i])
      }
      key=c[1]
      gsub(/`/, "", key)
      gsub(/^[[:space:]]+/, "", key)
      gsub(/[[:space:]]+$/, "", key)
      if (key == "") next
      if (key == "Key") next
      if (key ~ /^:?-+:?$/) next
      printf "%s\t%s\n", key, c[2]
    }
  ' "$1"
}

structure_problems() { # PAGE
  local page=$1 sec hcount want
  [ -f "$page" ] || { echo "missing $page"; return 0; }
  while IFS= read -r sec; do
    [ -n "$sec" ] || continue
    grep -qx -- "## $sec" "$page" || echo "missing ## $sec"
  done < <(policy_sections)
  awk '
    /^## / { insec = ($0 != "## Override order"); next }
    insec && /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n != 6) print "table row without six columns: " $0
    }
  ' "$page"
  hcount=$(grep -Fxc -- '| Key | Type | Default | What it does | Read by | Validated |' "$page" || true)
  want=18
  [ "$hcount" = "$want" ] || echo "expected $want six-column policy table headers, found $hcount"
  return 0
}

required_row_problems() { # PAGE REQUIRED_FILE
  local page=$1 req=$2 rowsfile="$T/rows.tmp" path count
  rows "$page" > "$rowsfile"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    count=$(awk -F'\t' -v k="$path" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
    if [ "$count" != 1 ]; then
      printf '%s: %s rows\n' "$path" "$count"
      continue
    fi
    awk -F'\t' -v k="$path" '
      $1 == k {
        for (i = 2; i <= 5; i++) if ($i == "") print k ": empty column " i
      }
    ' "$rowsfile"
  done < "$req"
  return 0
}

unknown_row_problems() { # PAGE REQUIRED_FILE
  local page=$1 req=$2 rowsfile="$T/rows.tmp"
  rows "$page" > "$rowsfile"
  awk -F'\t' 'NR == FNR { req[$1] = 1; next } !($1 in req) { print $1 ": not in required key paths" }' "$req" "$rowsfile"
  return 0
}

validated_problems() { # PAGE
  local page=$1 rowsfile="$T/rows.tmp" key val
  rows "$page" > "$rowsfile"
  awk -F'\t' '$6 != "yes" && $6 != "yes (warn)" && $6 != "no" { print $1 ": bad Validated value: " $6 }' "$rowsfile"
  for key in version enabled merge.mode merge.method linear.onlyIssues stages.skip; do
    val=$(awk -F'\t' -v k="$key" '$1 == k { print $6; exit }' "$rowsfile")
    [ "$val" = "yes" ] || printf '%s: Validated is %s, expected yes\n' "$key" "$val"
  done
  for key in limits.hours prComments.signature reconciliation.intakeEveryMinutes; do
    val=$(awk -F'\t' -v k="$key" '$1 == k { print $6; exit }' "$rowsfile")
    [ "$val" = "no" ] || printf '%s: Validated is %s, expected no\n' "$key" "$val"
  done
  return 0
}

default_cell_problems() { # PAGE KEY EXPECTED
  local page=$1 key=$2 want=$3 rowsfile="$T/rows.tmp" count def norm
  rows "$page" > "$rowsfile"
  count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$key" "$count"
    return 0
  fi
  def=$(awk -F'\t' -v k="$key" '$1 == k { print $3; exit }' "$rowsfile")
  norm=$(printf '%s' "$def" | sed -E 's/`//g' | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  if [ "$norm" != "$want" ]; then
    printf '%s: default is %s, expected %s\n' "$key" "$def" "$want"
  fi
  return 0
}

default_pattern_problems() { # PAGE
  local page=$1 rowsfile="$T/default-rows.tmp" key t1 t2 t3 token count def norm
  rows "$page" > "$rowsfile"
  while IFS='|' read -r key t1 t2 t3; do
    [ -n "$key" ] || continue
    count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
    if [ "$count" != 1 ]; then
      printf '%s: %s rows\n' "$key" "$count"
      continue
    fi
    def=$(awk -F'\t' -v k="$key" '$1 == k { print $3; exit }' "$rowsfile")
    norm=$(printf '%s' "$def" | tr '[:upper:]' '[:lower:]')
    for token in "$t1" "$t2" "$t3"; do
      [ -n "$token" ] || continue
      if ! printf '%s' "$norm" | grep -Fq -- "$token"; then
        printf '%s: Default does not name %s: %s\n' "$key" "$token" "$def"
      fi
    done
  done < <(default_expectations)
  return 0
}

unread_cell_problems() { # PAGE KEY
  local page=$1 key=$2 rowsfile="$T/rows.tmp" count what readby
  rows "$page" > "$rowsfile"
  count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
  if [ "$count" != 1 ]; then
    printf '%s: %s rows\n' "$key" "$count"
    return 0
  fi
  what=$(awk -F'\t' -v k="$key" '$1 == k { print $4; exit }' "$rowsfile")
  if ! printf '%s' "$what" | grep -Fq -- 'No script reads this.'; then
    printf '%s: What it does is missing No script reads this.\n' "$key"
  fi
  readby=$(awk -F'\t' -v k="$key" '$1 == k { print $5; exit }' "$rowsfile")
  if ! printf '%s' "$readby" | grep -Fq -- 'No script reads this.'; then
    printf '%s: Read by is missing No script reads this.\n' "$key"
  fi
  return 0
}

reader_sample_problems() { # PAGE ROOT
  local page=$1 root=$2 rowsfile="$T/rows.tmp" key script count readby
  rows "$page" > "$rowsfile"
  while IFS=: read -r key script; do
    [ -n "$key" ] || continue
    count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
    if [ "$count" != 1 ]; then
      printf '%s: %s rows\n' "$key" "$count"
      continue
    fi
    readby=$(awk -F'\t' -v k="$key" '$1 == k { print $5; exit }' "$rowsfile")
    if ! printf '%s' "$readby" | grep -Fq -- "$script"; then
      printf '%s: Read by does not name %s\n' "$key" "$script"
      continue
    fi
    if [ ! -f "$root/$script" ]; then
      printf '%s: missing reader script %s\n' "$key" "$script"
      continue
    fi
    if ! grep -Fq -- "$key" "$root/$script"; then
      printf '%s: %s does not contain %s\n' "$key" "$script" "$key"
    fi
  done <<'EOF'
limits.maxReviewRounds:bin/findings.sh
stages.docsOnlyLabel:bin/lib.sh
merge.queue.maxPassOvers:bin/merge-queue.sh
ideas.maxPerSweep:bin/idea-list.sh
EOF
  return 0
}

override_problems() { # PAGE
  local page=$1 oRows="$T/override-rows.tmp" key repo extra count order
  override_rows "$page" > "$oRows"
  while IFS='|' read -r key repo extra; do
    [ -n "$key" ] || continue
    count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$oRows")
    if [ "$count" != 1 ]; then
      printf '%s: %s Override order rows\n' "$key" "$count"
      continue
    fi
    order=$(awk -F'\t' -v k="$key" '$1 == k { print $2; exit }' "$oRows")
    if [ -z "$(printf '%s' "$order" | tr -d '[:space:]')" ]; then
      printf '%s: empty Order cell\n' "$key"
      continue
    fi
    if ! printf '%s' "$order" | grep -Fq -- "$key"; then
      printf '%s: Order does not name the global key %s\n' "$key" "$key"
    fi
    if ! printf '%s' "$order" | grep -Fq -- "repositories.<project>."; then
      printf '%s: Order does not name the per-repository key\n' "$key"
    fi
    if ! printf '%s' "$order" | grep -Fq -- "$repo"; then
      printf '%s: Order does not name %s\n' "$key" "$repo"
    fi
    if [ "$extra" != "-" ] && ! printf '%s' "$order" | grep -Fq -- "$extra"; then
      printf '%s: Order does not name %s\n' "$key" "$extra"
    fi
  done < <(override_expectations)
  return 0
}

glossary_policy_keys() { # GLOSSARY
  awk '
    /^### Policy$/ { inside=1; next }
    inside && /^### / { exit }
    inside && /^\|/ {
      line=$0
      sub(/^\|/, "", line)
      sub(/\|[[:space:]]*$/, "", line)
      n=split(line, c, /\|/)
      if (n < 4) next
      key=c[1]
      gsub(/`/, "", key)
      gsub(/^[[:space:]]+/, "", key)
      gsub(/[[:space:]]+$/, "", key)
      if (key == "") next
      if (key == "Setting") next
      if (key ~ /^:?-+:?$/) next
      print key
    }
  ' "$1"
}

glossary_problems() { # PAGE GLOSSARY
  local page=$1 gl=$2 rowsfile="$T/rows.tmp" key count
  rows "$page" > "$rowsfile"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    count=$(awk -F'\t' -v k="$key" '$1 == k { n++ } END { print n + 0 }' "$rowsfile")
    [ "$count" -ge 1 ] || printf '%s: missing from policy reference\n' "$key"
  done < <(glossary_policy_keys "$gl")
  return 0
}

slugify() {
  tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 -]//g; s/^ +//; s/ +$//; s/ +/ /g; s/ /-/g'
}

slugs_of() { # FILE
  awk '/^#{1,6} / { line=$0; sub(/^#{1,6} /, "", line); print line }' "$1" | slugify
}

broken_links() { # PAGE
  local page=$1 base links link path anchor target
  base=$(cd "$(dirname "$page")" && pwd)
  links=$(grep -oE '\]\([^)]*\)' "$page" | sed -E 's/^\]\(//; s/\)$//' || true)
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
    if [ -n "$path" ]; then target="$base/$path"; else target="$page"; fi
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
  return 0
}

dash_problems() { # FILE
  LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$1" || true
}

docs_link_problems() { # ROOT
  local root=$1 expected
  expected='| `policy/intake-policy.example.json` | The policy: scope, labels, limits, models, merge rules. Installed as `intake-policy.json`. Every key is explained in [docs/POLICY.md](docs/POLICY.md) |'
  if [ ! -f "$root/README.md" ]; then
    echo "missing README.md"
  else
    grep -Fq -- '(docs/POLICY.md)' "$root/README.md" || echo "README.md does not link to docs/POLICY.md"
    grep -Fqx -- "$expected" "$root/README.md" || echo "README.md does not carry the policy/intake-policy.example.json Layout row wording"
  fi
  if [ ! -f "$root/docs/GUIDE.md" ] || ! grep -Fq -- '(POLICY.md)' "$root/docs/GUIDE.md"; then
    echo "docs/GUIDE.md does not link to POLICY.md"
  fi
  if [ ! -f "$root/docs/INIT.md" ] || ! grep -Fq -- '(POLICY.md)' "$root/docs/INIT.md"; then
    echo "docs/INIT.md does not link to POLICY.md"
  fi
  return 0
}

fixture_section_for_key() {
  case "$1" in
    version|enabled|mode|prScreenshots|approvedByUser|forbiddenProviders) echo "Top level" ;;
    stages.*) echo "stages" ;;
    overlap.*) echo "overlap" ;;
    linear.*) echo "linear" ;;
    repositories.*) echo "repositories" ;;
    limits.*) echo "limits" ;;
    heldAnswers.*) echo "heldAnswers" ;;
    reconciliation.*) echo "reconciliation" ;;
    models.*) echo "models" ;;
    promptCache.*) echo "promptCache" ;;
    prComments.*) echo "prComments" ;;
    merge.*) echo "merge" ;;
    watch.*) echo "watch" ;;
    stageRouting.*) echo "stageRouting" ;;
    ideas.*) echo "ideas" ;;
    modelNotes.*) echo "modelNotes" ;;
    scoring.*) echo "scoring" ;;
    *) echo "Top level" ;;
  esac
}

fixture_reader_for_key() {
  case "$1" in
    limits.maxReviewRounds) echo "bin/findings.sh" ;;
    stages.docsOnlyLabel) echo "bin/lib.sh" ;;
    merge.queue.maxPassOvers) echo "bin/merge-queue.sh" ;;
    ideas.maxPerSweep) echo "bin/idea-list.sh" ;;
    *) echo "bin/lib.sh" ;;
  esac
}

fixture_validated_for_key() {
  case "$1" in
    version|enabled|merge.mode|merge.method|linear.onlyIssues|stages.skip) echo "yes" ;;
    *) echo "no" ;;
  esac
}

fixture_default_for_key() {
  case "$1" in
    enabled|merge.allowBotMerge) echo "false" ;;
    *) echo "x" ;;
  esac
}

fixture_row() { # KEY
  local key=$1 what readby validated def
  what="Fixture description."
  readby=$(fixture_reader_for_key "$key")
  if unread_keys | grep -Fqx -- "$key"; then
    what="Fixture description. No script reads this."
    readby="No script reads this."
  fi
  validated=$(fixture_validated_for_key "$key")
  def=$(fixture_default_for_key "$key")
  printf '| `%s` | string | %s | %s | %s | %s |\n' "$key" "$def" "$what" "$readby" "$validated"
}

make_fixture_policy() { # PAGE REQUIRED_FILE
  local page=$1 req=$2 sec p repo extra
  mkdir -p "$(dirname "$page")"
  {
    echo "# Policy reference"
    echo
    echo "Fixture reference. See [the glossary](GLOSSARY.md)."
    echo
    while IFS= read -r sec; do
      [ -n "$sec" ] || continue
      [ "$sec" = "Override order" ] && continue
      echo "## $sec"
      echo
      echo '| Key | Type | Default | What it does | Read by | Validated |'
      echo '| --- | --- | --- | --- | --- | --- |'
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ "$(fixture_section_for_key "$p")" = "$sec" ] || continue
        fixture_row "$p"
      done < "$req"
      echo
    done < <(policy_sections)
    echo "## Override order"
    echo
    echo '| Key | Order |'
    echo '| --- | --- |'
    while IFS='|' read -r p repo extra; do
      [ -n "$p" ] || continue
      if [ "$extra" != "-" ]; then
        printf '| `%s` | `%s` then `%s` then `%s` |\n' "$p" "$p" "$extra" "$repo"
      else
        printf '| `%s` | `%s` then `%s` |\n' "$p" "$p" "$repo"
      fi
    done < <(override_expectations)
  } > "$page"
}

make_fixture_glossary() { # FILE REQUIRED_FILE
  local file=$1 req=$2 p
  {
    echo "# Fixture glossary"
    echo
    echo "## Settings"
    echo
    echo "### Policy"
    echo
    echo '| Setting | What it does | Default | Where to change it |'
    echo '| --- | --- | --- | --- |'
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      printf '| `%s` | Fixture setting. | x | ~/.orca/software-factory/intake-policy.json |\n' "$p"
    done < "$req"
  } > "$file"
}

fixture_docs() { # ROOT REQUIRED_FILE
  local root=$1 req=$2
  mkdir -p "$root/docs"
  make_fixture_policy "$root/docs/POLICY.md" "$req"
  make_fixture_glossary "$root/docs/GLOSSARY.md" "$req"
  cat > "$root/README.md" <<'EOF'
# Fixture

A fixture README for the policy reference suite.

## Layout

| Path | What it is |
| --- | --- |
| `docs/POLICY.md` | Fixture policy reference |
| `policy/intake-policy.example.json` | The policy: scope, labels, limits, models, merge rules. Installed as `intake-policy.json`. Every key is explained in [docs/POLICY.md](docs/POLICY.md) |
EOF
  cat > "$root/docs/GUIDE.md" <<'EOF'
# Fixture guide

## Policy reference

See [POLICY.md](POLICY.md).
EOF
  cat > "$root/docs/INIT.md" <<'EOF'
# Fixture init

## 3. Fill in the policy

See [POLICY.md](POLICY.md) for the full key-by-key reference.
EOF
}

fixture_check_problems() { # ROOT PAGE REQUIRED_FILE
  local root=$1 page=$2 req=$3 key
  {
    structure_problems "$page"
    required_row_problems "$page" "$req"
    unknown_row_problems "$page" "$req"
    validated_problems "$page"
    default_cell_problems "$page" enabled false
    default_cell_problems "$page" merge.allowBotMerge false
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      unread_cell_problems "$page" "$key"
    done < <(unread_keys)
    reader_sample_problems "$page" "$D"
    override_problems "$page"
    glossary_problems "$page" "$root/docs/GLOSSARY.md"
    broken_links "$page"
    dash_problems "$page"
    docs_link_problems "$root"
  } 2>&1
}

clone_good() { # NAME
  local n=$1
  mkdir -p "$T/$n"
  cp -R "$T/good/." "$T/$n/"
}

set_cell() { # SRC KEY COL VALUE DEST
  awk -v k="$2" -v col="$3" -v val="$4" '
    BEGIN { FS="|"; OFS="|" }
    {
      key=$2
      gsub(/`/, "", key)
      gsub(/^[ \t]+/, "", key)
      gsub(/[ \t]+$/, "", key)
      if (key == k) { $(col + 1) = " " val " " }
      print
    }
  ' "$1" > "$5"
}

fixture_mutate_remove_key() { # FILE
  local file=$1
  awk '$0 !~ /^\| `limits\.maxReviewRounds` \|/' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_empty_reader() { # FILE
  local file=$1
  set_cell "$file" limits.maxReviewRounds 5 "" "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_unknown_key() { # FILE
  local file=$1
  awk '
    /^## Override order$/ {
      print "| `not.a.key` | string | x | Fixture unknown key. | bin/lib.sh | no |"
      print ""
    }
    { print }
  ' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_missing_override() { # FILE
  local file=$1
  awk '
    /^## Override order$/ { inover=1; print; next }
    inover && /^\| `merge\.mode` \|/ { next }
    { print }
  ' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_wrong_validated() { # FILE
  local file=$1
  set_cell "$file" version 6 "sometimes" "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_wrong_default() { # FILE
  local file=$1
  set_cell "$file" enabled 3 "true" "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_missing_unread() { # FILE
  local file=$1
  set_cell "$file" linear.requiredLabels 4 "Fixture description." "$file.tmp"
  mv "$file.tmp" "$file"
}

fixture_mutate_em_dash() { # FILE
  local file=$1 emdash
  emdash=$(printf '\342\200\224')
  printf 'A line with an %s mark.\n' "$emdash" >> "$file"
}

fixture_mutate_missing_link() { # ROOT
  local root=$1
  awk '{ gsub(/\(docs\/POLICY\.md\)/, "(docs/MISSING.md)"); print }' "$root/README.md" > "$root/README.md.tmp"
  mv "$root/README.md.tmp" "$root/README.md"
}

drift_form_fixture() { # NAME SCRIPT EXPECTED [REL_PATH]
  local name=$1 body=$2 expected=$3 rel=${4:-bin/fake.sh}
  local root="$T/form-$name" req="$T/form-$name.req" got rep
  mkdir -p "$root/$(dirname "$rel")"
  printf '%s\n' "$body" > "$root/$rel"
  got=$(raw_script_paths "$root")
  if printf '%s\n' "$got" | grep -Fqx -- "$expected"; then
    echo "PASS  the drift gate extracts $expected from $name"; pass=$((pass+1))
  else
    echo "FAIL  the drift gate extracts $expected from $name"; fail=$((fail+1))
  fi
  printf '%s\n' "$expected" > "$req"
  rep=$(required_row_problems "$T/good/docs/POLICY.md" "$req")
  if printf '%s\n' "$rep" | grep -Fq -- "$expected: 0 rows"; then
    echo "PASS  a missing row for $expected from $name is reported"; pass=$((pass+1))
  else
    echo "FAIL  a missing row for $expected from $name is reported"; fail=$((fail+1))
  fi
}

echo "--- synthetic fixtures"
required_key_paths > "$T/required-paths"
fixture_docs "$T/good" "$T/required-paths"

out="$(fixture_check_problems "$T/good" "$T/good/docs/POLICY.md" "$T/required-paths")"
ok "the generated good fixture passes every check" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

drift_form_fixture repo_value "X=\$(repo_value '.brandNewKey')" "repositories.<project>.brandNewKey"
drift_form_fixture repo_bracket "jq -r '.repositories[\$p].otherNewKey' \"\$POL\"" "repositories.<project>.otherNewKey"
drift_form_fixture policy_new_section "v=\$(policy '.newSection.foo')" "newSection.foo"
drift_form_fixture limits_new_limit "jq -r '.limits.newLimit' \"\$POL\"" "limits.newLimit"
drift_form_fixture jq_new_section "jq -r '.newSection.bar' \"\$POL\"" "newSection.bar"
drift_form_fixture field_helper "field '.brandNewField'" "repositories.<project>.brandNewField"
drift_form_fixture policy_var_new_section "jq -r '\$policy.anotherSection.baz' \"\$POL\"" "anotherSection.baz"
drift_form_fixture repo_iteration "jq -r '.repositories[].brandNewIter' \"\$POL\"" "repositories.<project>.brandNewIter"
drift_form_fixture repo_iter_pipe "jq -r '[.repositories[]|(.brandNewPipe)]' \"\$POL\"" "repositories.<project>.brandNewPipe"
drift_form_fixture repo_bracket_pipe "jq -r '.repositories[\$p] | .brandNewBracket' \"\$POL\"" "repositories.<project>.brandNewBracket"
drift_form_fixture repo_alias "jq -r '(\$policy.repositories[\$p] // {}) as \$repo | \$repo.brandNewRepo' \"\$POL\"" "repositories.<project>.brandNewRepo"
drift_form_fixture linear_alias "jq -r '(\$policy.linear // {}) as \$lin | \$lin.brandNewLinear' \"\$POL\"" "linear.brandNewLinear"
prefix_body=$(cat <<'EOF'
prefix=". as \$root | .repositories[\$project] | "
chk FAIL "x" "$prefix"'.brandNewCheck | type=="string"'
EOF
)
drift_form_fixture validator_prefix "$prefix_body" "repositories.<project>.brandNewCheck" setup/validate-policy.sh

clone_good removed-key
fixture_mutate_remove_key "$T/removed-key/docs/POLICY.md"
out="$(fixture_check_problems "$T/removed-key" "$T/removed-key/docs/POLICY.md" "$T/required-paths")"
ok "a removed key row is reported" 'printf "%s\n" "$out" | grep -q "limits.maxReviewRounds: 0 rows"'

clone_good empty-reader
fixture_mutate_empty_reader "$T/empty-reader/docs/POLICY.md"
out="$(fixture_check_problems "$T/empty-reader" "$T/empty-reader/docs/POLICY.md" "$T/required-paths")"
ok "an empty Read by cell is reported" 'printf "%s\n" "$out" | grep -q "limits.maxReviewRounds: empty column 5"'

clone_good unknown-key
fixture_mutate_unknown_key "$T/unknown-key/docs/POLICY.md"
out="$(fixture_check_problems "$T/unknown-key" "$T/unknown-key/docs/POLICY.md" "$T/required-paths")"
ok "a row for an unknown key is reported" 'printf "%s\n" "$out" | grep -q "not.a.key: not in required key paths"'

clone_good missing-override
fixture_mutate_missing_override "$T/missing-override/docs/POLICY.md"
out="$(fixture_check_problems "$T/missing-override" "$T/missing-override/docs/POLICY.md" "$T/required-paths")"
ok "a missing Override order row is reported" 'printf "%s\n" "$out" | grep -q "merge.mode: 0 Override order rows"'

clone_good wrong-validated
fixture_mutate_wrong_validated "$T/wrong-validated/docs/POLICY.md"
out="$(fixture_check_problems "$T/wrong-validated" "$T/wrong-validated/docs/POLICY.md" "$T/required-paths")"
ok "a wrong Validated value is reported" 'printf "%s\n" "$out" | grep -q "version: bad Validated value: sometimes"'

clone_good wrong-default
fixture_mutate_wrong_default "$T/wrong-default/docs/POLICY.md"
out="$(fixture_check_problems "$T/wrong-default" "$T/wrong-default/docs/POLICY.md" "$T/required-paths")"
ok "a wrong enabled default is reported" 'printf "%s\n" "$out" | grep -q "enabled: default is true, expected false"'

clone_good missing-unread
fixture_mutate_missing_unread "$T/missing-unread/docs/POLICY.md"
out="$(fixture_check_problems "$T/missing-unread" "$T/missing-unread/docs/POLICY.md" "$T/required-paths")"
ok "a missing No script reads this. note is reported" 'printf "%s\n" "$out" | grep -q "linear.requiredLabels: What it does is missing No script reads this."'

clone_good em-dash
fixture_mutate_em_dash "$T/em-dash/docs/POLICY.md"
out="$(fixture_check_problems "$T/em-dash" "$T/em-dash/docs/POLICY.md" "$T/required-paths")"
ok "an em dash is reported" 'printf "%s\n" "$out" | grep -q "A line with an"'

clone_good missing-link
fixture_mutate_missing_link "$T/missing-link"
out="$(fixture_check_problems "$T/missing-link" "$T/missing-link/docs/POLICY.md" "$T/required-paths")"
ok "a missing policy link and README wording in a fixture README are reported" 'printf "%s\n" "$out" | grep -q "README.md does not link to docs/POLICY.md" && printf "%s\n" "$out" | grep -q "README.md does not carry the policy/intake-policy.example.json Layout row wording"'

echo "--- real policy reference"
P="$D/docs/POLICY.md"

out="$(structure_problems "$P")"
ok "docs/POLICY.md exists with every expected section heading and six-column policy tables" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(required_row_problems "$P" "$T/required-paths")"
ok "every required policy key has exactly one row with a non-empty type, default, meaning and reader list" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(unknown_row_problems "$P" "$T/required-paths")"
ok "every row key is in the required key paths" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(validated_problems "$P")"
ok "every row has a valid Validated value and the sample keys match the validator" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(default_cell_problems "$P" enabled false)"
ok "the enabled row shows false as the default" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(default_cell_problems "$P" merge.allowBotMerge false)"
ok "the merge.allowBotMerge row shows false as the default" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(default_pattern_problems "$P")"
ok "the Default cells name both the example value and the fallback where they differ, and say when there is no fallback" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

while IFS= read -r key; do
  [ -n "$key" ] || continue
  out="$(unread_cell_problems "$P" "$key")"
  ok "the $key row says no script reads it in What it does and Read by" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
done < <(unread_keys)

out="$(reader_sample_problems "$P" "$D")"
ok "the Read by cells name real readers that contain the policy keys" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(override_problems "$P")"
ok "Override order has one row per overridable key naming the global and per-repository keys" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(glossary_problems "$P" "$D/docs/GLOSSARY.md")"
ok "every policy key in docs/GLOSSARY.md has a row in docs/POLICY.md" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(broken_links "$P")"
ok "every relative link and heading anchor in docs/POLICY.md resolves" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(dash_problems "$P")"
ok "docs/POLICY.md contains no em dash or en dash" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

out="$(docs_link_problems "$D")"
ok "README.md, docs/GUIDE.md and docs/INIT.md link to the page and README carries the required row wording" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

ok "draftDuringQa is present in the example policy as false" "jq -e '.repositories[\"<Project Name>\"].draftDuringQa == false' '$D/policy/intake-policy.example.json' >/dev/null"
ok "docs/POLICY.md documents repositories.<project>.draftDuringQa" 'grep -Fq '\''| `repositories.<project>.draftDuringQa` | boolean | `false` |'\'' "$D/docs/POLICY.md"'
"$D/bin/validate-policy.sh" --offline "$D/policy/intake-policy.example.json" > "$T/val-draft-ok" 2>&1 || true
ok "validate-policy checks draftDuringQa on the example policy" "grep -q 'PASS  .*: optional draftDuringQa is true or false' '$T/val-draft-ok'"
jq '.repositories["<Project Name>"].draftDuringQa="yes"' "$D/policy/intake-policy.example.json" > "$T/bad-draft-policy.json"
rc=0; "$D/bin/validate-policy.sh" --offline "$T/bad-draft-policy.json" > "$T/val-draft-bad" 2>&1 || rc=$?
ok "validate-policy rejects a non-boolean draftDuringQa value" "[ $rc = 1 ] && grep -q 'FAIL  .*optional draftDuringQa is true or false' '$T/val-draft-bad'"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
