#!/bin/bash
# tests/brew-formula-suite.sh [REPO_DIR]
# Tests scripts/brew-formula.sh output against an expected fixture, its argument rejections,
# file output rules, determinism, ruby syntax when available, and the ci.yml formula job shape.
# It uses temporary directories only; no network and no writes outside its temp directory.
set -u
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-brew-formula-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
GEN="$D/scripts/brew-formula.sh"
CI="$D/.github/workflows/ci.yml"
V="0.9.9"
SHA="a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
URL="https://example.com/orca-factory-0.9.9.tar.gz?archive=1"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

block() { # FILE START END: print lines inside a Ruby block, without the header and closing end
  awk -v start="$2" -v end="$3" '
    $0 == start { on=1; next }
    on && $0 == end { exit }
    on { print }
  ' "$1"
}

without_block() { # FILE START END: print the file with one Ruby block removed
  awk -v start="$2" -v end="$3" '
    $0 == start { skip=1; next }
    skip && $0 == end { skip=0; next }
    !skip { print }
  ' "$1"
}

job_block() { # FILE JOB: print one top-level job block from a workflow
  awk -v job="  $2:" '
    $0 == job { on=1 }
    on && $0 ~ /^  [A-Za-z0-9_-]+:$/ && $0 != job { exit }
    on { print }
  ' "$1"
}

echo "--- generated formula"
"$GEN" --version "$V" --url "$URL" --sha256 "$SHA" > "$T/full.out" 2> "$T/full.err"; rc=$?
ok "all three values generate a formula and exit 0" "[ $rc = 0 ] && [ -s '$T/full.out' ]"
ok "the formula declares the OrcaFactory class" "grep -qF 'class OrcaFactory < Formula' '$T/full.out'"
ok "the formula carries the supplied url" "grep -qF '  url \"$URL\"' '$T/full.out'"
ok "the formula carries the supplied sha256" "grep -qF '  sha256 \"$SHA\"' '$T/full.out'"
ok "the formula carries the supplied version" "grep -qF '  version \"0.9.9\"' '$T/full.out'"
ok "the formula declares the MIT license and repository homepage" "grep -qF '  license \"MIT\"' '$T/full.out' && grep -qF '  homepage \"https://github.com/pstonesudol/orca-software-factory\"' '$T/full.out'"
ok "the formula is macOS only" "grep -qF '  depends_on :macos' '$T/full.out'"
ok "the formula depends on gh and jq" "grep -qF '  depends_on \"gh\"' '$T/full.out' && grep -qF '  depends_on \"jq\"' '$T/full.out'"
ok "the install block copies every file into libexec" "grep -qF '    libexec.install Dir[\"*\"]' '$T/full.out'"
ok "the install block links the orca-factory command" "grep -qF '    bin.install_symlink libexec/\"setup/orca-factory.sh\" => \"orca-factory\"' '$T/full.out'"
ok "the formula has a caveats block and a test block" "grep -qF '  def caveats' '$T/full.out' && grep -qF '  test do' '$T/full.out'"

cat > "$T/expected.rb" <<EOF
class OrcaFactory < Formula
  desc "Orca Software Factory setup command for macOS"
  homepage "https://github.com/pstonesudol/orca-software-factory"
  url "$URL"
  sha256 "$SHA"
  license "MIT"
  version "$V"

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
ok "the whole formula matches the expected fixture byte for byte" "cmp -s '$T/full.out' '$T/expected.rb'"

block "$T/full.out" "  test do" "  end" > "$T/test.block"
ok "the formula test runs orca-factory version" "grep -qF 'orca-factory version' '$T/test.block'"
ok "the formula test asserts the command's version output" "grep -qF 'assert_match \"orca-factory #{version}\"' '$T/test.block'"

block "$T/full.out" "  def caveats" "  end" > "$T/caveats.block"
ok "caveats name Orca, OpenCode and Linear access" "grep -qF 'Orca' '$T/caveats.block' && grep -qF 'OpenCode' '$T/caveats.block' && grep -qF 'Linear' '$T/caveats.block'"
ok "caveats name ~/.orca/software-factory and orca-factory install" "grep -qF '~/.orca/software-factory' '$T/caveats.block' && grep -qF 'orca-factory install' '$T/caveats.block'"
ok "caveats say orca-factory install and orca-factory upgrade are the only changers" "grep -qF 'orca-factory install and orca-factory upgrade ever change' '$T/caveats.block'"

ok "the formula has no post_install block" "! grep -qF 'post_install' '$T/full.out'"
without_block "$T/full.out" "  def caveats" "  end" > "$T/no-caveats.out"
ok "the factory directory is mentioned only inside the caveats block" "grep -qF '.orca/software-factory' '$T/caveats.block' && ! grep -qF '.orca/software-factory' '$T/no-caveats.out' && ! grep -qF '.orca' '$T/no-caveats.out'"
block "$T/full.out" "  def install" "  end" | sed '/^$/d' > "$T/install.block"
cat > "$T/install.expected" <<'EOF'
    libexec.install Dir["*"]
    bin.install_symlink libexec/"setup/orca-factory.sh" => "orca-factory"
EOF
ok "the install block contains only the two file and symlink lines" "cmp -s '$T/install.block' '$T/install.expected'"

echo "--- defaults"
mkdir -p "$T/root"
printf '  0.7.0  \n' > "$T/root/VERSION"
"$GEN" --sha256 "$SHA" --root "$T/root" > "$T/defaults.out" 2> "$T/defaults.err"; rc=$?
ok "omitted --version takes the trimmed VERSION from --root" "[ $rc = 0 ] && grep -qF '  version \"0.7.0\"' '$T/defaults.out'"
ok "omitted --url uses the GitHub release asset for that version" "grep -qF '  url \"https://github.com/pstonesudol/orca-software-factory/releases/download/v0.7.0/orca-factory-0.7.0.tar.gz\"' '$T/defaults.out'"
"$GEN" --version "$V" --sha256 "$SHA" --url "file://$T/orca-factory-$V.tar.gz" > "$T/file.out" 2> "$T/file.err"; rc=$?
ok "a local file:// archive address is accepted" "[ $rc = 0 ] && grep -qF '  url \"file://$T/orca-factory-$V.tar.gz\"' '$T/file.out'"

echo "--- rejections"
rej_n=0
reject() { # LABEL ARGS...
  local label="$1"; shift
  local out="$T/rej-$rej_n.rb" rc=0
  rm -f "$out"
  "$GEN" "$@" --out "$out" > "$T/rej.stdout" 2> "$T/rej.stderr"
  rc=$?
  ok "rejects $label with exit 2 and writes nothing" "[ $rc = 2 ] && [ ! -e '$out' ] && [ ! -s '$T/rej.stdout' ]"
  rej_n=$((rej_n + 1))
}
reject "malformed version 1.2" --version 1.2 --url "$URL" --sha256 "$SHA"
reject "version v1.2.3" --version v1.2.3 --url "$URL" --sha256 "$SHA"
reject "a sha256 that is too short" --version "$V" --url "$URL" --sha256 abcdef
reject "uppercase hex sha256" --version "$V" --url "$URL" --sha256 "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789"
reject "missing --sha256" --version "$V" --url "$URL"
reject "an http:// URL" --version "$V" --url "http://example.com/orca-factory.tar.gz" --sha256 "$SHA"
reject "a URL with a double quote" --version "$V" --url "https://example.com/a\"b.tar.gz" --sha256 "$SHA"
reject "a URL with a #{ sequence" --version "$V" --url 'https://example.com/a#{b.tar.gz' --sha256 "$SHA"
reject "a URL with a #$ sequence" --version "$V" --url 'https://example.com/a#$b.tar.gz' --sha256 "$SHA"
reject "a URL with a #@ sequence" --version "$V" --url 'https://example.com/a#@b.tar.gz' --sha256 "$SHA"
reject "a URL with a space" --version "$V" --url "https://example.com/a b.tar.gz" --sha256 "$SHA"
reject "an unknown argument" --version "$V" --url "$URL" --sha256 "$SHA" --bogus

echo "--- --out file handling"
OUTFILE="$T/formula.rb"
"$GEN" --version "$V" --url "$URL" --sha256 "$SHA" --out "$OUTFILE" > "$T/out.stdout" 2> "$T/out.stderr"; rc=$?
ok "--out writes the formula and prints nothing to stdout" "[ $rc = 0 ] && [ -s '$OUTFILE' ] && [ ! -s '$T/out.stdout' ] && cmp -s '$OUTFILE' '$T/expected.rb'"
if stat -f '%Lp' "$T" >/dev/null 2>&1; then mode="$(stat -f '%Lp' "$OUTFILE")"; else mode="$(stat -c '%a' "$OUTFILE")"; fi
ok "--out writes the formula with mode 644" "[ '$mode' = 644 ]"
cp "$OUTFILE" "$T/first.rb"
"$GEN" --version 1.0.0 --url "$URL" --sha256 "$SHA" --out "$OUTFILE" > "$T/out2.stdout" 2> "$T/out2.stderr"; rc=$?
ok "a second run without --force is refused with exit 2 and leaves the file unchanged" "[ $rc = 2 ] && [ ! -s '$T/out2.stdout' ] && grep -q 'refusing to overwrite' '$T/out2.stderr' && cmp -s '$OUTFILE' '$T/first.rb'"
"$GEN" --version 1.0.0 --url "$URL" --sha256 "$SHA" --out "$OUTFILE" --force > "$T/out3.stdout" 2> "$T/out3.stderr"; rc=$?
ok "with --force the existing file is rewritten" "[ $rc = 0 ] && [ ! -s '$T/out3.stdout' ] && grep -qF '  version \"1.0.0\"' '$OUTFILE' && ! cmp -s '$OUTFILE' '$T/first.rb'"
mkdir -p "$T/dir-out"
"$GEN" --version "$V" --url "$URL" --sha256 "$SHA" --out "$T/dir-out" --force > "$T/dir.stdout" 2> "$T/dir.stderr"; rc=$?
dir_left="$(ls -A "$T/dir-out")"
ok "a directory as --out is refused with exit 2 even with --force and left empty" "[ $rc = 2 ] && [ -z '$dir_left' ] && [ ! -s '$T/dir.stdout' ]"

echo "--- determinism and ruby syntax"
"$GEN" --version "$V" --url "$URL" --sha256 "$SHA" > "$T/det1.out" 2>/dev/null
"$GEN" --version "$V" --url "$URL" --sha256 "$SHA" > "$T/det2.out" 2>/dev/null
ok "two runs with the same inputs produce identical bytes" "cmp -s '$T/det1.out' '$T/det2.out'"
if command -v ruby >/dev/null 2>&1; then
  ruby -c "$T/det1.out" > "$T/ruby.out" 2>&1; rc=$?
  ok "ruby -c accepts the generated formula" "[ $rc = 0 ] && grep -q 'Syntax OK' '$T/ruby.out'"
else
  echo "PASS  ruby -c accepts the generated formula (skipped: ruby not available)"
  pass=$((pass+1))
fi

echo "--- CI formula job shape"
job_block "$CI" formula > "$T/formula.yml"
job_block "$CI" tests > "$T/tests.yml"
ok "the formula job exists in ci.yml" "[ -s '$T/formula.yml' ]"
ok "the formula job runs on macos-latest" "grep -q '^    runs-on: macos-latest$' '$T/formula.yml'"
ok "the formula job calls scripts/brew-formula.sh" "grep -qF 'scripts/brew-formula.sh' '$T/formula.yml'"
ok "the formula job installs through a temporary local tap" "grep -qF 'brew tap test/orca-factory-test' '$T/formula.yml' && grep -qF 'cp \"\$RUNNER_TEMP/orca-factory.rb\" \"\$tap/Formula/orca-factory.rb\"' '$T/formula.yml'"
ok "the formula job runs brew install and brew test" "grep -qF 'brew install --formula --build-from-source test/orca-factory-test/orca-factory' '$T/formula.yml' && grep -qF 'brew test test/orca-factory-test/orca-factory' '$T/formula.yml'"
ok "the formula job asserts that Homebrew did not create the factory directory" "grep -qF '[ ! -e \"\$HOME/.orca/software-factory\" ]' '$T/formula.yml'"
ok "the ci tests job lists formula in its needs" "grep -Eq '^    needs: \[[^]]*formula[^]]*\]' '$T/tests.yml'"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
