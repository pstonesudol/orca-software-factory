#!/bin/bash
# setup/lib-version.sh: the one reader for this clone's VERSION file, sourced by setup/init.sh and setup/doctor.sh.
# template_version prints the X.Y.Z version in VERSION, or nothing when it is missing or malformed.
template_version() {
  local f line
  f="$(dirname "${BASH_SOURCE[0]}")/../VERSION"
  [ -r "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [ -n "$line" ] || continue
    if [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf '%s\n' "$line"; fi
    return 0
  done < "$f"
}
