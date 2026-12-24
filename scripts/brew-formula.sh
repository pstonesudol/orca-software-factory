#!/bin/bash
# brew-formula.sh: write the orca-factory Homebrew formula for a release archive and its SHA-256.
# Usage:
#   scripts/brew-formula.sh --sha256 HASH [--version X.Y.Z] [--url URL] [--out FILE] [--force] [--root DIR]
# --version defaults to VERSION in --root; --url defaults to the GitHub release asset for that version.
# Output goes to stdout unless --out FILE is given; an existing file is refused unless --force is given.
# This script creates no tag, pushes nothing, and contacts no network.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$HERE"
VERSION=""
SHA256=""
URL=""
OUT=""
FORCE=0
TMPFILE=""

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; }
bad_usage() { echo "brew-formula: $*" >&2; usage >&2; exit 2; }
fail() { echo "brew-formula: error: $*" >&2; exit 2; }
cleanup() { if [ -n "$TMPFILE" ]; then rm -f "$TMPFILE"; fi; }
trap cleanup EXIT

read_version() { # FILE: print the single trimmed X.Y.Z version, or return 1 when missing or malformed
  local f="$1" line n=0 val=""
  [ -r "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [ -n "$line" ] || continue
    n=$((n + 1))
    val="$line"
  done < "$f"
  [ "$n" -eq 1 ] || return 1
  [[ "$val" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s\n' "$val"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --sha256)
      [ $# -ge 2 ] || bad_usage "--sha256 needs a 64-character lowercase hex hash"
      SHA256="$2"; shift 2;;
    --version)
      [ $# -ge 2 ] || bad_usage "--version needs X.Y.Z"
      VERSION="$2"; shift 2;;
    --url)
      [ $# -ge 2 ] || bad_usage "--url needs an https:// or file:// address"
      URL="$2"; shift 2;;
    --out)
      [ $# -ge 2 ] || bad_usage "--out needs a file"
      OUT="$2"; shift 2;;
    --force) FORCE=1; shift;;
    --root)
      [ $# -ge 2 ] || bad_usage "--root needs a directory"
      ROOT="$2"; shift 2;;
    -h|--help) usage; exit 0;;
    *) bad_usage "unknown argument: $1";;
  esac
done

[ -d "$ROOT" ] || fail "root directory not found: $ROOT"
[ -n "$SHA256" ] || bad_usage "--sha256 is required"
[[ "$SHA256" =~ ^[0-9a-f]{64}$ ]] || bad_usage "--sha256 must be 64 lowercase hex characters"

if [ -z "$VERSION" ]; then
  VERSION=$(read_version "$ROOT/VERSION") || fail "VERSION in $ROOT is missing or malformed"
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || bad_usage "--version must be X.Y.Z"

if [ -z "$URL" ]; then
  URL="https://github.com/pstonesudol/orca-software-factory/releases/download/v$VERSION/orca-factory-$VERSION.tar.gz"
fi
case "$URL" in
  *[[:space:]]*|*"'"*|*'"'*|*'\'*|*'`'*|*'#{'*|*'#$'*|*'#@'*)
    bad_usage "--url contains characters that cannot be embedded in the formula";;
esac
URL_RE='^(https|file)://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$'
[[ "$URL" =~ $URL_RE ]] || bad_usage "--url must be an https:// or file:// address without quotes, backslashes, backticks, #{, #$, #@ or whitespace"

emit_formula() {
  cat <<EOF
class OrcaFactory < Formula
  desc "Orca Software Factory setup command for macOS"
  homepage "https://github.com/pstonesudol/orca-software-factory"
  url "$URL"
  sha256 "$SHA256"
  license "MIT"
  version "$VERSION"

  depends_on :macos
  depends_on "gh"
  depends_on "jq"

  def install
    libexec.install Dir["*"]
    bin.install_symlink libexec/"setup/orca-factory.sh" => "orca-factory"
  end

  def caveats
    <<~EOS
      Homebrew installed the orca-factory command only. It did not install or change:
        - Orca, which you install and sign in to yourself
        - OpenCode and its models
        - your Linear access and your Linear labels, teams and projects
        - your factory in ~/.orca/software-factory, which only
          orca-factory install and orca-factory upgrade ever change
      Next command: orca-factory install
      Then: orca-factory doctor
    EOS
  end

  test do
    assert_match "orca-factory #{version}", shell_output("#{bin}/orca-factory version")
  end
end
EOF
}

if [ -n "$OUT" ]; then
  if [ -d "$OUT" ]; then
    fail "output path is a directory: $OUT"
  fi
  if [ -e "$OUT" ] && [ "$FORCE" -ne 1 ]; then
    fail "refusing to overwrite existing file: $OUT"
  fi
  OUTDIR=$(dirname "$OUT")
  [ -d "$OUTDIR" ] || fail "output directory not found: $OUTDIR"
  TMPFILE=$(mktemp "$OUTDIR/.brew-formula.XXXXXX") || fail "cannot create a temporary file in $OUTDIR"
  emit_formula > "$TMPFILE" || fail "cannot write $OUT"
  chmod 644 "$TMPFILE" || fail "cannot set permissions on $OUT"
  mv -f "$TMPFILE" "$OUT" || fail "cannot move formula into $OUT"
  TMPFILE=""
else
  emit_formula || fail "cannot write formula"
fi
exit 0
