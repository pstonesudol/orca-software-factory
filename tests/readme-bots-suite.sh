#!/bin/bash
# tests/readme-bots-suite.sh
# Checks the README "Meet the bots" section: one table row per folder under bots/,
# heading placement, one to ten numbered steps, working relative links, and no em or en dashes.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-readme-bots.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

new_section() { # README
  awk '
    /^## Meet the bots$/ { inside=1; print; next }
    inside && /^## / { exit }
    inside { print }
  ' "$1"
}

table_rows() { # README   first table cell per row, with backticks, asterisks and spaces stripped
  awk '
    /^## Meet the bots$/ { inside=1; next }
    inside && /^## / { exit }
    inside && /^\|/ {
      line=$0
      sub(/^\|[[:space:]]*/, "", line)
      sub(/\|.*$/, "", line)
      gsub(/`/, "", line)
      gsub(/\*/, "", line)
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line == "Bot") next
      if (line ~ /^:?-+:?$/) next
      print line
    }
  ' "$1"
}

bot_folders() { # BOTSDIR
  local d
  for d in "$1"/*/; do
    [ -d "$d" ] || continue
    basename "$d"
  done | sort
}

bot_names() { # BOTSDIR   display name from each bot SOUL.md H1
  local d f line
  for d in "$1"/*/; do
    [ -d "$d" ] || continue
    f="$d/SOUL.md"
    [ -f "$f" ] || continue
    IFS= read -r line < "$f" || true
    printf '%s\n' "${line#\# }"
  done | sort
}

bot_row_problems() { # README BOTSDIR
  local readme=$1 bdir=$2 rows name n
  rows="$(table_rows "$readme")"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    n=$(printf '%s\n' "$rows" | grep -Fxc -- "$name" || true)
    if [ "$n" != 1 ]; then printf '%s: %s rows\n' "$name" "$n"; fi
  done < <(bot_names "$bdir")
}

row_count_problems() { # README BOTSDIR
  local readme=$1 bdir=$2 want got
  want=$(bot_folders "$bdir" | grep -c . || true)
  got=$(table_rows "$readme" | grep -c . || true)
  if [ "$got" != "$want" ]; then printf 'table has %s rows for %s bot folders\n' "$got" "$want"; fi
}

unknown_row_problems() { # README BOTSDIR
  local readme=$1 bdir=$2 rows name
  rows="$(table_rows "$readme")"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! bot_names "$bdir" | grep -Fqx -- "$name"; then
      printf 'row names no bot folder: %s\n' "$name"
    fi
  done <<< "$rows"
}

heading_problems() { # README
  awk '
    /^## How it works$/ { h=NR }
    /^## Meet the bots$/ { m=NR }
    /^## Labels$/ { l=NR }
    END {
      if (!h || !m || !l) print "missing one of How it works, Meet the bots, Labels"
      else if (!(h < m && m < l)) print "Meet the bots is not between How it works and Labels"
    }
  ' "$1"
}

walkthrough_problems() { # README
  local readme=$1 n
  if ! grep -qx '### How they work together' "$readme"; then
    echo "missing ### How they work together"
    return 0
  fi
  n=$(awk '
    /^### How they work together$/ { inside=1; next }
    inside && /^#{2,3} / { exit }
    inside && /^[0-9]+\./ { count++ }
    END { print count + 0 }
  ' "$readme")
  if [ "$n" -lt 1 ]; then echo "walkthrough has no numbered steps"
  elif [ "$n" -gt 10 ]; then echo "walkthrough has $n numbered steps (max 10)"
  fi
}

slugify() {
  tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 -]//g; s/^ +//; s/ +$//; s/ +/ /g; s/ /-/g'
}

slugs_of() { # FILE
  awk '/^#{1,6} / { line=$0; sub(/^#{1,6} /, "", line); print line }' "$1" | slugify
}

broken_links() { # README
  local readme=$1 links link path anchor target
  links=$(new_section "$readme" | grep -oE '\]\([^)]*\)' | sed -E 's/^\]\(//; s/\)$//' || true)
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
    [ -n "$path" ] || path=README.md
    target="$D/$path"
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

dash_problems() { # README
  new_section "$1" | LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' || true
}

make_readme() { # FILE [OMIT_BOT] [EXTRA_ROW]
  local file=$1 omit=${2:-} extra=${3:-} name
  {
    echo "# Fixture"
    echo
    echo "## How it works"
    echo
    echo "Background."
    echo
    echo "## Meet the bots"
    echo
    echo "A bot is a role. A worker is a session."
    echo
    echo "| Bot | What it does | When it works | Who it hands its result to | What it must never do |"
    echo "| --- | --- | --- | --- | --- |"
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      if [ "$name" = "$omit" ]; then continue; fi
      printf '| **%s** | Does work. | On a sweep. | Factory Lead. | Does nothing unsafe. |\n' "$name"
    done < <(bot_names "$D/bots")
    if [ -n "$extra" ]; then
      printf '| **%s** | Does work. | On a sweep. | Factory Lead. | Does nothing unsafe. |\n' "$extra"
    fi
    echo
    echo "### How they work together"
    echo
    echo "1. Step one."
    echo "2. Step two."
    echo
    echo "See [the guide](docs/GUIDE.md#bot-setup-one-time-manual)."
    echo
    echo "## Labels"
    echo
    echo "Labels."
  } > "$file"
}

echo "--- synthetic fixtures"
mkdir -p "$T/good" "$T/missing" "$T/duplicate" "$T/extra" "$T/steps" "$T/link" "$T/headings" "$T/dash" "$T/anchor"
make_readme "$T/good/README.md"
make_readme "$T/missing/README.md" "Architect"
make_readme "$T/extra/README.md" "" "Ghost Bot"
make_readme "$T/duplicate/README.md"
awk '
  /^\| \*\*Code Reviewer\*\* / {
    print
    print "| **Code Reviewer** | Does work. | On a sweep. | Factory Lead. | Does nothing unsafe. |"
    next
  }
  { print }
' "$T/duplicate/README.md" > "$T/duplicate/README.md.tmp"
mv "$T/duplicate/README.md.tmp" "$T/duplicate/README.md"
make_readme "$T/steps/README.md"
awk '
  { print }
  /^2\. Step two\.$/ { for (i = 3; i <= 11; i++) print i ". Step " i "." }
' "$T/steps/README.md" > "$T/steps/README.md.tmp"
mv "$T/steps/README.md.tmp" "$T/steps/README.md"
make_readme "$T/link/README.md"
awk '
  /^## Labels$/ { print "See [missing](docs/no-such-file.md)."; print "" }
  { print }
' "$T/link/README.md" > "$T/link/README.md.tmp"
mv "$T/link/README.md.tmp" "$T/link/README.md"
make_readme "$T/headings/README.md"
awk '
  /^## How it works$/ { print "## Intro"; next }
  /^## Labels$/ { print "## How it works"; print "" }
  { print }
' "$T/headings/README.md" > "$T/headings/README.md.tmp"
mv "$T/headings/README.md.tmp" "$T/headings/README.md"
make_readme "$T/dash/README.md"
EMDASH=$(printf '\342\200\224')
awk -v d="$EMDASH" '
  { print }
  /^A bot is a role\./ { print "A line with an " d " mark." }
' "$T/dash/README.md" > "$T/dash/README.md.tmp"
mv "$T/dash/README.md.tmp" "$T/dash/README.md"
make_readme "$T/anchor/README.md"
awk '
  /^## Labels$/ { print "See [bad anchor](docs/GUIDE.md#no-such-anchor)."; print "" }
  { print }
' "$T/anchor/README.md" > "$T/anchor/README.md.tmp"
mv "$T/anchor/README.md.tmp" "$T/anchor/README.md"

out="$(bot_row_problems "$T/good/README.md" "$D/bots")"
ok "good fixture passes the per-bot row check" '[ -z "$out" ]'
out="$(row_count_problems "$T/good/README.md" "$D/bots")"
ok "good fixture passes the row count check" '[ -z "$out" ]'
out="$(unknown_row_problems "$T/good/README.md" "$D/bots")"
ok "good fixture names no unknown bot" '[ -z "$out" ]'
out="$(heading_problems "$T/good/README.md")"
ok "good fixture passes the heading order check" '[ -z "$out" ]'
out="$(walkthrough_problems "$T/good/README.md")"
ok "good fixture passes the step count check" '[ -z "$out" ]'
out="$(broken_links "$T/good/README.md")"
ok "good fixture passes the link check" '[ -z "$out" ]'
out="$(dash_problems "$T/good/README.md")"
ok "good fixture passes the dash check" '[ -z "$out" ]'

out="$(bot_row_problems "$T/missing/README.md" "$D/bots")"
ok "missing row is reported with the bot name" 'printf "%s\n" "$out" | grep -q "Architect"'
out="$(row_count_problems "$T/missing/README.md" "$D/bots")"
ok "missing row fails the row count check" '[ -n "$out" ]'
out="$(bot_row_problems "$T/duplicate/README.md" "$D/bots")"
ok "duplicate row is reported with the bot name and count" 'printf "%s\n" "$out" | grep -q "Code Reviewer" && printf "%s\n" "$out" | grep -q "2 rows"'
out="$(row_count_problems "$T/duplicate/README.md" "$D/bots")"
ok "duplicate row fails the row count check" '[ -n "$out" ]'
out="$(unknown_row_problems "$T/extra/README.md" "$D/bots")"
ok "row for a bot folder that does not exist is reported" 'printf "%s\n" "$out" | grep -q "Ghost Bot"'
out="$(row_count_problems "$T/extra/README.md" "$D/bots")"
ok "extra row fails the row count check" '[ -n "$out" ]'
out="$(walkthrough_problems "$T/steps/README.md")"
ok "eleven numbered steps are reported" 'printf "%s\n" "$out" | grep -q "11"'
out="$(broken_links "$T/link/README.md")"
ok "dangling relative link is reported" 'printf "%s\n" "$out" | grep -q "no-such-file"'
out="$(heading_problems "$T/headings/README.md")"
ok "Meet the bots out of order is reported" 'printf "%s\n" "$out" | grep -q "not between How it works and Labels"'
out="$(dash_problems "$T/dash/README.md")"
ok "an em dash in the Meet the bots section is reported" 'printf "%s\n" "$out" | grep -q "A line with an"'
out="$(broken_links "$T/anchor/README.md")"
ok "bad heading anchor is reported" 'printf "%s\n" "$out" | grep -q "no-such-anchor"'

echo "--- real README"
out="$(bot_row_problems "$D/README.md" "$D/bots")"
ok "every bot folder has exactly one table row" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(row_count_problems "$D/README.md" "$D/bots")"
ok "table row count equals the number of bot folders" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(unknown_row_problems "$D/README.md" "$D/bots")"
ok "no table row names a bot folder that does not exist" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(heading_problems "$D/README.md")"
ok "Meet the bots sits between How it works and Labels" '[ -z "$out" ]'
ok "the Meet the bots table has the four requested columns" 'new_section "$D/README.md" | grep -Fq "| Bot | What it does | When it works | Who it hands its result to | What it must never do |"'
out="$(walkthrough_problems "$D/README.md")"
ok "How they work together exists and has at most ten numbered steps" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
out="$(broken_links "$D/README.md")"
ok "every relative link in Meet the bots resolves, including anchors" '[ -z "$out" ]'
[ -z "$out" ] || printf '%s\n' "$out"
ok "docs/GUIDE.md links to ../README.md#meet-the-bots" 'grep -qF "(../README.md#meet-the-bots)" "$D/docs/GUIDE.md"'
ok "the meet-the-bots anchor matches a README heading" 'slugs_of "$D/README.md" | grep -Fqx "meet-the-bots"'
out="$(dash_problems "$D/README.md")"
ok "the Meet the bots section contains no em dash or en dash" '[ -z "$out" ]'
GUIDE_LINE=$(grep -F '(../README.md#meet-the-bots)' "$D/docs/GUIDE.md" || true)
out=$(printf '%s\n' "$GUIDE_LINE" | LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' || true)
ok "the added GUIDE.md sentence contains no em dash or en dash" '[ -z "$out" ]'

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
