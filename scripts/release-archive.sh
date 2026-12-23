#!/bin/bash
# release-archive.sh: build orca-factory-X.Y.Z.tar.gz and its SHA-256 checksum from a commit.
# Usage:
#   scripts/release-archive.sh --version X.Y.Z --commit SHA --out DIR [--root DIR]
# Refuses to overwrite an existing archive and writes only under --out and a temp dir.
# Writes SOURCE_COMMIT next to VERSION in the archive so an install records the source commit.
# This script creates no tag, pushes nothing, and contacts no network.
set -u -o pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$HERE"
VERSION=""
COMMIT=""
OUT=""
WORK=""

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; }
bad_usage() { echo "release-archive: $*" >&2; usage >&2; exit 2; }
fail() { echo "release-archive: error: $*" >&2; exit 2; }
cleanup() { if [ -n "$WORK" ]; then rm -rf "$WORK"; fi; }
trap cleanup EXIT

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      [ $# -ge 2 ] || bad_usage "--version needs X.Y.Z"
      VERSION="$2"; shift 2;;
    --commit)
      [ $# -ge 2 ] || bad_usage "--commit needs a commit SHA"
      COMMIT="$2"; shift 2;;
    --out)
      [ $# -ge 2 ] || bad_usage "--out needs a directory"
      OUT="$2"; shift 2;;
    --root)
      [ $# -ge 2 ] || bad_usage "--root needs a directory"
      ROOT="$2"; shift 2;;
    -h|--help) usage; exit 0;;
    *) bad_usage "unknown argument: $1";;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || bad_usage "--version must be X.Y.Z"
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || bad_usage "--commit must be 40 lowercase hex characters"
[ -n "$OUT" ] || bad_usage "--out is required"
[ -d "$ROOT" ] || fail "root directory not found: $ROOT"
git -C "$ROOT" cat-file -e "$COMMIT^{commit}" 2>/dev/null || fail "commit not found in $ROOT: $COMMIT"

TOP="orca-factory-$VERSION"
ARCHIVE="$TOP.tar.gz"
CHECKSUM="$ARCHIVE.sha256"
if [ -e "$OUT/$ARCHIVE" ]; then fail "refusing to overwrite existing archive: $OUT/$ARCHIVE"; fi
if [ -e "$OUT/$CHECKSUM" ]; then fail "refusing to overwrite existing checksum: $OUT/$CHECKSUM"; fi

if command -v shasum >/dev/null 2>&1; then SHA_TOOL=shasum
elif command -v sha256sum >/dev/null 2>&1; then SHA_TOOL=sha256sum
else fail "missing required command: shasum or sha256sum"; fi

[ -d "$OUT" ] || mkdir -p "$OUT" || fail "cannot create output directory: $OUT"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ofs-release.XXXXXX") || fail "cannot create a temp directory"
STAGE="$WORK/stage"; VERIFY="$WORK/verify"; mkdir -p "$STAGE" "$VERIFY" || fail "cannot create work folders"

git -C "$ROOT" archive --format=tar --prefix="$TOP/" "$COMMIT" | tar -xf - -C "$STAGE" || fail "cannot export tracked files at $COMMIT"
[ -d "$STAGE/$TOP" ] || fail "git archive produced no $TOP folder"
printf '%s\n' "$COMMIT" > "$STAGE/$TOP/SOURCE_COMMIT" || fail "cannot write SOURCE_COMMIT"

( cd "$STAGE" && COPYFILE_DISABLE=1 tar -czf "$WORK/$ARCHIVE" "$TOP" ) || fail "cannot create $ARCHIVE"

tar -tzf "$WORK/$ARCHIVE" > "$WORK/list" || fail "cannot read built archive"
tops=$(awk -F/ '{ if ($1 != "") print $1 }' "$WORK/list" | sort -u)
[ "$tops" = "$TOP" ] || fail "built archive must have exactly one top-level folder: $TOP"

tar -xzf "$WORK/$ARCHIVE" -C "$VERIFY" "$TOP/VERSION" "$TOP/SOURCE_COMMIT" || fail "built archive is missing VERSION or SOURCE_COMMIT"
IFS= read -r arch_ver < "$VERIFY/$TOP/VERSION" || true
arch_ver=${arch_ver%$'\r'}
arch_ver=${arch_ver#"${arch_ver%%[![:space:]]*}"}
arch_ver=${arch_ver%"${arch_ver##*[![:space:]]}"}
[ "$arch_ver" = "$VERSION" ] || fail "archive VERSION does not match $VERSION"
IFS= read -r arch_commit < "$VERIFY/$TOP/SOURCE_COMMIT" || true
[ "$arch_commit" = "$COMMIT" ] || fail "archive SOURCE_COMMIT does not match $COMMIT"

if [ "$SHA_TOOL" = shasum ]; then
  hash=$(shasum -a 256 "$WORK/$ARCHIVE") || fail "cannot hash $ARCHIVE"
else
  hash=$(sha256sum "$WORK/$ARCHIVE") || fail "cannot hash $ARCHIVE"
fi
hash=${hash%% *}
[[ "$hash" =~ ^[0-9a-f]{64}$ ]] || fail "unexpected checksum output"
printf '%s  %s\n' "$hash" "$ARCHIVE" > "$WORK/$CHECKSUM" || fail "cannot write $CHECKSUM"

cp "$WORK/$ARCHIVE" "$OUT/$ARCHIVE" || { rm -f "$OUT/$ARCHIVE"; fail "cannot write $OUT/$ARCHIVE"; }
cp "$WORK/$CHECKSUM" "$OUT/$CHECKSUM" || { rm -f "$OUT/$ARCHIVE" "$OUT/$CHECKSUM"; fail "cannot write $OUT/$CHECKSUM"; }
exit 0
