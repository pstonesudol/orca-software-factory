#!/bin/bash
# setup/lib-version.sh: the one reader for this clone's VERSION and SOURCE_COMMIT, sourced by setup/init.sh, setup/doctor.sh and orca-factory.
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
# template_commit prints SOURCE_COMMIT when it is a valid 40-char lowercase commit, else git HEAD, else unknown.
template_commit() {
  local root line
  root="$(dirname "${BASH_SOURCE[0]}")/.."
  if [ -r "$root/SOURCE_COMMIT" ]; then
    line=""
    IFS= read -r line < "$root/SOURCE_COMMIT" || true
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    if [[ "$line" =~ ^[0-9a-f]{40}$ ]]; then printf '%s\n' "$line"; else printf 'unknown\n'; fi
    return 0
  fi
  git -C "$root" rev-parse HEAD 2>/dev/null || echo unknown
}
