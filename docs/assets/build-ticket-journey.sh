#!/bin/bash
# Redraw the ticket journey diagram from src/ticket-journey.story.json.
#
# Node (20 or newer), npm and a Chrome build are needed only for this redraw. The
# factory, its setup and its tests never call this script, and it writes no
# package.json or node_modules into the repository (npx uses the npm cache).
#
# It pins storyink 0.6.0, inspects the package first, then writes:
#   ticket-journey.light.svg   animated light theme (SMIL, loops)
#   ticket-journey.dark.svg    animated dark theme (SMIL, loops)
#   ticket-journey.poster.png  still view for places where the animation does not play
#
# Usage: bash docs/assets/build-ticket-journey.sh
set -euo pipefail
cd "$(dirname "$0")"

VERSION=0.6.0
SPEC=src/ticket-journey.story.json
BASE=ticket-journey
MAX_BYTES=409600

die() { printf 'build-ticket-journey: %s\n' "$1" >&2; exit 1; }

command -v node >/dev/null 2>&1 || die "node is required (20 or newer)"
command -v npm >/dev/null 2>&1 || die "npm is required"
node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 20 ? 0 : 1)' \
  || die "node 20 or newer is required, found $(node --version)"
[ -f "$SPEC" ] || die "missing $SPEC"

work=$(mktemp -d "${TMPDIR:-/tmp}/ticket-journey.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Inspect the package before running it: no install scripts, expected layout.
VERSION="$VERSION" npm view "storyink@$VERSION" version scripts dist.unpackedSize --json \
  | VERSION="$VERSION" node -e '
    let s = "";
    process.stdin.on("data", (d) => { s += d; })
      .on("end", () => {
        const info = JSON.parse(s);
        if (info.version !== process.env.VERSION) {
          console.error(`unexpected version: ${info.version}`);
          process.exit(1);
        }
        const scripts = info.scripts || {};
        const install = ["preinstall", "install", "postinstall"].filter((k) => scripts[k]);
        if (install.length) {
          console.error(`refusing: install scripts: ${install.join(", ")}`);
          process.exit(1);
        }
        console.log(`storyink ${info.version}: no install scripts, ${info["dist.unpackedSize"]} bytes unpacked`);
      });
'

npm pack "storyink@$VERSION" --dry-run --json 2>/dev/null \
  | VERSION="$VERSION" node -e '
    let s = "";
    process.stdin.on("data", (d) => { s += d; })
      .on("end", () => {
        const files = JSON.parse(s)[0].files.map((f) => f.path);
        const allowed = /^(dist\/|schema\/|fonts\/|docs\/|examples\/|skill\/|package\.json$|README\.md$|CHANGELOG\.md$|LICENSE$|THIRD_PARTY_NOTICES\.md$|storyink\.schema\.json$|server\.js$)/;
        const unexpected = files.filter((p) => !allowed.test(p));
        if (unexpected.length) {
          console.error(`refusing: unexpected layout:\n${unexpected.join("\n")}`);
          process.exit(1);
        }
        for (const need of ["dist/cli.js", "package.json", "schema/storyink.schema.json"]) {
          if (!files.includes(need)) {
            console.error(`refusing: missing ${need}`);
            process.exit(1);
          }
        }
        console.log(`storyink ${process.env.VERSION}: ${files.length} files, expected layout`);
      });
'

npx --yes "storyink@$VERSION" validate "$SPEC"

npx --yes "storyink@$VERSION" render "$SPEC" \
  -o "$work/journey.html" \
  --animated-svg "$work/$BASE.svg" \
  --theme both \
  --font system

# The poster is the still end frame of the same story, captured in Chrome.
npx --yes "storyink@$VERSION" snapshot "$work/journey.html" \
  -o "$work/shots" \
  --theme light \
  --width 500 \
  --scale 2

for f in "$work/$BASE.light.svg" "$work/$BASE.dark.svg" "$work/shots/journey.light.png"; do
  [ -f "$f" ] || die "missing output $f"
done

check_svg() {
  f=$1
  bytes=$(wc -c < "$f" | tr -d ' ')
  [ "$bytes" -lt "$MAX_BYTES" ] || die "$f is $bytes bytes, over $MAX_BYTES"
  if grep -qE '<script|xlink:href|@import|href="https?://|url\(https?://|<image[^>]*(href|xlink)' "$f"; then
    die "$f has a script or an external load"
  fi
  printf '  %s: %s bytes, no scripts, no external loads\n' "$f" "$bytes"
}

printf 'checking the animated SVGs\n'
check_svg "$work/$BASE.light.svg"
check_svg "$work/$BASE.dark.svg"

mv "$work/$BASE.light.svg" "$BASE.light.svg"
mv "$work/$BASE.dark.svg" "$BASE.dark.svg"
mv "$work/shots/journey.light.png" "$BASE.poster.png"

printf 'wrote %s.light.svg, %s.dark.svg and %s.poster.png\n' "$BASE" "$BASE" "$BASE"
