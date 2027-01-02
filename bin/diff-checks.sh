#!/bin/bash
# diff-checks.sh: diff fingerprint and base-window hunk-position checks shared by bin/merge.sh, sourced by it and
# directly unit-tested by tests/merge-diff-suite.sh.

# diff_fingerprints DIFF_FILE: sets PATCH_ID to git patch-id --verbatim of DIFF_FILE (which ignores line numbers by
# design) and PATCH_SHAPE to a structural fingerprint of the same diff: its changed file paths, hunk count and order,
# any "old mode"/"new mode" header lines for an existing file's mode change and any "new file mode" header line for a newly
# added file's mode (confirmed live: git patch-id --verbatim changes value when any of those lines is added, removed or
# changed, since it hashes every line of the diff text verbatim including them; they are kept in PATCH_SHAPE too so a
# mode-only change is never carried solely on a PATCH_ID collision). Hunk headers are normalized to a fixed token:
# numeric line ranges are ignored so base-only renumbering does not change it, and section context is ignored too because
# it is base-branch text above the hunk that a base-only update can legitimately change (PR 74: the base rewrote a
# README line above the PR's hunk, changing the section text in the @@ header while the PR's own change was identical);
# hunk positions are proven separately by hunk_positions_ok. Returns 1 and leaves them empty if the diff is empty or has
# no patch id.
diff_fingerprints() {
  local f=$1
  PATCH_ID=""; PATCH_SHAPE=""
  PATCH_ID=$(git patch-id --verbatim < "$f" 2>/dev/null | cut -d' ' -f1)
  [ -n "$PATCH_ID" ] || return 1
  PATCH_SHAPE=$(awk '
    /^diff --git / { print; next }
    /^(old mode |new mode |new file mode )/ { print; next }
    /^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/ { print "@@ HUNK @@"; next }' "$f" | shasum -a 256 | cut -c1-16)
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
# order using each base hunk's actually edited old-line span from its body (not its whole header range, so leading and
# trailing unchanged context lines no longer cause a false overlap): an edit on an old line uses that line, an insertion
# uses the gap just before the old line it precedes. A hunk wholly before L (its last edit is before L) accumulates
# new_count - old_count; a hunk whose edited span contains L is an unexplained overlap and returns -1; hunks wholly
# after L do not apply. A base hunk whose body old/new line counts do not match its header (a malformed or truncated
# hunk) is never trusted: its whole header old range plus any parsed edits is treated as edited, conservatively voiding
# any overlap. A file or hunk that is not explained prints a short reason line on stdout (captured by base_only_carry_ok
# as CARRY_REASON).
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
    # finish_hunk closes the base hunk currently being read and records its edited old-line span in doubled coordinates
    # (deletion or context-free edit on old line x is 2*x; insertion before old line p is 2*p - 1).
    function finish_hunk() {
      if (!h_active) return
      if (h_bo != b_oc[cur, k] || h_bn != b_nc[cur, k]) b_bad[cur, k] = 1
      if (h_has) { b_has_edit[cur, k] = 1; b_emin[cur, k] = h_min; b_emax[cur, k] = h_max }
      h_active = 0
    }
    # remap_line RETURNS L remapped from OLD_MB to NEW_MB through the base hunks of file f in increasing old_start order, or
    # -1 when L falls inside one of the base edits (overlap: not a clean, provably-safe base-only shift).
    function remap_line(f, L,    j, k, os, oc, ns, nc, offset, lo, hi, L2) {
      offset = 0
      L2 = 2 * L
      for (j = 1; j <= bhc[f] + 0; j++) {
        k = border[f, j]
        os = b_os[f, k]; oc = b_oc[f, k]
        ns = b_ns[f, k]; nc = b_nc[f, k]
        if (b_bad[f, k]) {
          # Malformed or truncated body: conservatively use the whole header old range plus any parsed edit span.
          if (oc <= 0) { lo = 2 * os - 1; hi = 2 * os - 1 }
          else { lo = 2 * os; hi = 2 * (os + oc - 1) }
          if (b_has_edit[f, k]) {
            if (b_emin[f, k] < lo) lo = b_emin[f, k]
            if (b_emax[f, k] > hi) hi = b_emax[f, k]
          }
        } else if (!b_has_edit[f, k]) {
          # A hunk with no edits: nothing shifts, but never let its header range count as explained.
          if (oc <= 0) { lo = 2 * os - 1; hi = 2 * os - 1 }
          else { lo = 2 * os; hi = 2 * (os + oc - 1) }
        } else {
          lo = b_emin[f, k]; hi = b_emax[f, k]
        }
        if (hi < L2) { offset += (nc - oc); continue }
        if (lo <= L2 && L2 <= hi) return -1
      }
      return L + offset
    }
    FILENAME == basef { base[$0] = 1; next }
    FILENAME == based {
      if ($0 ~ /^diff --git /) {
        finish_hunk()
        cur = file_of($0); based_header = 1; in_hunk = 0; next
      }
      if ($0 ~ /^@@ /) {
        finish_hunk()
        if (cur == "" || !parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++bhc[cur]
        b_os[cur, k] = hh[1]; b_oc[cur, k] = hh[2]; b_ns[cur, k] = hh[3]; b_nc[cur, k] = hh[4]
        h_active = 1; in_hunk = 1; h_bo = 0; h_bn = 0; h_has = 0; h_min = 0; h_max = 0; cur_old = hh[1]
        next
      }
      if (in_hunk) {
        if ($0 ~ /^\\/) next
        c = substr($0, 1, 1)
        if (c == "+") {
          h_bn++
          poss = 2 * cur_old - 1
          if (!h_has || poss < h_min) h_min = poss
          if (!h_has || poss > h_max) h_max = poss
          h_has = 1
          next
        }
        if (c == "-") {
          h_bo++
          poss = 2 * cur_old
          if (!h_has || poss < h_min) h_min = poss
          if (!h_has || poss > h_max) h_max = poss
          h_has = 1
          cur_old++
          next
        }
        if (c == " " || $0 == "") { h_bo++; h_bn++; cur_old++; next }
        next
      }
      if ($0 != "" && based_header == 0) parseerr = 1
      next
    }
    FILENAME == oldf {
      if ($0 ~ /^diff --git /) {
        cur = file_of($0); oldseen[cur] = 1
        if (!(cur in oldseq)) { oldseq[cur] = ""; oldflist[++oldfn] = cur }
        next
      }
      if ($0 ~ /^@@ /) {
        h = $0; sub(/^@@ /, "", h); sub(/ @@.*/, "", h); oldseq[cur] = oldseq[cur] h ";"
        if (!parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++ohc[cur]; o_hs[cur, k] = hh[1]
        next
      }
      next
    }
    FILENAME == newf {
      if ($0 ~ /^diff --git /) {
        cur = file_of($0); newseen[cur] = 1
        if (!(cur in newseq)) { newseq[cur] = ""; newflist[++newfn] = cur }
        next
      }
      if ($0 ~ /^@@ /) {
        h = $0; sub(/^@@ /, "", h); sub(/ @@.*/, "", h); newseq[cur] = newseq[cur] h ";"
        if (!parse_hunk_header($0, hh)) { parseerr = 1; next }
        k = ++nhc[cur]; n_hs[cur, k] = hh[1]
        next
      }
      next
    }
    END {
      finish_hunk()
      if (parseerr) { print "base window diff could not be parsed"; exit 3 }
      bad = 0; reason = ""
      for (fi = 1; fi <= oldfn; fi++) {
        f = oldflist[fi]
        if (oldseq[f] != newseq[f] && !(f in base)) {
          bad = 1
          if (reason == "") reason = "base did not touch " f
          continue
        }
        nb = bhc[f] + 0
        for (i = 1; i <= nb; i++) border[f, i] = i
        for (i = 2; i <= nb; i++) {
          v = border[f, i]; j = i - 1
          while (j >= 1 && b_os[f, border[f, j]] > b_os[f, v]) { border[f, j+1] = border[f, j]; j-- }
          border[f, j+1] = v
        }
        no = ohc[f] + 0
        for (i = 1; i <= no; i++) {
          if (i > nhc[f] + 0) {
            bad = 1
            if (reason == "") reason = "hunk position not explained in " f
            break
          }
          L = o_hs[f, i]
          mapped = remap_line(f, L)
          if (mapped < 0 || mapped != n_hs[f, i]) {
            bad = 1
            if (reason == "") reason = "hunk position not explained in " f
            break
          }
        }
      }
      for (fi = 1; fi <= newfn; fi++) {
        f = newflist[fi]
        if (!(f in oldseen) && !(f in base)) {
          bad = 1
          if (reason == "") reason = "base did not touch " f
        }
      }
      if (bad && reason != "") print reason
      exit bad
    }' "$1" "$2" "$3" "$4"
}
# _git_clean_base_merge_readonly_tmp REPO_DIR: creates a throwaway bare git dir that alternates to REPO_DIR's objects
# and carries over its transport and authentication settings, so fetches and merge-tree writes stay out of the checkout.
# Prints the temp dir path on success; returns 1 (and cleans up) on failure.
_git_clean_base_merge_readonly_tmp() { # REPO_DIR
  local repo=$1 tmp objects base entry key val
  base=${TMP:-${TMPDIR:-/tmp}}; base=${base%/}
  if [ ! -d "$base" ] || [ ! -w "$base" ]; then base=${TMPDIR:-/tmp}; base=${base%/}; fi
  tmp=$(mktemp -d "$base/ofs-merge-proof.XXXXXX") || return 1
  objects=$(git -C "$repo" rev-parse --path-format=absolute --git-path objects 2>/dev/null) || { rm -rf "$tmp"; return 1; }
  if git init -q --bare "$tmp" >/dev/null 2>&1 \
     && printf '%s\n' "$objects" > "$tmp/objects/info/alternates" 2>/dev/null \
     && git -C "$repo" config --local --null --list > "$tmp/local-config" 2>/dev/null; then
    while IFS= read -r -d '' entry; do
      case "$entry" in
        *$'\n'*) key=${entry%%$'\n'*}; val=${entry#*$'\n'};;
        *) key=$entry; val=;;
      esac
      case "$key" in
        core.sshcommand|core.askpass|core.gitproxy|core.sshvariant|credential.*|http.*|url.*|remote.*.proxy|remote.*.proxyauthmethod|protocol.*)
          git --git-dir="$tmp" config --local --add "$key" "$val" >/dev/null 2>&1 || true;;
      esac
    done < "$tmp/local-config"
    rm -f "$tmp/local-config"
    printf '%s\n' "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}
# _git_clean_base_merge_fetch REPO_DIR TMP_GIT_DIR TARGET REFSPEC...: runs one quiet fetch in the throwaway git dir when
# TMP_GIT_DIR is set, otherwise in REPO_DIR (the real path).
_git_clean_base_merge_fetch() { # REPO_DIR TMP_GIT_DIR TARGET REFSPEC...
  local repo=$1 tmp=$2 target=$3
  shift 3
  if [ -n "$tmp" ]; then
    ( cd "$repo" 2>/dev/null && git --git-dir="$tmp" fetch -q --no-tags "$target" "$@" >/dev/null 2>&1 )
  else
    git -C "$repo" fetch -q --no-tags "$target" "$@" >/dev/null 2>&1
  fi
}
# _git_clean_base_merge_proof REPO_DIR REMOTE BASE_BRANCH OLD_HEAD NEW_HEAD [TMP_GIT_DIR]: the git proof shared by the
# real and read-only paths (see git_clean_base_merge_ok).
_git_clean_base_merge_proof() { # REPO_DIR REMOTE BASE_BRANCH OLD_HEAD NEW_HEAD [TMP_GIT_DIR]
  local repo=$1 remote=$2 base_branch=$3 old_head=$4 new_head=$5 tmp=${6:-}
  local base_ref="refs/remotes/$remote/$base_branch"
  local base_tip cur parsed p1 p2 tree commit_tree rc steps=0 h target
  local -a gread
  if [ -n "$tmp" ]; then
    gread=(git --git-dir="$tmp")
    target=$(git -C "$repo" remote get-url "$remote" 2>/dev/null) || return 1
  else
    gread=(git -C "$repo")
    target=$remote
  fi
  _git_clean_base_merge_fetch "$repo" "$tmp" "$target" "+refs/heads/$base_branch:$base_ref" || return 1
  base_tip=$("${gread[@]}" rev-parse --verify -q "$base_ref^{commit}" 2>/dev/null) || return 1
  [ -n "$base_tip" ] || return 1
  for h in "$new_head" "$old_head"; do
    if ! "${gread[@]}" cat-file -e "$h^{commit}" 2>/dev/null; then
      _git_clean_base_merge_fetch "$repo" "$tmp" "$target" "$h" || true
      "${gread[@]}" cat-file -e "$h^{commit}" 2>/dev/null || return 1
    fi
  done
  cur=$new_head
  while [ "$cur" != "$old_head" ]; do
    [ "$steps" -lt 50 ] || return 1
    parsed=$("${gread[@]}" rev-list --parents -n 1 "$cur" 2>/dev/null) || return 1
    # shellcheck disable=SC2086 # split the single rev-list line into commit and its parents
    set -- $parsed
    [ $# -eq 3 ] || return 1
    [ "$1" = "$cur" ] || return 1
    p1=$2; p2=$3
    "${gread[@]}" merge-base --is-ancestor "$p2" "$base_tip" >/dev/null 2>&1 || return 1
    tree=$("${gread[@]}" merge-tree --write-tree "$p1" "$p2" 2>/dev/null); rc=$?
    [ $rc -eq 0 ] || return 1
    tree=$(printf '%s\n' "$tree" | head -n 1 | tr -d ' \r\t')
    [ -n "$tree" ] || return 1
    commit_tree=$("${gread[@]}" rev-parse --verify -q "$cur^{tree}" 2>/dev/null) || return 1
    [ -n "$commit_tree" ] || return 1
    [ "$tree" = "$commit_tree" ] || return 1
    steps=$((steps+1))
    cur=$p1
  done
  [ "$steps" -ge 1 ]
}
# git_clean_base_merge_ok REPO_DIR REMOTE BASE_BRANCH OLD_HEAD NEW_HEAD [READ_ONLY] proves from real git objects that
# NEW_HEAD is only one or more clean, automatic merges of the base branch into OLD_HEAD, with no new code. Returns 0 only
# when every commit on the first-parent line from NEW_HEAD back to OLD_HEAD is a two-parent merge whose second parent is
# on the base branch, git merge-tree --write-tree reports no conflict for the two parents, and the tree git writes equals
# the tree the merge commit actually has. Every other result (mismatch, conflict, missing object, failed fetch, old git,
# unparsable output) returns 1; it never prints a decision word and never exits nonzero on a git failure. A dirty merge
# (hand-resolved conflict, extra edit, amend) fails because its tree differs from merge-tree's tree; a normal commit,
# rebase, force push or second parent off the base branch fails the two-parent/ancestry/walk rules. merge-tree
# --write-tree is the same mechanism merge_state_local in bin/lib.sh already relies on, including the rule that exit 2
# or higher (for example a git older than 2.38, which has no --write-tree) is unknown and never a match. A failed base
# fetch returns 1 (it never falls back to a stale tracking ref: if the base was force pushed, a commit removed from the
# base would still pass the ancestry test); a missing head gets a single fetch attempt, never retry, so a sweep never
# sleeps on every void. In the default real mode the fetches write objects and refs/remotes/<remote>/<base> plus
# FETCH_HEAD in the checkout, never the working tree or any local branch. With READ_ONLY=1 (used by clear-approval.sh
# --dry and other read-only callers) every fetch, read and merge-tree write runs in a throwaway bare git dir that
# alternates to the checkout's objects and carries its transport config, the way branch_is_merged in bin/lib.sh does,
# so the checkout's refs and object store stay untouched.
git_clean_base_merge_ok() { # REPO_DIR REMOTE BASE_BRANCH OLD_HEAD NEW_HEAD [READ_ONLY]
  local repo=$1 remote=$2 base_branch=$3 old_head=$4 new_head=$5 read_only=${6:-0}
  local tmp="" result
  [ -n "$repo" ] && [ -n "$remote" ] && [ -n "$base_branch" ] && [ -n "$old_head" ] && [ -n "$new_head" ] || return 1
  [[ "$old_head" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ "$new_head" =~ ^[0-9a-f]{40}$ ]] || return 1
  [ "$old_head" != "$new_head" ] || return 1
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || return 1
  if [ "$read_only" = 1 ]; then
    tmp=$(_git_clean_base_merge_readonly_tmp "$repo") || return 1
  fi
  if _git_clean_base_merge_proof "$repo" "$remote" "$base_branch" "$old_head" "$new_head" "$tmp"; then result=0; else result=1; fi
  [ -n "$tmp" ] && rm -rf "$tmp"
  return "$result"
}
