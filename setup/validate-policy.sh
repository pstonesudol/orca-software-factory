#!/bin/bash
# setup/validate-policy.sh [POLICY_JSON] [--offline]
# Wrapper for bin/validate-policy.sh, which holds the structural checks. Kept so setup/doctor.sh,
# the docs and existing tests that call this path keep working with the same arguments and exit code.
# --offline is passed through and skips the base branch rule probe in the validator.
HERE=$(cd "$(dirname "$0")" && pwd)
REAL="$HERE/../bin/validate-policy.sh"
if [ ! -x "$REAL" ]; then
  echo "validate-policy: bin/validate-policy.sh is missing or not executable" >&2
  exit 2
fi
exec "$REAL" "$@"
