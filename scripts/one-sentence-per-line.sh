#!/bin/bash
# scripts/one-sentence-per-line.sh: keep one sentence on each line in the playbook and guide.
# Usage:
#   one-sentence-per-line.sh --check FILE...
#   one-sentence-per-line.sh --write FILE...
# With --check, print FILE:LINE: reason for every prose line that holds more than one
# sentence or is longer than 1500 characters, and exit 1 when any was printed.
# With --write, rewrite each file in place, splitting sentences onto their own lines and
# preserving headings, tables, code fences, HTML lines, link definitions, list markers,
# list continuation indentation and blockquote prefixes.
set -euo pipefail

LIMIT=1500

usage() {
  cat >&2 <<'EOF'
Usage: scripts/one-sentence-per-line.sh --check FILE...
       scripts/one-sentence-per-line.sh --write FILE...
EOF
}

mode=""
case "${1:-}" in
  --check|--write)
    mode=${1#--}
    shift
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage
    exit 2
    ;;
esac
[ $# -gt 0 ] || { usage; exit 2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-one-sentence.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
program="$T/program.awk"
cat > "$program" <<'AWK'
function blanks(n,   s, i) {
  s = ""
  for (i = 0; i < n; i++) s = s " "
  return s
}

function is_rule(t,   compact) {
  if (length(t) < 3) return 0
  compact = t
  gsub(/[ \t]/, "", compact)
  return compact ~ /^[-*_]+$/
}

function split_prose(content, out,   len, i, c, in_code, depth, start, n, j, tok, core, lead, skip, rest) {
  len = length(content)
  in_code = 0
  depth = 0
  start = 1
  n = 0
  for (i = 1; i <= len; i++) {
    c = substr(content, i, 1)
    if (c == "`") {
      in_code = !in_code
      continue
    }
    if (!in_code) {
      if (c == "(") {
        depth++
        continue
      }
      if (c == ")") {
        if (depth > 0) depth--
        continue
      }
    }
    if (!in_code && depth == 0 && (c == "." || c == "!" || c == "?") && i + 2 <= len) {
      if (substr(content, i + 1, 1) == " " && substr(content, i + 2, 1) ~ /[A-Z`"(]/) {
        skip = 0
        if (c == ".") {
          j = i - 1
          while (j >= 1 && substr(content, j, 1) !~ /[ \t]/) j--
          tok = substr(content, j + 1, i - j - 1)
          core = tok
          lead = substr(core, 1, 1)
          while (lead == "(" || lead == "[" || lead == "\"" || lead == "'") {
            core = substr(core, 2)
            lead = substr(core, 1, 1)
          }
          if (core == "e.g" || core == "i.e" || core == "etc" || core == "vs" || core == "cf" || core == "approx" || core == "No") skip = 1
          if (index(tok, "/") > 0) skip = 1
          if (core ~ /^[0-9]+$/) skip = 1
          rest = substr(content, i)
          if (rest ~ /^\.(sh|md|json|tsv|txt|yml|jsonl)([^A-Za-z0-9_-]|$)/) skip = 1
        }
        if (!skip) {
          n++
          out[n] = substr(content, start, i - start + 1)
          start = i + 2
        }
      }
    }
  }
  n++
  out[n] = substr(content, start)
  return n
}

BEGIN {
  in_fence = 0
  bad = 0
}

{
  raw = $0
  trimmed = raw
  sub(/^[ \t]+/, "", trimmed)

  if (in_fence) {
    if (substr(trimmed, 1, 3) == "```") in_fence = 0
    if (mode == "write") print raw
    next
  }
  if (substr(trimmed, 1, 3) == "```") {
    in_fence = 1
    if (mode == "write") print raw
    next
  }
  if (trimmed == "" || substr(trimmed, 1, 1) == "#" || substr(trimmed, 1, 1) == "|" || substr(trimmed, 1, 1) == "<" || trimmed ~ /^\[[^][]*\]:/ || is_rule(trimmed)) {
    if (mode == "write") print raw
    next
  }

  match(raw, /^[ \t]*/)
  indent = substr(raw, 1, RLENGTH)
  rest = substr(raw, RLENGTH + 1)
  base = indent
  cont_base = indent
  while (substr(rest, 1, 1) == ">") {
    if (substr(rest, 2, 1) == " ") {
      base = base "> "
      rest = substr(rest, 3)
    } else {
      base = base ">"
      rest = substr(rest, 2)
    }
  }

  mlen = 0
  if (rest ~ /^[-*+] /) {
    mlen = 2
  } else if (rest ~ /^[0-9]+\. /) {
    match(rest, /^[0-9]+\. /)
    mlen = RLENGTH
  } else if (rest ~ /^[0-9]+\) /) {
    match(rest, /^[0-9]+\) /)
    mlen = RLENGTH
  }
  if (mlen > 0) {
    first_prefix = base substr(rest, 1, mlen)
    cont_prefix = cont_base blanks(mlen)
    content = substr(rest, mlen + 1)
  } else {
    first_prefix = base
    cont_prefix = cont_base
    content = rest
  }

  n = split_prose(content, parts)

  if (mode == "check") {
    if (n > 1) {
      printf "%s:%d: line holds %d sentences (one sentence per line required)\n", FILENAME, FNR, n
      bad = 1
    }
    if (length(raw) > limit) {
      printf "%s:%d: line is %d characters (limit %d)\n", FILENAME, FNR, length(raw), limit
      bad = 1
    }
    next
  }

  for (k = 1; k <= n; k++) {
    if (k == 1) print first_prefix parts[k]
    else print cont_prefix parts[k]
  }
}

END {
  if (mode == "check" && bad) exit 1
}
AWK

if [ "$mode" = check ]; then
  status=0
  for f in "$@"; do
    if [ ! -f "$f" ]; then
      echo "one-sentence-per-line: not a file: $f" >&2
      status=2
      continue
    fi
    if ! awk -v mode=check -v limit="$LIMIT" -f "$program" "$f"; then
      status=1
    fi
  done
  exit "$status"
fi

tmp="$T/out"
for f in "$@"; do
  if [ ! -f "$f" ]; then
    echo "one-sentence-per-line: not a file: $f" >&2
    exit 2
  fi
  awk -v mode=write -v limit="$LIMIT" -f "$program" "$f" > "$tmp"
  if ! cmp -s "$tmp" "$f"; then
    cat "$tmp" > "$f"
  fi
done
