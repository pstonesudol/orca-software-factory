#!/bin/bash
# Copy the hand-written hero banner sources into docs/assets and check them.
#
# The banner is hand-written SVG rather than generated with openflowkit:
# openflowkit 0.3.0 draws vertical flowcharts and cannot draw the custom
# three-layer logo mark or a wide banner with a title and logo.
#
# Usage: bash docs/assets/build-hero.sh
set -euo pipefail
cd "$(dirname "$0")"

BASE=hero
MAX_BYTES=102400
NARROW_COLUMN_PX=324
MIN_TEXT_PX=11

die() { printf 'build-hero: %s\n' "$1" >&2; exit 1; }

command -v node >/dev/null 2>&1 || die "node is required"

for theme in light dark; do
  [ -f "src/$BASE.$theme.svg" ] || die "missing src/$BASE.$theme.svg"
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

# GitHub's narrow phone layout leaves about a 324 px column at a 390 px viewport.
check_readable() {
  NARROW_COLUMN_PX="$NARROW_COLUMN_PX" MIN_TEXT_PX="$MIN_TEXT_PX" node -e '
    const fs = require("fs");
    const s = fs.readFileSync(process.argv[1], "utf8");
    const vb = s.match(/viewBox="([^"]+)"/)[1].split(/\s+/).map(Number);
    const fonts = [...s.matchAll(/font-size="([0-9.]+)"/g)].map((m) => Number(m[1]));
    const smallest = Math.min(...fonts);
    const px = smallest * Number(process.env.NARROW_COLUMN_PX) / vb[2];
    if (!Number.isFinite(px) || px < Number(process.env.MIN_TEXT_PX)) {
      console.error("too small: smallest text is " + px.toFixed(2) + " px at " + process.env.NARROW_COLUMN_PX + " px wide");
      process.exit(1);
    }
    console.log("  " + process.argv[1] + ": smallest text " + px.toFixed(2) + " px at " + process.env.NARROW_COLUMN_PX + " px wide");
  ' "$1" || die "$1 is not readable in a narrow column"
}

for theme in light dark; do
  cp "src/$BASE.$theme.svg" "$BASE.$theme.svg"
done

printf 'checking the hero SVGs\n'
for theme in light dark; do
  f="$BASE.$theme.svg"
  check_svg "$f"
  check_readable "$f"
done

printf 'wrote %s.light.svg and %s.dark.svg\n' "$BASE" "$BASE"
