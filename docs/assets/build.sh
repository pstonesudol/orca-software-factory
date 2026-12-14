#!/bin/bash
set -eu
cd "$(dirname "$0")"
# macOS, with the Swift toolchain from Command Line Tools.
cache=$(mktemp -d "${TMPDIR:-/tmp}/orca-artwork.XXXXXXXX")
trap 'rm -rf "$cache"' EXIT
swift -module-cache-path "$cache" src/Artwork.swift
