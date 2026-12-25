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
    'Main path: bots and workers' \
    'Other bots and workers' \
    'Factory Lead bot' \
    'Architect bot' \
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
    'intake sweep' \
    'claim' \
    'overlap gate' \
    'run' \
    'review-stage' \
    'approvals' \
    'merge' \
    'finish' \
    'idea sweep' \
    'health sweep' \
    'watchdog' \
    'recover' \
    'Linear' \
    'GitHub' \
    'app reviewers' \
    'Owner' \
    'merge-approved' \
    'one extra try after a stage fails twice' \
    'only if bot review is on' \
    'reviews if bot review is off, or Code Reviewer bot has not answered in 10 minutes' \
    'only when a fix is needed'
}

file_problems() { # FILE   exists, non-empty, starts with <svg and ends with </svg>
  local f=$1 tailbytes
  if [ ! -s "$f" ]; then echo "$f is missing or empty"; return 0; fi
  if [ "$(head -c 4 "$f")" != '<svg' ]; then echo "$f does not start with <svg"; fi
  tailbytes=$(tr -d '\n' < "$f" | tail -c 6)
  if [ "$tailbytes" != '</svg>' ]; then echo "$f does not end with </svg>"; fi
}

number_problems() { # FILE   viewBox width, minimum font size and narrow-column readability
  local f=$1 vb width fonts min
  vb=$(sed -n 's/.*viewBox="\([^"]*\)".*/\1/p' "$f" | head -n 1)
  if [ -z "$vb" ]; then echo "$f has no viewBox"; return 0; fi
  width=$(printf '%s\n' "$vb" | awk '{ print $3 }')
  fonts=$(grep -o 'font-size="[0-9.]*"' "$f" | sed -E 's/.*="([0-9.]+)"/\1/')
  if [ -z "$fonts" ]; then echo "$f has no font size"; return 0; fi
  min=$(printf '%s\n' "$fonts" | sort -n | head -n 1)
  awk -v f="$f" -v w="$width" -v min="$min" 'BEGIN {
    if (w + 0 <= 0) { print f ": bad viewBox width"; exit 0 }
    if (w + 0 > 412) printf "%s: viewBox width %s is over 412\n", f, w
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

source_order_problems() {
  local f="$D/docs/assets/src/roles.ofk" line_rvs line_cr line_worker
  line_rvs=$(grep -n 'rvs = "review-stage"' "$f" | cut -d: -f1 | head -n 1)
  line_cr=$(grep -n 'cr = "Code Reviewer bot' "$f" | cut -d: -f1 | head -n 1)
  line_worker=$(grep -n 's3 = "code reviewer worker' "$f" | cut -d: -f1 | head -n 1)
  if [ -z "$line_rvs" ] || [ -z "$line_cr" ] || [ -z "$line_worker" ]; then
    echo "roles.ofk does not define review-stage, Code Reviewer bot and code reviewer worker nodes"
    return 0
  fi
  if [ "$line_rvs" -ge "$line_worker" ] || [ "$line_cr" -ge "$line_worker" ]; then
    echo "roles.ofk does not place review-stage and the Code Reviewer bot before the code reviewer worker"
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
  if ! grep -Fq 'has not answered within 10 minutes' "$D/README.md"; then echo "README does not give the code reviewer worker wording"; fi
}

readme_link_problems() {
  local p
  for p in docs/assets/roles.light.svg docs/assets/roles.dark.svg docs/assets/roles.still.svg; do
    if [ ! -f "$D/$p" ]; then echo "README link target is missing: $p"; fi
  done
}

guide_problems() {
  if [ "$(grep -Fc 'diagram of who does what' "$D/docs/GUIDE.md" || true)" != 1 ]; then
    echo "docs/GUIDE.md does not mention the diagram exactly once"
  fi
  if ! grep -Fq '(../README.md#meet-the-bots)' "$D/docs/GUIDE.md"; then
    echo "docs/GUIDE.md does not link to the README section"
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
  ok "$f fits 412 px, uses font 14 at least, and reads at 11 px in a 324 px column" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(safety_problems "$D/$f")"
  ok "$f has no script or external load" '[ -z "$out" ]'
  out="$(ellipsis_problems "$D/$f")"
  ok "$f has no ellipsis, so no label was cut off" '[ -z "$out" ]'
  out="$(group_title_problems "$D/$f")"
  ok "$f keeps every group title inside its box" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(missing_names "$D/$f")"
  ok "$f rendered text names every required actor and role" '[ -z "$out" ]'
  [ -z "$out" ] || printf '%s\n' "$out"
  out="$(negative_role_problems "$D/$f")"
  ok "$f has no escalation stage worker" '[ -z "$out" ]'
  out="$(dash_problems "$D/$f")"
  ok "$f has no em or en dash" '[ -z "$out" ]'
done

echo "--- source and script plain text"
out="$(source_order_problems)"
ok "roles.ofk puts review-stage and the Code Reviewer bot before the code reviewer worker" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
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
ok "GUIDE mentions the diagram in one line with a working link to the README section" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
