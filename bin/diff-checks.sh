#!/bin/bash
# diff-checks.sh: diff fingerprint and base-window hunk-position checks shared by bin/merge.sh, sourced by it and
# directly unit-tested by tests/merge-suite.sh.

# diff_fingerprints DIFF_FILE: sets PATCH_ID to git patch-id --verbatim of DIFF_FILE (which ignores line numbers by
# design) and PATCH_SHAPE to a structural fingerprint of the same diff: its changed file paths, hunk count and order,
# section context (the numeric line ranges in @@ headers are ignored so base-only renumbering does not change it), any
# "old mode"/"new mode" header lines for an existing file's mode change and any "new file mode" header line for a newly
# added file's mode (confirmed live: git patch-id --verbatim changes value when any of those lines is added, removed or
# changed, since it hashes every line of the diff text verbatim including them; they are kept in PATCH_SHAPE too so a
# mode-only change is never carried solely on a PATCH_ID collision). Returns 1 and leaves them empty if the diff is
# empty or has no patch id.
diff_fingerprints() {
  local f=$1
  PATCH_ID=""; PATCH_SHAPE=""
  PATCH_ID=$(git patch-id --verbatim < "$f" 2>/dev/null | cut -d' ' -f1)
  [ -n "$PATCH_ID" ] || return 1
  PATCH_SHAPE=$(awk '
    /^diff --git / { print; next }
    /^(old mode |new mode |new file mode )/ { print; next }
    /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ {
      sub(/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/, "@@ HUNK @@")
      print
    }' "$f" | shasum -a 256 | cut -c1-16)
  [ -n "$PATCH_SHAPE" ]
}
# raw_hunk_hash DIFF_FILE: hash of the unnormalized @@ hunk headers (line numbers and section context included).
raw_hunk_hash() { awk '/^@@ / { print }' "$1" | shasum -a 256 | cut -c1-16; }
# hunk_positions_ok OLD_DIFF NEW_DIFF BASE_FILES BASE_DIFF: for every file the PR diff touches, remap its raw @@ line
# ranges in hunk order through the base's own edits between OLD_MB and NEW_MB. This always happens, even when the old
# and new raw hunk headers are identical: a base insertion before the approved hunk can shift it while a later PR edit
# lands on the newly inserted content back at the original coordinates. If any raw header changed, the exact file path
# must appear in BASE_FILES (the base branch's own changed files between OLD_MB and NEW_MB) and every hunk's
# OLD_MB-relative "-a" start line, remapped through BASE_DIFF's own hunks for that file, must equal the corresponding
# hunk's actual NEW_MB-relative "-a" start line in NEW_DIFF. Remapping walks the base's hunks in increasing old_start
# order: every hunk entirely before L (old_start + old_count <= L) accumulates new_count - old_count, a base hunk whose
# old range contains L (old_start <= L < old_start + old_count) is an overlap and is never explained, and hunks at or
# after L do not apply.
# Exit 0 every shifted hunk is explained, 1 a file or hunk is not explained (or new files appear that base did not
# touch), 3 BASE_DIFF could not be parsed (caller treats it as an API/unknown error, never a match).
hunk_positions_ok() { # OLD_DIFF NEW_DIFF BASE_FILES BASE_DIFF
  awk -v oldf="$1" -v newf="$2" -v basef="$3" -v based="$4" '
    function file_of(line) { sub(/^diff --git a\/.* b\//, "", line); return line }
    function parse_hunk_header(line, out,    s, parts, n, a, b, c) {
      if (line !~ /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/) return 0
      s = line
      sub(/^@@ -/, "", s)
      sub(/ @@.*/, "", s)
      n = split(s, parts, " ")
      if (n != 2) return 0
      if (split(parts[1], a, ",") < 1 || a[1] == "") return 0
      if (substr(parts[2], 1, 1) != "+") return 0
      b = substr(parts[2], 2)
      if (b == "") return 0
      if (split(b, c, ",") < 1 || c[1] == "") return 0
      out[1] = a[1] + 0
      out[2] = (a[2] == "" ? 1 : a[2] + 0)
      out[3] = c[1] + 0
      out[4] = (c[2] == "" ? 1 : c[2] + 0)
      return 1
    }
    # remap_line RETURNS L remapped from OLD_MB to NEW_MB through the base hunks of file f in increasing old_start order, or
    # -1 when L falls inside one of the base edits (overlap: not a clean, provably-safe base-only shift).
    function remap_line(f, L,    j, k, os, oc, ns, nc, offset) {
      offset = 0
      for (j = 1; j <= bhc[f] + 0; j++) {
        k = border[f, j]
        os = b_os[f, k]; oc = b_oc[f, k]
        ns = b_ns[f, k]; nc = b_nc[f, k]
        if (os + oc <= L) { offset += (nc - oc); continue }
        if (os <= L && L < os + oc) return -1
      }
      return L + offset
    }
    FILENAME == basef { base[$0] = 1; next }
    FILENAME == based {
      if ($0 ~ /^diff --git /) { cur = file_of($0); based_header = 1; next }
      if ($0 ~ /^@@ /) {
        if (cur == "" || !parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++bhc[cur]
        b_os[cur, k] = hh[1]; b_oc[cur, k] = hh[2]; b_ns[cur, k] = hh[3]; b_nc[cur, k] = hh[4]
        next
      }
      if ($0 != "" && based_header == 0) parseerr = 1
      next
    }
    FILENAME == oldf {
      if ($0 ~ /^diff --git /) { cur = file_of($0); oldseen[cur] = 1; if (!(cur in oldseq)) oldseq[cur] = ""; next }
      if ($0 ~ /^@@ /) {
        h = $0; sub(/^@@ /, "", h); sub(/ @@.*/, "", h); oldseq[cur] = oldseq[cur] h ";"
        if (!parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++ohc[cur]; o_hs[cur, k] = hh[1]
        next
      }
      next
    }
    FILENAME == newf {
      if ($0 ~ /^diff --git /) { cur = file_of($0); newseen[cur] = 1; if (!(cur in newseq)) newseq[cur] = ""; next }
      if ($0 ~ /^@@ /) {
        h = $0; sub(/^@@ /, "", h); sub(/ @@.*/, "", h); newseq[cur] = newseq[cur] h ";"
        if (!parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++nhc[cur]; n_hs[cur, k] = hh[1]
        next
      }
      next
    }
    END {
      if (parseerr) exit 3
      bad = 0
      for (f in oldseen) {
        if (oldseq[f] != newseq[f] && !(f in base)) { bad = 1; continue }
        nb = bhc[f] + 0
        for (i = 1; i <= nb; i++) border[f, i] = i
        for (i = 2; i <= nb; i++) {
          v = border[f, i]; j = i - 1
          while (j >= 1 && b_os[f, border[f, j]] > b_os[f, v]) { border[f, j+1] = border[f, j]; j-- }
          border[f, j+1] = v
        }
        no = ohc[f] + 0
        for (i = 1; i <= no; i++) {
          if (i > nhc[f] + 0) { bad = 1; break }
          L = o_hs[f, i]
          mapped = remap_line(f, L)
          if (mapped < 0 || mapped != n_hs[f, i]) { bad = 1; break }
        }
      }
      for (f in newseen) if (!(f in oldseen) && !(f in base)) bad = 1
      exit bad
    }' "$1" "$2" "$3" "$4"
}
