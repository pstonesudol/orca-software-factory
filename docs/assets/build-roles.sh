#!/bin/bash
# Redraw the roles diagram from src/roles.ofk.
#
# Node (20.11 or newer), npm and jq are needed only for this redraw. The
# factory, its setup and its tests never call this script, and it writes no
# package.json or node_modules into the repository (npx uses the npm cache).
#
# It pins openflowkit 0.3.0, inspects both the wrapper and its engine package
# before running them, then writes:
#   roles.light.svg   animated light theme (CSS keyframes, loops)
#   roles.dark.svg    animated dark theme (CSS keyframes, loops)
#   roles.still.svg   static light view for places without animation
#
# Usage: bash docs/assets/build-roles.sh
set -euo pipefail
cd "$(dirname "$0")"

VERSION=0.3.0
SPEC=src/roles.ofk
BASE=roles
MAX_BYTES=409600
NARROW_COLUMN_PX=324
MIN_TEXT_PX=11

die() { printf 'build-roles: %s\n' "$1" >&2; exit 1; }

command -v node >/dev/null 2>&1 || die "node is required (20.11 or newer)"
command -v npm >/dev/null 2>&1 || die "npm is required"
command -v jq >/dev/null 2>&1 || die "jq is required"
node -e '
  const [major, minor] = process.versions.node.split(".").map(Number);
  process.exit(major > 20 || (major === 20 && minor >= 11) ? 0 : 1);
' || die "node 20.11 or newer is required, found $(node --version)"
[ -f "$SPEC" ] || die "missing $SPEC"

work=$(mktemp -d "${TMPDIR:-/tmp}/ticket-journey.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Inspect a package before running it: exact version, no install lifecycle
# scripts and, from the dry-run tarball, only the expected file layout.
inspect_package() {
  pkg=$1 required=$2 allowed=$3
  npm view "$pkg@$VERSION" version scripts dist.unpackedSize --json \
    | VERSION="$VERSION" PKG="$pkg" node -e '
      let s = "";
      process.stdin.on("data", (d) => { s += d; })
        .on("end", () => {
          const info = JSON.parse(s);
          if (info.version !== process.env.VERSION) {
            console.error("unexpected version for " + process.env.PKG + ": " + info.version);
            process.exit(1);
          }
          const scripts = info.scripts || {};
          const install = ["preinstall", "install", "postinstall"].filter((k) => scripts[k]);
          if (install.length) {
            console.error("refusing " + process.env.PKG + ": install scripts: " + install.join(", "));
            process.exit(1);
          }
          console.log("  " + process.env.PKG + "@" + info.version + ": no install scripts, " + info["dist.unpackedSize"] + " bytes unpacked");
        });
    '

  npm pack "$pkg@$VERSION" --dry-run --json 2>/dev/null \
    | VERSION="$VERSION" PKG="$pkg" REQUIRED="$required" ALLOWED="$allowed" node -e '
      let s = "";
      process.stdin.on("data", (d) => { s += d; })
        .on("end", () => {
          const files = JSON.parse(s)[0].files.map((f) => f.path);
          const allowed = new RegExp(process.env.ALLOWED);
          const unexpected = files.filter((p) => !allowed.test(p));
          if (unexpected.length) {
            console.error(`refusing ${process.env.PKG}: unexpected layout:\n${unexpected.join("\n")}`);
            process.exit(1);
          }
          for (const need of process.env.REQUIRED.split(",")) {
            if (!files.includes(need)) {
              console.error(`refusing ${process.env.PKG}: missing ${need}`);
              process.exit(1);
            }
          }
          console.log("  " + process.env.PKG + "@" + process.env.VERSION + ": " + files.length + " files, expected layout");
        });
    '
}

printf 'inspecting openflowkit %s before running it\n' "$VERSION"
inspect_package "openflowkit" \
  "openflowkit.js,package.json" \
  '^(openflowkit\.js|openflowkit-mcp\.js|package\.json|README\.md|LICENSE)$'
inspect_package "@openflowkit/openflowkit-mcp" \
  "dist/cli.js,package.json" \
  '^(dist\/|data\/|package\.json$|README\.md$|LICENSE$)'

npx --yes "openflowkit@$VERSION" validate "$SPEC"
npx --yes "openflowkit@$VERSION" convert "$SPEC" -o "$work/journey.openflow.json"
# openflowkit gives each converted document a random id; pin it so a re-run is byte identical.
# openflowkit also caps box labels at four lines by default, and silently drops a label's
# explicit \n line breaks (rendering them as one run-on line) whenever every \n-separated
# part already fits the box width on its own, with no further wrapping needed. Both the two
# review-way boxes (more than four lines) and the plain name-list boxes below force the
# renderer's wrap mode so every explicit line break actually renders, not just the ones that
# would have wrapped anyway.
jq '.id = "00000000-0000-4000-8000-000000000543"
    | .pages[0].id = "00000000-0000-4000-8000-000000000543:page-1"
    | .pages[0].nodes |= map(if (.id == "linear" or .id == "s1" or .id == "s2" or .id == "revA" or .id == "revB" or .id == "gh" or .id == "o1" or .id == "o3") then .content.sizingPolicy = {version: 1, mode: "fixed", minSize: {width: 24, height: 24}, maxSize: {width: 1600, height: 1200}, overflow: "wrap", clipContent: false, maxLines: 20} else . end)' \
  "$work/journey.openflow.json" > "$work/journey.fixed.json"
mv "$work/journey.fixed.json" "$work/journey.openflow.json"

for theme in light dark; do
  npx --yes "openflowkit@$VERSION" op export \
    --doc "$work/journey.openflow.json" \
    --args "{\"format\":\"svg-animated\",\"theme\":\"$theme\",\"order\":\"code\",\"loop\":true}" \
    > "$work/$theme.json"
  jq -er '.output.files[0].text' "$work/$theme.json" > "$work/$BASE.$theme.svg" \
    || die "could not extract the $theme animated SVG"
done

npx --yes "openflowkit@$VERSION" op export \
  --doc "$work/journey.openflow.json" \
  --args '{"format":"svg","theme":"light"}' \
  > "$work/still.json"
jq -er '.output.files[0].text' "$work/still.json" > "$work/$BASE.still.svg" \
  || die "could not extract the still SVG"

for f in "$work/$BASE.light.svg" "$work/$BASE.dark.svg" "$work/$BASE.still.svg"; do
  [ -s "$f" ] || die "missing or empty output $f"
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

printf 'checking the generated SVGs\n'
for f in "$work/$BASE.light.svg" "$work/$BASE.dark.svg" "$work/$BASE.still.svg"; do
  check_svg "$f"
  check_readable "$f"
done

mv "$work/$BASE.light.svg" "$BASE.light.svg"
mv "$work/$BASE.dark.svg" "$BASE.dark.svg"
mv "$work/$BASE.still.svg" "$BASE.still.svg"

printf 'wrote %s.light.svg, %s.dark.svg and %s.still.svg\n' "$BASE" "$BASE" "$BASE"
