#!/bin/bash
# pr-body.sh [EVENT]   validate the pull request description sections.
# The body is read as data from the GitHub event JSON and is never evaluated.
set -euo pipefail

event="${1:-${GITHUB_EVENT_PATH:-}}"
if [ -z "$event" ] || [ ! -r "$event" ]; then
  echo "Usage: pr-body.sh EVENT.json (or set GITHUB_EVENT_PATH)" >&2
  exit 1
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/pr-body.XXXXXX")
trap 'rm -rf "$T"' EXIT

if ! jq -j '.pull_request.body // empty' "$event" > "$T/body" ||
   ! jq -r '.pull_request.user.login // empty' "$event" > "$T/login"; then
  echo "Could not read the pull request body or author from the event file." >&2
  exit 1
fi

login=
IFS= read -r login < "$T/login" || true
if [ "$login" = "dependabot[bot]" ]; then
  echo "Dependabot-authored PR: description check skipped."
  exit 0
fi

if ! LC_ALL=C grep -q '[^[:space:]]' "$T/body"; then
  echo "PR body must be non-empty Markdown. Copy .github/pull_request_template.md and fill it in." >&2
  exit 1
fi

LC_ALL=C awk '
function strip_comments(line,    out, s, e, b, blen, bt, rem, ci, cs, ce) {
  out = ""
  while (1) {
    if (in_comment) {
      e = index(line, "-->")
      if (e == 0) return out
      line = substr(line, e + 3)
      in_comment = 0
      continue
    }
    # An inline code span (single backtick run) makes everything up to its
    # matching closing run literal text, including a <!-- inside it.
    b = index(line, "`")
    s = index(line, "<!--")
    if (b > 0 && (s == 0 || b < s)) {
      blen = 0
      while (substr(line, b + blen, 1) == "`") blen++
      bt = substr(line, b, blen)
      rem = substr(line, b + blen)
      ci = index(rem, bt)
      if (ci == 0) {
        # No matching closing run: the backticks are plain text, not a span.
        out = out substr(line, 1, b + blen - 1)
        line = substr(line, b + blen)
        continue
      }
      cs = b + blen + ci - 1
      ce = cs + blen - 1
      out = out substr(line, 1, ce)
      line = substr(line, ce + 1)
      continue
    }
    if (s == 0) return out line
    out = out substr(line, 1, s - 1)
    line = substr(line, s + 4)
    in_comment = 1
  }
}

function is_na_phrase(low, p,    n, c, rest) {
  n = length(p)
  if (substr(low, 1, n) != p) return 0
  if (length(low) == n) return 1
  c = substr(low, n + 1, 1)
  if (c ~ /[a-z0-9_]/) return 0
  rest = substr(low, n + 2)
  if (rest ~ /[a-z0-9]/) return 0
  if (rest ~ /[\200-\377]/) return 0
  return 1
}

function na_only(t,    low) {
  low = tolower(t)
  return is_na_phrase(low, "n/a") ||
         is_na_phrase(low, "na") ||
         is_na_phrase(low, "not applicable") ||
         is_na_phrase(low, "not run") ||
         is_na_phrase(low, "none")
}

function strip_emphasis(s) {
  # Inline Markdown emphasis around placeholder text must not make it count
  # as substantive content. Remove the common emphasis markers and re-trim.
  gsub(/\*\*/, "", s)
  gsub(/__/, "", s)
  gsub(/\*/, "", s)
  gsub(/_/, "", s)
  sub(/^[ \t]+/, "", s)
  sub(/[ \t]+$/, "", s)
  return s
}

function line_has_content(line,    t, plain, low, url) {
  t = line
  sub(/^[ \t]+/, "", t)
  if (match(t, /^[-*+][ \t]+/)) {
    t = substr(t, RLENGTH + 1)
    sub(/^\[[ xX]\][ \t]*/, "", t)
  } else if (match(t, /^[0-9]+[.)][ \t]+/)) {
    t = substr(t, RLENGTH + 1)
  } else if (substr(t, 1, 1) == ">") {
    t = substr(t, 2)
    sub(/^[ \t]*/, "", t)
  }
  sub(/^[ \t]+/, "", t)
  sub(/[ \t]+$/, "", t)
  if (t == "") return 0
  if (t ~ /^#{1,6}[ \t]/) return 0
  plain = strip_emphasis(t)
  if (plain == "") return 0
  if (plain !~ /[A-Za-z0-9]/ && plain !~ /[\200-\377]/) return 0
  low = tolower(plain)
  url = (low ~ /^<https?:\/\/[^<> \t]+>$/)
  if (toupper(plain) ~ /^(TODO|TBD|PLACEHOLDER)([^A-Za-z0-9_]|$)/) return 0
  if (plain ~ /^<[^>]+>$/ && !url) return 0
  if (na_only(plain)) return 0
  return 1
}

BEGIN {
  req[1] = "summary";              label[1] = "Summary"
  req[2] = "related issues";       label[2] = "Related issues"
  req[3] = "verification";         label[3] = "Verification"
  req[4] = "risks / rollout";      label[4] = "Risks / rollout"
  fence = ""
  fence_len = 0
  current = ""
  in_comment = 0
}

{
  line = $0
  sub(/\r$/, "", line)

  # Inside a fenced code block, Markdown treats everything (including <!--)
  # as literal text; only a matching closing fence ends the block.
  if (fence != "") {
    s = line
    sp = 0
    while (sp < 3 && substr(s, 1, 1) == " ") {
      s = substr(s, 2)
      sp++
    }
    ch = substr(s, 1, 1)
    n = 0
    if (ch == "`" || ch == "~") {
      while (substr(s, n + 1, 1) == ch) n++
    }
    rest = substr(s, n + 1)
    if (n >= fence_len && ch == fence && rest ~ /^[ \t]*$/) {
      fence = ""
      fence_len = 0
      next
    }
    if (current != "" && line_has_content(line)) good[current] = 1
    next
  }

  line = strip_comments(line)

  s = line
  sp = 0
  while (sp < 3 && substr(s, 1, 1) == " ") {
    s = substr(s, 2)
    sp++
  }

  if (substr(s, 1, 3) == "```" || substr(s, 1, 3) == "~~~") {
    ch = substr(s, 1, 1)
    n = 0
    while (substr(s, n + 1, 1) == ch) n++
    fence = ch
    fence_len = n
    next
  }
  if (fence == "" && substr(s, 1, 1) == "#") {
    n = 0
    while (substr(s, n + 1, 1) == "#") n++
    if (n >= 1 && n <= 6 && substr(s, n + 1, 1) ~ /[ \t]/) {
      if (n <= 2) {
        text = substr(s, n + 1)
        sub(/^[ \t]+/, "", text)
        sub(/[ \t]+$/, "", text)
        sub(/#+$/, "", text)
        sub(/[ \t]+$/, "", text)
        if (length(text) > 0) {
          name = tolower(text)
          gsub(/[ \t]*\/[ \t]*/, " / ", name)
          current = name
          seen[name] = 1
        }
        next
      } else {
        if (current != "") {
          if (line_has_content(line)) good[current] = 1
        }
        next
      }
    }
  }

  if (current != "") {
    if (line_has_content(line)) good[current] = 1
  }
}

END {
  errors = 0
  for (i = 1; i <= 4; i++) {
    key = req[i]
    if (!(key in seen)) {
      print "Missing section: " label[i] > "/dev/stderr"
      errors++
    } else if (!(key in good)) {
      print "Empty or placeholder-only section: " label[i] > "/dev/stderr"
      errors++
    }
  }
  if (errors > 0) {
    print "Use .github/pull_request_template.md; add author content or N/A / not-run with a reason." > "/dev/stderr"
    exit 1
  }
}
' "$T/body"
echo "PR description is valid."
