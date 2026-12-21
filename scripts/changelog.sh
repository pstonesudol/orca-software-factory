#!/bin/bash
# changelog.sh: combine per-ticket entry files in changelog.d into CHANGELOG.md.
# Usage:
#   scripts/changelog.sh build [--dry-run] [--version X.Y.Z] [--root DIR]
#   scripts/changelog.sh check [--root DIR]
# build validates every entry file, merges the entries into the ## [Unreleased] section of
# CHANGELOG.md (or into a new ## [X.Y.Z] - <UTC date> section with --version), and removes the
# entry files it used. --dry-run prints the unified diff and the files it would remove, and
# changes nothing. check validates the entry files only.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$HERE"
MODE=""
DRY_RUN=0
VERSION=""
WORK=""
TMP_OUT=""

usage() {
  sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
}
cleanup() {
  [ -n "$WORK" ] && rm -rf "$WORK"
  if [ -n "$TMP_OUT" ] && [ -e "$TMP_OUT" ]; then rm -f "$TMP_OUT"; fi
}
trap cleanup EXIT

bad_usage() { echo "changelog: $*" >&2; usage >&2; exit 1; }
fail() { echo "changelog: error: $*" >&2; exit 2; }

[ $# -ge 1 ] || bad_usage "missing command"
case "$1" in
  -h|--help) usage; exit 0;;
  build|check) MODE="$1"; shift;;
  *) bad_usage "unknown command: $1";;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --root)
      [ $# -ge 2 ] || bad_usage "--root needs a directory"
      ROOT="$2"; shift 2;;
    --version)
      [ "$MODE" = build ] || bad_usage "--version is only valid with build"
      [ $# -ge 2 ] || bad_usage "--version needs X.Y.Z"
      VERSION="$2"; shift 2;;
    --dry-run)
      [ "$MODE" = build ] || bad_usage "--dry-run is only valid with build"
      DRY_RUN=1; shift;;
    -h|--help) usage; exit 0;;
    *) bad_usage "unknown argument: $1";;
  esac
done
if [ -n "$VERSION" ] && [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  bad_usage "--version must be X.Y.Z"
fi

DIR="$ROOT/changelog.d"
TARGET="$ROOT/CHANGELOG.md"
[ -d "$ROOT" ] || fail "root directory not found: $ROOT"
[ -d "$DIR" ] || fail "changelog directory not found: $DIR"
[ -r "$DIR" ] || fail "cannot read $DIR"
[ -f "$TARGET" ] && [ -r "$TARGET" ] || fail "cannot read $TARGET"

shopt -s nullglob
files=()
for f in "$DIR"/*.md; do
  [ -f "$f" ] || continue
  b=${f##*/}
  [ "$b" = "README.md" ] && continue
  files+=("$b")
done
shopt -u nullglob

unreleased_has_content() {
  awk '
    /^## \[Unreleased\][ \t]*$/ { insec=1; next }
    insec && (/^## / || /^\[[^]]+\]:/) { exit }
    insec && !/^[ \t]*$/ { found=1; exit }
    END { exit(found ? 0 : 1) }
  ' "$TARGET"
}

if [ "${#files[@]}" -eq 0 ]; then
  if [ -z "$VERSION" ] || ! unreleased_has_content; then
    echo "no changelog entries"
    exit 0
  fi
fi

sorted=()
if [ "${#files[@]}" -gt 0 ]; then
  while IFS= read -r b; do
    [ -n "$b" ] && sorted+=("$DIR/$b")
  done < <(printf '%s\n' "${files[@]}" | LC_ALL=C sort -t- -k1,1 -k2,2n)
fi

validate_entry() {
  local f="$1" base="$2" line lineno=0 seen=0 heading="" bullets=0 sec
  if [[ ! "$base" =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+\.md$ ]]; then
    echo "changelog: malformed entry $base: file name must be <TICKET>.md" >&2
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    if [[ "$line" =~ ^[[:space:]]*$ ]]; then
      continue
    fi
    if [ "$seen" -eq 0 ]; then
      case "$line" in
        "### "*) ;;
        *) echo "changelog: malformed entry $base line $lineno: first non-blank line must be a ### <Section> heading" >&2; return 1;;
      esac
    fi
    case "$line" in
      "### "*)
        sec=${line#"### "}
        case "$sec" in
          Added|Changed|Deprecated|Removed|Fixed|Security) ;;
          *) echo "changelog: malformed entry $base line $lineno: unknown section: $sec" >&2; return 1;;
        esac
        if [ "$seen" -eq 1 ] && [ "$bullets" -eq 0 ]; then
          echo "changelog: malformed entry $base line $lineno: section $heading has no bullet" >&2
          return 1
        fi
        heading="$sec"
        seen=1
        bullets=0
        ;;
      "- "*)
        bullets=$((bullets + 1))
        ;;
      [[:space:]]*)
        if [ "$bullets" -eq 0 ]; then
          echo "changelog: malformed entry $base line $lineno: indented line before any bullet" >&2
          return 1
        fi
        ;;
      *)
        echo "changelog: malformed entry $base line $lineno: expected a ### section heading or - bullet" >&2
        return 1
        ;;
    esac
  done < "$f"
  if [ "$seen" -eq 0 ]; then
    echo "changelog: malformed entry $base: no ### section heading" >&2
    return 1
  fi
  if [ "$bullets" -eq 0 ]; then
    echo "changelog: malformed entry $base: section $heading has no bullet" >&2
    return 1
  fi
  return 0
}

if [ "${#sorted[@]}" -gt 0 ]; then
  for f in "${sorted[@]}"; do
    validate_entry "$f" "${f##*/}" || exit 1
  done
fi

if [ "$MODE" = check ]; then
  exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/ofs-changelog.XXXXXX") || fail "could not create a temp directory"
: > "$WORK/entries" || fail "could not write $WORK/entries"

if [ "${#sorted[@]}" -gt 0 ]; then
  for f in "${sorted[@]}"; do
    awk -v outdir="$WORK" '
      function isBlank(s) { return s ~ /^[ \t]*$/ }
      function flush(    i) {
        if (sec == "") return
        while (n > 0 && isBlank(buf[n])) n--
        for (i = 1; i <= n; i++) print buf[i] >> (outdir "/" sec)
        n = 0
      }
      /^### / {
        flush()
        sec = substr($0, 5)
        started = 0
        next
      }
      {
        if (sec == "") next
        if (isBlank($0)) {
          if (started) buf[++n] = $0
          next
        }
        started = 1
        buf[++n] = $0
      }
      END { flush() }
    ' "$f" || fail "could not read $f"
  done
fi
for sec in Added Changed Deprecated Removed Fixed Security; do
  [ -s "$WORK/$sec" ] || continue
  printf '### %s\n' "$sec" >> "$WORK/entries" || fail "could not write $WORK/entries"
  cat "$WORK/$sec" >> "$WORK/entries" || fail "could not write $WORK/entries"
done

if [ "$DRY_RUN" = 1 ]; then
  TMP_OUT="$WORK/CHANGELOG.md"
else
  TMP_OUT=$(mktemp "$ROOT/.CHANGELOG.md.XXXXXX") || fail "cannot write in $ROOT"
fi

TODAY=$(date -u +%Y-%m-%d)
if ! awk -v entfile="$WORK/entries" -v version="$VERSION" -v vdate="$TODAY" '
  function isBlank(s) { return s ~ /^[ \t]*$/ }
  function addLine(s) { out[++outN]=s }
  function emitNew(pos, nextIsBlank, hasNext,    j, name, i) {
    for (j=1; j<=newCount[pos]; j++) {
      name=newAt[pos, j]
      if (outN>0 && !isBlank(out[outN])) addLine("")
      addLine("### " name)
      addLine("")
      for (i=1; i<=cnt[name]; i++) addLine(ent[name, i])
      if (j<newCount[pos] || (hasNext && !nextIsBlank)) addLine("")
    }
  }
  BEGIN {
    secName[1]="Added"; secName[2]="Changed"; secName[3]="Deprecated"
    secName[4]="Removed"; secName[5]="Fixed"; secName[6]="Security"
    for (i=1; i<=6; i++) rank[secName[i]]=i
  }
  FILENAME == entfile {
    if ($0 ~ /^### /) {
      cur=substr($0,5)
      if (!seen[cur]) { seen[cur]=1; secs[++nsec]=cur }
      next
    }
    if (cur != "") {
      cnt[cur]++
      ent[cur, cnt[cur]]=$0
    }
    next
  }
  {
    cl[FNR]=$0
    n=FNR
  }
  END {
    if (n == 0) { print "changelog: error: CHANGELOG.md is empty" > "/dev/stderr"; exit 2 }
    u=0
    for (i=1; i<=n; i++) {
      if (cl[i] ~ /^## \[Unreleased\][ \t]*$/) { u=i; break }
    }
    if (u == 0) { print "changelog: error: no ## [Unreleased] heading in CHANGELOG.md" > "/dev/stderr"; exit 2 }
    end=n+1
    for (i=u+1; i<=n; i++) {
      if (cl[i] ~ /^## / || cl[i] ~ /^\[[^]]+\]:/) { end=i; break }
    }
    bodyEnd=end-1
    while (bodyEnd > u && isBlank(cl[bodyEnd])) bodyEnd--
    nh=0
    for (i=u+1; i<=bodyEnd; i++) {
      if (cl[i] ~ /^### /) { h[++nh]=i; bname[nh]=substr(cl[i],5) }
    }
    for (k=1; k<=nh; k++) {
      bnext[k]=(k<nh ? h[k+1] : bodyEnd+1)
      bend[k]=bnext[k]-1
      while (bend[k] > h[k] && isBlank(cl[bend[k]])) bend[k]--
      if (!(bname[k] in existing)) existing[bname[k]]=k
    }
    for (s=1; s<=6; s++) {
      name=secName[s]
      if (!seen[name] || (name in existing)) continue
      pos=nh+1
      for (k=1; k<=nh; k++) {
        r=((bname[k] in rank) ? rank[bname[k]] : 99)
        if (r > s) { pos=k; break }
      }
      newAt[pos, ++newCount[pos]]=name
    }
    for (i=1; i<=u; i++) addLine(cl[i])
    if (version != "") {
      addLine("")
      addLine("## [" version "] - " vdate)
      addLine("")
    }
    preEnd=(nh>0 ? h[1]-1 : bodyEnd)
    preStart=u+1
    if (version != "") {
      while (preStart <= preEnd && isBlank(cl[preStart])) preStart++
    }
    for (i=preStart; i<=preEnd; i++) addLine(cl[i])
    for (k=1; k<=nh; k++) {
      emitNew(k, 0, 1)
      start=h[k]
      name=bname[k]
      if (name in seen) {
        addLine(cl[start])
        if (bend[k] > start) {
          for (i=start+1; i<=bend[k]; i++) addLine(cl[i])
        } else {
          addLine("")
        }
        for (i=1; i<=cnt[name]; i++) addLine(ent[name, i])
        for (i=bend[k]+1; i<=bnext[k]-1; i++) addLine(cl[i])
      } else {
        for (i=start; i<=bnext[k]-1; i++) addLine(cl[i])
      }
    }
    if (bodyEnd+1 <= end-1) {
      emitNew(nh+1, isBlank(cl[bodyEnd+1]), 1)
    } else if (end <= n) {
      emitNew(nh+1, 0, 1)
    } else {
      emitNew(nh+1, 0, 0)
    }
    for (i=bodyEnd+1; i<=end-1; i++) addLine(cl[i])
    if (version != "" && end <= n && outN > 0 && !isBlank(out[outN])) addLine("")
    for (i=end; i<=n; i++) addLine(cl[i])
    for (i=1; i<=outN; i++) print out[i]
    exit 0
  }
' "$WORK/entries" "$TARGET" > "$TMP_OUT"; then
  rm -f "$TMP_OUT"
  fail "could not merge entries into $TARGET"
fi

if [ ! -s "$TMP_OUT" ]; then
  rm -f "$TMP_OUT"
  fail "merge produced an empty $TARGET"
fi

if [ "$DRY_RUN" = 1 ]; then
  rc=0
  diff -u "$TARGET" "$TMP_OUT" || rc=$?
  [ "$rc" -le 1 ] || fail "could not diff $TARGET"
  if [ "${#sorted[@]}" -gt 0 ]; then
    for f in "${sorted[@]}"; do
      printf 'would remove: %s\n' "${f#"$ROOT"/}"
    done
  fi
  exit 0
fi

mv -f "$TMP_OUT" "$TARGET" || fail "could not replace $TARGET"
TMP_OUT=""
if [ "${#sorted[@]}" -gt 0 ]; then
  rm -f -- "${sorted[@]}" || fail "could not remove entry files"
fi
exit 0
