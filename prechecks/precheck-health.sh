#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and there is something to look at:
# an active claim (watchdog and restart recovery) or an open pull request.
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
ACTIVE=$("$SF/bin/claimctl.sh" active all 2>/dev/null | wc -l | tr -d ' ')
[ "${ACTIVE:-0}" -gt 0 ] && exit 0
N=$(gh pr list --repo "$(jq -r '.repositories["<Project Name>"].github' "$P")" --state open --json number --jq length 2>/dev/null)
[ "${N:-0}" -gt 0 ]
