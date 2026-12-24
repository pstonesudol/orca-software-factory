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
# Tabs in leading indentation count as columns at tab stops of 4.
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

function indent_width(s,   i, n, c, w) {
  w = 0
  n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c == " ") {
      w++
    } else if (c == "\t") {
      w += 4 - (w % 4)
    } else {
      break
    }
  }
  return w
}

function marker_width(t,   m) {
  if (match(t, /^[-*+][ \t]/)) return RLENGTH
  if (match(t, /^[0-9]+[.)][ \t]/)) return RLENGTH
  return 0
}

function is_table_delimiter(s,   lead, t, n, i, cell, cells) {
  match(s, /^[ \t]*/)
  lead = RLENGTH
  if (lead > 3) return 0
  t = substr(s, lead + 1)
  sub(/[ \t]+$/, "", t)
  if (index(t, "|") == 0) return 0
  sub(/^\|/, "", t)
  sub(/\|$/, "", t)
  n = split(t, cells, "|")
  if (n == 0) return 0
  for (i = 1; i <= n; i++) {
    cell = cells[i]
    gsub(/[ \t]/, "", cell)
    if (cell !~ /^:?-+:?$/) return 0
  }
  return 1
}

function dequote(t,   m) {
  m = t
  while (match(m, /^[ \t]{0,3}> ?/)) m = substr(m, RSTART + RLENGTH)
  return m
}

function quote_depth(s,   n) {
  n = 0
  while (match(s, /^[ \t]{0,3}> ?/)) {
    s = substr(s, RSTART + RLENGTH)
    n++
  }
  return n
}

function line_quote_depth(s,   t, n) {
  n = 0
  t = s
  while (1) {
    if (match(t, /^[ \t]{0,3}> ?/)) {
      t = substr(t, RSTART + RLENGTH)
      n++
      continue
    }
    if (match(t, /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/)) {
      t = substr(t, RSTART + RLENGTH)
      continue
    }
    break
  }
  return n
}

function fence_scan(s, base,   t, lead, lead_cols, ch, n) {
  t = dequote(s)
  if (match(t, /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/)) {
    t = substr(t, RSTART + RLENGTH)
    t = dequote(t)
  }
  match(t, /^[ \t]*/)
  lead = RLENGTH
  lead_cols = indent_width(t)
  if (lead_cols > base + 3) return 0
  t = substr(t, lead + 1)
  ch = substr(t, 1, 1)
  if (ch != "`" && ch != "~") return 0
  n = 0
  while (substr(t, 1, 1) == ch) {
    n++
    t = substr(t, 2)
  }
  if (n < 3) return 0
  FCH = ch
  FLEN = n
  FREST = t
  return 1
}

function fence_close_scan(s, base,   t, lead, lead_cols, ch, n) {
  t = dequote(s)
  match(t, /^[ \t]*/)
  lead = RLENGTH
  lead_cols = indent_width(t)
  if (lead_cols > base + 3) return 0
  t = substr(t, lead + 1)
  ch = substr(t, 1, 1)
  if (ch != "`" && ch != "~") return 0
  n = 0
  while (substr(t, 1, 1) == ch) {
    n++
    t = substr(t, 2)
  }
  if (n < 3) return 0
  FCH = ch
  FLEN = n
  FREST = t
  return 1
}

function strip_quotes(s, n,   i, t) {
  t = s
  for (i = 0; i < n; i++) {
    if (match(t, /^[ \t]{0,3}> ?/)) t = substr(t, RSTART + RLENGTH)
  }
  return t
}

function list_container_ended(s, min_ind, qdepth,   t) {
  if (s ~ /^[ \t]*$/) return 0
  t = strip_quotes(s, qdepth)
  if (t ~ /^[ \t]*$/) return 0
  return indent_width(t) < min_ind
}

function is_html(t) {
  if (substr(t, 1, 1) != "<") return 0
  if (substr(t, 1, 4) == "<!--") return 1
  if (substr(t, 1, 2) == "<!" || substr(t, 1, 2) == "<?") return 1
  if (substr(t, 1, 2) == "</" && substr(t, 3, 1) ~ /[a-z]/) return 1
  if (substr(t, 2, 1) ~ /[a-z]/) return 1
  return 0
}

function raw_block_tag(t,   low) {
  low = tolower(t)
  if (low ~ /^<pre[ \t>]/ || low == "<pre") return "pre"
  if (low ~ /^<script[ \t>]/ || low == "<script") return "script"
  if (low ~ /^<style[ \t>]/ || low == "<style") return "style"
  if (low ~ /^<textarea[ \t>]/ || low == "<textarea") return "textarea"
  return ""
}

function has_raw_block_end(s, tag,   low) {
  low = tolower(s)
  return index(low, "</" tag) > 0
}

function unsafe_start(s) {
  if (s ~ /^#{1,6}([ \t]|$)/) return 1
  if (substr(s, 1, 1) == ">" || substr(s, 1, 1) == "|") return 1
  if (s ~ /^([-*+]|[0-9]+[.)])[ \t]/ || s ~ /^([-*+]|[0-9]+[.)])$/) return 1
  if (s ~ /^(```|~~~)/) return 1
  if (s ~ /^\[[^][]*\]:/) return 1
  if (is_html(s)) return 1
  if (length(s) >= 3 && s ~ /^[-*_][-*_ \t]*$/) return 1
  return 0
}

function line_starts_block(s,   t) {
  t = dequote(s)
  if (t ~ /^[ \t]*$/) return 1
  if (t ~ /^[ \t]*#{1,6}([ \t]|$)/) return 1
  if (t ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/) return 1
  if (t ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]*$/) return 1
  if (is_rule(t)) return 1
  if (is_html(t)) return 1
  if (t ~ /^[ \t]*\[[^][]*\]:/) return 1
  if (fence_scan(s, 0)) return 1
  return 0
}

function has_code_close(s, from, want,   len, i, run) {
  len = length(s)
  i = from
  while (i <= len) {
    if (substr(s, i, 1) != "`") {
      i++
      continue
    }
    run = 0
    while (i + run <= len && substr(s, i + run, 1) == "`") run++
    if (run == want) return 1
    i += run
  }
  return 0
}

function has_paragraph_code_close(content, from, want,   ln, raw, t) {
  if (has_code_close(content, from, want)) return 1
  for (ln = cur_fnr + 1; ln <= file_lines; ln++) {
    raw = FL[ln]
    if (line_starts_block(raw)) return 0
    t = dequote(raw)
    if (has_code_close(t, 1, want)) return 1
  }
  return 0
}

function split_prose(content, out,   len, i, c, in_code, code_len, depth, start, n, j, k, tok, core, lead, skip, end, q, allow, run, nextc) {
  len = length(content)
  in_code = span_code
  code_len = span_len
  depth = 0
  start = 1
  n = 0
  for (i = 1; i <= len; i++) {
    c = substr(content, i, 1)
    if (!in_code && c == "\\" && i < len) {
      nextc = substr(content, i + 1, 1)
      if (nextc == "\\" || nextc == "`" || index("*_{}[]()#+-.!", nextc) > 0) {
        i++
        continue
      }
    }
    if (c == "`") {
      run = 1
      while (i + run <= len && substr(content, i + run, 1) == "`") run++
      if (!in_code) {
        if (has_paragraph_code_close(content, i + run, run)) {
          in_code = 1
          code_len = run
        }
      } else if (run == code_len) {
        in_code = 0
        code_len = 0
      }
      i += run - 1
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
    if (!in_code && (c == "." || c == "!" || c == "?") && i + 2 <= len) {
      allow = (depth == 0)
      if (!allow) {
        q = i + 1
        while (q <= len && substr(content, q, 1) ~ /[*_"']/) q++
        if (substr(content, q, 1) == ")") allow = 1
      }
      if (!allow) continue
      skip = 0
      if (c == ".") {
        j = i - 1
        while (j >= 1 && substr(content, j, 1) !~ /[ \t]/) j--
        tok = substr(content, j + 1, i - j - 1)
        core = tok
        lead = substr(core, 1, 1)
        while (lead == "(" || lead == "[" || lead == "\"" || lead == "'" || lead == "*" || lead == "_") {
          core = substr(core, 2)
          lead = substr(core, 1, 1)
        }
        if (core == "e.g" || core == "i.e" || core == "etc" || core == "vs" || core == "cf" || core == "approx" || core == "No") skip = 1
      }
      j = i + 1
      while (j <= len && substr(content, j, 1) ~ /[]*_"')]/) j++
      k = j
      while (k <= len && substr(content, k, 1) ~ /[ \t]/) k++
      if (!skip && k > j && k <= len) {
        n++
        end = j - 1
        out[n] = substr(content, start, end - start + 1)
        start = k
      }
    }
  }
  n++
  out[n] = substr(content, start)
  span_code = in_code
  span_len = code_len
  return n
}

function emit_tail_prose(raw, endpos, tail,   content, prefix_text, n, out, k, line) {
  content = tail
  sub(/^[ \t]+/, "", content)
  if (content == "") {
    in_paragraph = 0
    if (mode == "write") print raw
    return
  }
  n = split_prose(content, out)
  prefix_text = substr(raw, 1, endpos)
  if (mode == "check") {
    if (n > 1) {
      printf "%s:%d: line holds %d sentences (one sentence per line required)\n", cur_file, cur_fnr, n
      bad = 1
    }
    in_paragraph = 1
    return
  }
  if (n == 1) {
    in_paragraph = 1
    print raw
    return
  }
  line = prefix_text " " out[1]
  for (k = 2; k <= n; k++) {
    if (unsafe_start(out[k])) {
      line = line " " out[k]
    } else {
      print line
      line = out[k]
    }
  }
  print line
  in_paragraph = 1
}

function handle_line(raw,   dq, dqlead, dqrest, list_item, lead_cols, item_mlen, mlen, indent, rest, base, cont_base, content, first_prefix, cont_prefix, n, line, k, rb, fence_container, qdepth, lazy_cont, html_check, cpos, epos, tail) {
  if (in_fence) {
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (quote_depth(raw) < fence_quote) {
      in_fence = 0
    } else if (fence_list_ind > 0 && list_container_ended(raw, fence_list_ind, fence_list_quote)) {
      in_fence = 0
    } else {
      if (quote_depth(raw) == fence_quote && fence_close_scan(raw, fence_base) && FCH == fence_ch && FLEN >= fence_len && FREST ~ /^[ \t]*$/) in_fence = 0
      if (mode == "write") print raw
      return
    }
  }

  if (in_raw_block) {
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (has_raw_block_end(raw, raw_block_name)) in_raw_block = 0
    if (mode == "write") print raw
    return
  }

  if (in_html_comment) {
    in_paragraph = 0
    span_code = 0
    span_len = 0
    cpos = index(raw, "-->")
    if (cpos > 0) {
      in_html_comment = 0
      tail = substr(raw, cpos + 3)
      if (tail ~ /[^ \t]/) {
        emit_tail_prose(raw, cpos + 2, tail)
        return
      }
    }
    if (mode == "write") print raw
    return
  }

  dq = dequote(raw)
  match(dq, /^[ \t]*/)
  dqlead = RLENGTH
  dqrest = substr(dq, dqlead + 1)

  if (dqrest == "") {
    in_table = 0
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (mode == "write") print raw
    return
  }

  if (in_table) {
    if (quote_depth(raw) == table_quote && index(dqrest, "|") > 0 && substr(dqrest, 1, 4) != "<!--") {
      in_paragraph = 0
      span_code = 0
      span_len = 0
      if (mode == "write") print raw
      return
    }
    in_table = 0
    table_quote = 0
  }

  lead_cols = indent_width(dq)
  item_mlen = marker_width(dqrest)
  list_item = (item_mlen > 0)
  qdepth = quote_depth(raw)

  while (list_depth > 0 && (lead_cols < list_ind[list_depth] || list_quote[list_depth] > qdepth)) list_depth--

  lazy_cont = 0
  if (list_depth > 0) {
    if (lead_cols >= list_ind[list_depth] + 4) {
      if (!in_paragraph) {
        span_code = 0
        span_len = 0
        if (mode == "write") print raw
        return
      }
      lazy_cont = 1
    }
  } else if (lead_cols >= 4) {
    if (!in_paragraph) {
      span_code = 0
      span_len = 0
      if (mode == "write") print raw
      return
    }
    lazy_cont = 1
  }

  if (list_item) {
    list_depth++
    list_ind[list_depth] = lead_cols + item_mlen
    list_quote[list_depth] = qdepth
    span_code = 0
    span_len = 0
  }

  fence_container = (list_depth > 0 ? list_ind[list_depth] : 0)
  if (!lazy_cont && span_code) {
    html_check = dqrest
    if (item_mlen > 0) {
      html_check = substr(dqrest, item_mlen + 1)
      sub(/^[ \t]+/, "", html_check)
    }
    if (substr(dqrest, 1, 4) == "<!--" || dqrest ~ /^#{1,6}([ \t]|$)/ || is_html(dqrest) || is_html(html_check) || dqrest ~ /^\[[^][]*\]:/ || is_rule(dqrest) || fence_scan(raw, fence_container)) {
      span_code = 0
      span_len = 0
    }
  }

  if (!lazy_cont && !span_code && substr(dqrest, 1, 4) == "<!--") {
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (index(dqrest, "-->") == 0) {
      in_html_comment = 1
      if (mode == "write") print raw
      return
    }
    epos = index(raw, "-->")
    if (epos > 0) {
      tail = substr(raw, epos + 3)
      if (tail ~ /[^ \t]/) {
        emit_tail_prose(raw, epos + 2, tail)
        return
      }
    }
    if (mode == "write") print raw
    return
  }

  fence_container = (list_depth > 0 ? list_ind[list_depth] : 0)
  if (!lazy_cont && !span_code && fence_scan(raw, fence_container)) {
    in_fence = 1
    fence_ch = FCH
    fence_len = FLEN
    fence_base = fence_container
    fence_list_ind = fence_container
    fence_list_quote = (list_depth > 0 ? list_quote[list_depth] : 0)
    fence_quote = line_quote_depth(raw)
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (mode == "write") print raw
    return
  }

  html_check = dqrest
  if (item_mlen > 0) {
    html_check = substr(dqrest, item_mlen + 1)
    sub(/^[ \t]+/, "", html_check)
  }

  if (!lazy_cont && !span_code && (substr(dqrest, 1, 1) == "#" || substr(dqrest, 1, 1) == "|" || is_html(dqrest) || is_html(html_check) || dqrest ~ /^\[[^][]*\]:/ || is_rule(dqrest))) {
    if (is_html(html_check)) {
      rb = raw_block_tag(html_check)
      if (rb != "" && !has_raw_block_end(html_check, rb)) {
        in_raw_block = 1
        raw_block_name = rb
      }
    }
    in_paragraph = 0
    span_code = 0
    span_len = 0
    if (mode == "write") print raw
    return
  }

  match(raw, /^[ \t]*/)
  indent = substr(raw, 1, RLENGTH)
  rest = substr(raw, RLENGTH + 1)
  base = indent
  while (substr(rest, 1, 1) == ">") {
    if (substr(rest, 2, 1) == " ") {
      base = base "> "
      rest = substr(rest, 3)
    } else {
      base = base ">"
      rest = substr(rest, 2)
    }
  }
  cont_base = base

  mlen = marker_width(rest)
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
      printf "%s:%d: line holds %d sentences (one sentence per line required)\n", cur_file, cur_fnr, n
      bad = 1
    }
    if (length(raw) > limit) {
      printf "%s:%d: line is %d characters (limit %d)\n", cur_file, cur_fnr, length(raw), limit
      bad = 1
    }
    in_paragraph = 1
    return
  }

  line = first_prefix parts[1]
  for (k = 2; k <= n; k++) {
    if (unsafe_start(parts[k])) {
      line = line " " parts[k]
    } else {
      print line
      line = cont_prefix parts[k]
    }
  }
  print line
  in_paragraph = 1
}

BEGIN {
  in_fence = 0
  fence_quote = 0
  fence_list_ind = 0
  fence_list_quote = 0
  in_table = 0
  table_quote = 0
  in_raw_block = 0
  in_html_comment = 0
  in_paragraph = 0
  span_code = 0
  span_len = 0
  list_depth = 0
  have_pending = 0
  bad = 0
  file_lines = 0
  while ((getline file_line < ARGV[1]) > 0) {
    file_lines++
    FL[file_lines] = file_line
  }
  close(ARGV[1])
}

{
  raw = $0
  if (have_pending) {
    if (!in_fence && is_table_delimiter(dequote(raw))) {
      pdq = dequote(pending_raw)
      match(pdq, /^[ \t]*/)
      plead = RLENGTH
      if (plead <= 3 && index(pdq, "|") > 0 && substr(pdq, plead + 1, 1) != "#" && !fence_scan(pending_raw, (list_depth > 0 ? list_ind[list_depth] : 0)) && quote_depth(raw) == quote_depth(pending_raw)) {
        if (mode == "write") {
          print pending_raw
          print raw
        }
        in_table = 1
        table_quote = quote_depth(pending_raw)
        in_paragraph = 0
        span_code = 0
        span_len = 0
        have_pending = 0
        next
      }
    }
    cur_file = pending_file
    cur_fnr = pending_nr
    handle_line(pending_raw)
  }
  pending_raw = raw
  pending_nr = FNR
  pending_file = source_name
  have_pending = 1
}

END {
  if (have_pending) {
    cur_file = pending_file
    cur_fnr = pending_nr
    handle_line(pending_raw)
  }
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
    case "$f" in
      /*) awk_file=$f ;;
      *) awk_file="./$f" ;;
    esac
    if ! awk -v mode=check -v limit="$LIMIT" -v source_name="$f" -f "$program" "$awk_file"; then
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
  case "$f" in
    /*) awk_file=$f ;;
    *) awk_file="./$f" ;;
  esac
  awk -v mode=write -v limit="$LIMIT" -v source_name="$f" -f "$program" "$awk_file" > "$tmp"
  if ! cmp -s "$tmp" "$f"; then
    cat "$tmp" > "$f"
  fi
done
