#!/bin/bash
# tests/roles-diagram-suite.sh
# Checks the roles diagram source, build script and generated SVGs, the README image and text
# description, the GUIDE mention, and the plain-text rules. Pure bash, awk, sed and grep.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-roles-diagram.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

SVGS="docs/assets/roles.light.svg docs/assets/roles.dark.svg docs/assets/roles.still.svg"

svg_text() { # FILE   strip tags, replace each line break with a space, collapse whitespace
  sed -E 's/<[^>]*>/ /g' "$1" | tr '\n\t\r' '   ' | tr -s ' ' | sed -E 's/^ //; s/ $//'
}

required_names() {
  printf '%s\n' \
    'Main path' \
    'Other bots and workers' \
    'Factory Lead bot' \
    'starts each stage with the run script' \
    'gets every result' \
    'Architect bot' \
    'answers design questions for the Factory Lead bot' \
    'Code Reviewer bot' \
    'triage worker' \
    'architect worker' \
    'spec validator worker' \
    'developer worker' \
    'QA validator worker' \
    'code reviewer worker' \
    'PR maintenance worker' \
    'Lightweight Triage bot' \
    'Spec Validator bot' \
    'Developer bot' \
    'QA Validator bot' \
    'PR Maintenance bot' \
    'Complex Escalation bot' \
    'Installer bot' \
    'Idea design worker' \
    'Idea criteria worker' \
    'Linear' \
    'intake sweep script' \
    'claim script' \
    'overlap gate script' \
    'checks that no other work touches the same files' \
    'run script' \
    'Bot review off (default)' \
    'code reviewer worker reviews first' \
    'pull request opens after it approves' \
    'Bot review on' \
    'pull request opens first' \
    'review-stage script asks Code Reviewer bot' \
    'has not answered within 10 minutes (default)' \
    'code reviewer worker reviews' \
    'PR maintenance worker' \
    'only when a fix is needed' \
    'GitHub' \
    'pull requests' \
    'app reviewers' \
    'Owner' \
    'merge-approved' \
    'approvals script' \
    'merge script' \
    'finish script' \
    'idea sweep script' \
    'health sweep script' \
    'watchdog script' \
    'recover script' \
    'one extra try after a stage fails twice'
}

file_problems() { # FILE   exists, non-empty, starts with <svg and ends with </svg>
  local f=$1 tailbytes
  if [ ! -s "$f" ]; then echo "$f is missing or empty"; return 0; fi
  if [ "$(head -c 4 "$f")" != '<svg' ]; then echo "$f does not start with <svg"; fi
  tailbytes=$(tr -d '\n' < "$f" | tail -c 6)
  if [ "$tailbytes" != '</svg>' ]; then echo "$f does not end with </svg>"; fi
}

number_problems() { # FILE   viewBox width and height, minimum font size and narrow-column readability
  local f=$1 vb width height fonts min
  vb=$(sed -n 's/.*viewBox="\([^"]*\)".*/\1/p' "$f" | head -n 1)
  if [ -z "$vb" ]; then echo "$f has no viewBox"; return 0; fi
  width=$(printf '%s\n' "$vb" | awk '{ print $3 }')
  height=$(printf '%s\n' "$vb" | awk '{ print $4 }')
  fonts=$(grep -o 'font-size="[0-9.]*"' "$f" | sed -E 's/.*="([0-9.]+)"/\1/')
  if [ -z "$fonts" ]; then echo "$f has no font size"; return 0; fi
  min=$(printf '%s\n' "$fonts" | sort -n | head -n 1)
  awk -v f="$f" -v w="$width" -v h="$height" -v min="$min" 'BEGIN {
    if (w + 0 <= 0) { print f ": bad viewBox width"; exit 0 }
    if (w + 0 > 412) printf "%s: viewBox width %s is over 412\n", f, w
    if (h + 0 > 1950) printf "%s: viewBox height %s is over 1950\n", f, h
    if (min + 0 < 14) printf "%s: minimum font size %s is under 14\n", f, min
    px = min * 324 / w
    if (px < 11) printf "%s: smallest text is %.2f px at 324 px wide\n", f, px
  }'
}

safety_problems() { # FILE   no script, external load, or external image
  if grep -qE '<script|xlink:href|@import|href="https?://|url\(https?://|<image[^>]*(href|xlink)' "$1"; then
    echo "$1 has a script or an external load"
  fi
}

ellipsis_problems() { # FILE
  LC_ALL=C grep -n $'\xe2\x80\xa6' "$1" || true
}

box_line_problems() { # FILE   every node label renders in at most four lines, except the two review-way boxes
  sed 's/></>\n</g' "$1" | awk -v f="$1" '
    function check() {
      if (id != "" && has) {
        n = spans > 0 ? spans : 1
        limit = ((id == "revA" || id == "revB") ? 20 : 4)
        if (n > limit) printf "%s: box %s has %d rendered lines (limit %d)\n", f, id, n, limit
      }
    }
    /<g data-node-id="/ {
      check()
      id = $0
      sub(/^.*data-node-id="/, "", id)
      sub(/".*$/, "", id)
      has = 0; spans = 0
      next
    }
    /<text / { has = 1 }
    /<tspan/ { spans++ }
    END { check() }
  '
}

group_title_problems() { # FILE   estimate title width against each framed box
  # The renderer clips or overflows a frame title wider than its box. Estimate
  # 9 px per character at font 14, deliberately above the Inter average, and
  # require 16 px of padding on each side.
  sed 's/></>\n</g' "$1" | awk -v f="$1" '
    /<g data-node-id="/ {
      is_frame = 0; width = 0
    }
    /<rect / && /rx="12"/ {
      if (match($0, /width="[0-9.]+"/)) {
        width = substr($0, RSTART + 7, RLENGTH - 8) + 0
        is_frame = 1
      }
    }
    is_frame && /<text / && /font-weight="700"/ {
      title = $0
      sub(/^.*font-weight="700">/, "", title)
      sub(/<\/text>.*$/, "", title)
      estimated = length(title) * 9
      available = width - 32
      if (estimated > available) {
        printf "%s: group title \"%s\" needs about %d px, the box has %d px inside (width %d)\n", f, title, estimated, available, width
      }
      is_frame = 0
    }
  '
}

source_edge_problems() { # FILE   read the visible directed edges of the main path in source order
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" '
    /^[ \t]*group "Main path"/ { inmain = 1; next }
    inmain && /^[ \t]*}/ { inmain = 0; next }
    inmain && /->/ {
      line = $0
      inv = (line ~ /\[invisible\]/)
      sub(/\[.*$/, "", line)
      n = split(line, p, "->")
      if (n != 2) next
      src = p[1]; dst = p[2]
      gsub(/^[ \t]+|[ \t]+$/, "", src)
      gsub(/^[ \t]+|[ \t]+$/, "", dst)
      if (inv) next
      edges[src SUBSEP dst] = 1
      total++
    }
    END {
      # linear -> fl -> s1 -> ov -> s2, then the fork/join of the two review ways
      # (s2 feeds revA and revB, both lead to s4), then s4 -> gh -> ap, plus the
      # back edge s4 -> fl. revA and revB have no edge to each other.
      n = split("linear fl s1 ov s2", chain, " ")
      needed = 0
      for (i = 1; i < n; i++) {
        k = chain[i] SUBSEP chain[i + 1]
        wanted[k] = 1
        needed++
      }
      split("s2 revA;s2 revB;revA s4;revB s4;s4 fl;s4 gh;gh ap", extra, ";")
      for (i = 1; i <= 7; i++) {
        split(extra[i], q, " ")
        k = q[1] SUBSEP q[2]
        wanted[k] = 1
        needed++
      }
      for (k in wanted) {
        split(k, q, SUBSEP)
        if (!(k in edges)) printf "%s: missing edge %s -> %s\n", f, q[1], q[2]
      }
      for (k in edges) {
        if (!(k in wanted)) {
          split(k, q, SUBSEP)
          printf "%s: unexpected edge %s -> %s\n", f, q[1], q[2]
        }
      }
      if (total != needed) printf "%s: expected %d visible main path edges, found %d\n", f, needed, total
    }
  ' "$f"
}

source_nodes_and_edges_awk() {
  cat <<'AWK'
    function quoted(line,   a, s, b) {
      a = index(line, "\"")
      if (!a) return ""
      s = substr(line, a + 1)
      b = index(s, "\"")
      if (!b) return s
      return substr(s, 1, b - 1)
    }
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^[ \t]*[A-Za-z0-9_]+[ \t]*=/ && !/->/ {
      id = $0
      sub(/^[ \t]+/, "", id)
      sub(/[ \t]*=.*$/, "", id)
      label[id] = quoted($0)
      gsub(/\\n/, " ", label[id])
    }
    /->/ {
      line = $0
      inv = (line ~ /\[invisible\]/)
      sub(/\[.*$/, "", line)
      n = split(line, p, "->")
      if (n != 2) next
      s = trim(p[1]); d = trim(p[2])
      if (!inv) visible[s SUBSEP d] = 1
    }
AWK
}

overlap_order_problems() { # FILE   overlap gate sits after spec validator and before developer
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" "$(source_nodes_and_edges_awk)"'
    END {
      for (id in label) {
        if (label[id] ~ /spec validator worker/) spec = id
        if (label[id] ~ /overlap gate script/) ov = id
        if (label[id] ~ /developer worker/) dev = id
      }
      if (spec == "" || ov == "" || dev == "") {
        printf "%s: cannot find the spec validator, overlap gate and developer boxes\n", f
        exit
      }
      if (spec == dev) printf "%s: spec validator and developer sit in one box\n", f
      if (!((spec SUBSEP ov) in visible)) printf "%s: no visible edge from the spec validator box to the overlap gate box\n", f
      if (!((ov SUBSEP dev) in visible)) printf "%s: no visible edge from the overlap gate box to the developer box\n", f
      if ((spec SUBSEP dev) in visible) printf "%s: a visible edge skips the overlap gate from spec validator to developer\n", f
    }
  ' "$f"
}

review_edge_problems() { # FILE   no visible edge joins the two review ways
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" "$(source_nodes_and_edges_awk)"'
    END {
      for (k in visible) {
        split(k, q, SUBSEP)
        s = q[1]; d = q[2]
        sb = (label[s] ~ /Code Reviewer bot/)
        db = (label[d] ~ /Code Reviewer bot/)
        sw = (label[s] ~ /code reviewer worker/)
        dw = (label[d] ~ /code reviewer worker/)
        if ((sb && dw) || (sw && db))
          printf "%s: visible edge %s -> %s joins the two review ways\n", f, s, d
      }
    }
  ' "$f"
}

review_split_problems() { # FILE   both review-way boxes follow QA, precede PR maintenance, and have no edge between them
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" "$(source_nodes_and_edges_awk)"'
    END {
      for (id in label) {
        if (label[id] ~ /QA validator worker/) qa = id
        if (label[id] ~ /PR maintenance worker/) prm = id
        if (label[id] ~ /Bot review off/) a = id
        if (label[id] ~ /Bot review on/) b = id
      }
      if (qa == "" || prm == "" || a == "" || b == "") {
        printf "%s: cannot find the QA, PR maintenance, and both review-way boxes\n", f
        exit
      }
      if (a == b) printf "%s: the two review ways sit in one box\n", f
      if (!((qa SUBSEP a) in visible)) printf "%s: no visible edge from the QA box to the %s review-way box\n", f, a
      if (!((qa SUBSEP b) in visible)) printf "%s: no visible edge from the QA box to the %s review-way box\n", f, b
      if (!((a SUBSEP prm) in visible)) printf "%s: no visible edge from the %s review-way box to the PR maintenance box\n", f, a
      if (!((b SUBSEP prm) in visible)) printf "%s: no visible edge from the %s review-way box to the PR maintenance box\n", f, b
      if (((a SUBSEP b) in visible) || ((b SUBSEP a) in visible)) printf "%s: a visible edge joins the two review-way boxes\n", f
    }
  ' "$f"
}

architect_edge_problems() { # FILE   Architect bot has no visible edge except to Factory Lead bot
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" "$(source_nodes_and_edges_awk)"'
    END {
      for (k in visible) {
        split(k, q, SUBSEP)
        s = q[1]; d = q[2]
        sb = (label[s] ~ /Architect bot/)
        db = (label[d] ~ /Architect bot/)
        if (sb && label[d] !~ /Factory Lead bot/)
          printf "%s: visible edge %s -> %s leaves Architect bot for something other than Factory Lead bot\n", f, s, d
        if (db && label[s] !~ /Factory Lead bot/)
          printf "%s: visible edge %s -> %s enters Architect bot from something other than Factory Lead bot\n", f, s, d
      }
    }
  ' "$f"
}

other_group_edge_problems() { # FILE   no visible edge leaves or enters the other group
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" '
    /^[ \t]*group "Other bots and workers"/ { inother = 1; next }
    inother && /^[ \t]*}/ { inother = 0; next }
    inother && /^[ \t]*[A-Za-z0-9_]+[ \t]*=/ {
      id = $0
      sub(/^[ \t]+/, "", id)
      sub(/[ \t]*=.*$/, "", id)
      other[id] = 1
    }
    /->/ {
      line = $0
      sub(/\[.*$/, "", line)
      n = split(line, p, "->")
      if (n != 2) next
      src = p[1]; dst = p[2]
      gsub(/^[ \t]+|[ \t]+$/, "", src)
      gsub(/^[ \t]+|[ \t]+$/, "", dst)
      ec++
      esrc[ec] = src; edst[ec] = dst; eline[ec] = $0; enr[ec] = NR
      einv[ec] = ($0 ~ /\[invisible\]/)
    }
    END {
      for (i = 1; i <= ec; i++) {
        s = esrc[i]; d = edst[i]
        touches = (s in other) || (d in other) || s ~ /^"Other bots and workers"$/ || d ~ /^"Other bots and workers"$/
        if (touches && !einv[i]) {
          printf "%s:%d: visible edge touches Other bots and workers: %s\n", f, enr[i], eline[i]
        }
      }
    }
  ' "$f"
}

complex_box_problems() { # FILE   Complex Escalation bot has a colon or its own box
  local f=${1:-$D/docs/assets/src/roles.ofk}
  awk -v f="$f" '
    index($0, "Complex Escalation bot") {
      has_phrase = ($0 ~ /one extra try after a stage fails twice/)
      colon = ($0 ~ /Complex Escalation bot:/)
      shares_pr = ($0 ~ /PR Maintenance bot/)
      if (!has_phrase) printf "%s: Complex Escalation bot does not name one extra try after a stage fails twice\n", f
      if (!colon && shares_pr) printf "%s: Complex Escalation bot has no colon and is not in its own box\n", f
    }
  ' "$f"
}

merge_word_problems() { # FILE   merge must appear as its own word, not only in merge-approved
  local f=$1 text
  case "$f" in
    *.svg) text=$(svg_text "$f") ;;
    *) text=$(cat "$f") ;;
  esac
  if ! printf '%s\n' "$text" | LC_ALL=C grep -Eq '(^|[^A-Za-z0-9_-])merge([^A-Za-z0-9_-]|$)'; then
    echo "$f does not name merge as its own word"
  fi
}

dash_problems() { # FILE
  LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$1" || true
}

missing_names() { # FILE
  local f=$1 text name
  text=$(svg_text "$f")
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! printf '%s\n' "$text" | grep -Fq -- "$name"; then printf '%s: missing %s\n' "$f" "$name"; fi
  done < <(required_names)
}

negative_role_problems() { # FILE
  local f=$1 text
  text=$(svg_text "$f")
  if printf '%s\n' "$text" | grep -Fiq 'escalation worker'; then echo "$f: shows an escalation worker"; fi
  if printf '%s\n' "$text" | grep -Fiq 'complex escalation worker'; then echo "$f: shows a complex escalation worker"; fi
}

readme_image_problems() {
  local line
  if ! grep -Fq 'srcset="docs/assets/roles.dark.svg"' "$D/README.md"; then echo "README does not use roles.dark.svg"; fi
  line=$(grep -F 'src="docs/assets/roles.light.svg"' "$D/README.md" || true)
  if [ -z "$line" ]; then
    echo "README does not use roles.light.svg"
  elif ! printf '%s\n' "$line" | grep -Eq 'alt="[^"]+"'; then
    echo "README roles image has no alt text"
  fi
  if ! grep -Fq 'docs/assets/roles.still.svg' "$D/README.md"; then echo "README does not link roles.still.svg"; fi
  if ! grep -Fq 'Text description of the diagram' "$D/README.md"; then echo "README has no text description"; fi
  if ! grep -Fq 'has not answered within 10 minutes (default)' "$D/README.md"; then echo "README does not give the code reviewer worker wording with the default"; fi
  if ! printf '%s\n' "$line" | grep -Fq 'has not answered within 10 minutes (default)'; then echo "README alt text does not say has not answered within 10 minutes (default)"; fi
  if ! printf '%s\n' "$line" | grep -Fq 'starts each stage with the run script and gets every result'; then echo "README alt text does not say starts each stage with the run script and gets every result"; fi
  if [ "$(grep -Fc 'stageRouting.botReplyTimeoutMinutes' "$D/README.md" || true)" != 1 ]; then
    echo "README does not name stageRouting.botReplyTimeoutMinutes exactly once"
  fi
  desc=$(sed -n '/<summary>Text description of the diagram<\/summary>/,/<\/details>/p' "$D/README.md")
  if ! printf '%s\n' "$desc" | grep -Fq 'stageRouting.botReplyTimeoutMinutes'; then
    echo "README text description does not name stageRouting.botReplyTimeoutMinutes"
  fi
  if ! printf '%s\n' "$desc" | grep -Fq '10 minutes (default)'; then
    echo "README text description does not say 10 minutes (default)"
  fi
  if ! printf '%s\n' "$desc" | grep -Fq 'default is 10'; then
    echo "README text description does not say the setting default is 10"
  fi
  if grep -Fq 'sets that default' "$D/README.md"; then echo "README still says the setting sets that default"; fi
  if grep -Fq 'fails for 10 minutes' "$D/README.md"; then echo "README says the reviewer fails for 10 minutes"; fi
}

readme_link_problems() {
  local p
  for p in docs/assets/roles.light.svg docs/assets/roles.dark.svg docs/assets/roles.still.svg; do
    if [ ! -f "$D/$p" ]; then echo "README link target is missing: $p"; fi
  done
}

guide_problems() {
  local lines
  lines=$(grep -nF '(../README.md#meet-the-bots)' "$D/docs/GUIDE.md" || true)
  if [ "$(printf '%s\n' "$lines" | grep -c .)" != 1 ]; then
    echo "docs/GUIDE.md must link to the README section on exactly one line"
  elif ! printf '%s\n' "$lines" | grep -Fq 'diagram'; then
    echo "docs/GUIDE.md diagram mention is not folded into the Meet the bots sentence"
  fi
  if [ "$(grep -Fc 'diagram of who does what' "$D/docs/GUIDE.md" || true)" != 1 ]; then
    echo "docs/GUIDE.md does not mention the diagram exactly once"
  fi
  if [ ! -e "$D/docs/../README.md" ]; then echo "docs/GUIDE.md link target is missing"; fi
  if ! grep -Fqx '## Meet the bots' "$D/README.md"; then echo "README section anchor meet-the-bots is missing"; fi
}

echo "--- files and build script"
ok "roles.ofk exists" '[ -s "$D/docs/assets/src/roles.ofk" ]'
ok "build-roles.sh exists and is executable" '[ -x "$D/docs/assets/build-roles.sh" ]'
ok "build-roles.sh uses src/roles.ofk and base roles" 'grep -Fq "SPEC=src/roles.ofk" "$D/docs/assets/build-roles.sh" && grep -Fq "BASE=roles" "$D/docs/assets/build-roles.sh"'
for f in $SVGS; do
  out="$(file_problems "$D/$f")"
  ok "$f exists and starts and ends with the svg root tags" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(number_problems "$D/$f")"
  ok "$f fits 412 px, is at most 1950 px high, uses font 14 at least, and reads at 11 px in a 324 px column" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(safety_problems "$D/$f")"
  ok "$f has no script or external load" '[ -z "$out" ]'
  out="$(ellipsis_problems "$D/$f")"
  ok "$f has no ellipsis, so no label was cut off" '[ -z "$out" ]'
  out="$(box_line_problems "$D/$f")"
  ok "$f keeps every box to at most four rendered lines, except the two review-way boxes" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(group_title_problems "$D/$f")"
  ok "$f keeps every group title inside its box" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(missing_names "$D/$f")"
  ok "$f rendered text names every required actor and role" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(merge_word_problems "$D/$f")"
  ok "$f names merge as its own word" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(negative_role_problems "$D/$f")"
  ok "$f has no escalation stage worker" '[ -z "$out" ]'
  out="$(dash_problems "$D/$f")"
  ok "$f has no em or en dash" '[ -z "$out" ]'
done

echo "--- source and script plain text"
out="$(source_edge_problems)"
ok "roles.ofk main path edges follow the expected order" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(overlap_order_problems)"
ok "roles.ofk puts the overlap gate after the spec validator and before the developer" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(review_edge_problems)"
ok "roles.ofk has no visible edge joining the two review ways" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(review_split_problems)"
ok "roles.ofk draws the two review ways as separate boxes that both follow QA and precede PR maintenance, with no edge between them" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(architect_edge_problems)"
ok "roles.ofk gives the Architect bot no visible edge to anything but the Factory Lead bot" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(other_group_edge_problems)"
ok "roles.ofk has no visible edge leaving or entering the Other bots and workers group" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(complex_box_problems)"
ok "roles.ofk puts Complex Escalation bot in its own box or follows its name with a colon" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(merge_word_problems "$D/docs/assets/src/roles.ofk")"
ok "roles.ofk names merge as its own word" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
printf 'merge-approved\n' > "$T/only-merge-approved.txt"
out="$(merge_word_problems "$T/only-merge-approved.txt")"
ok "the merge word check is not satisfied by merge-approved alone" '[ -n "$out" ]'
[ -n "$out" ] || printf '%s\n' "merge_word_problems accepted merge-approved alone"
for f in docs/assets/src/roles.ofk docs/assets/build-roles.sh tests/roles-diagram-suite.sh; do
  out="$(dash_problems "$D/$f")"
  ok "$f has no em or en dash" '[ -z "$out" ]'
done

echo "--- README and GUIDE"
out="$(readme_image_problems)"
ok "README uses both theme files, has alt text, the still link and a text description" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(readme_link_problems)"
ok "every diagram file named in README exists" '[ -z "$out" ]'
out="$(guide_problems)"
ok "GUIDE mentions the diagram in the one Meet the bots sentence with a working link to the README section" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
