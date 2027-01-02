#!/bin/bash
# tests/merge-suite.sh [REPO_DIR]
# suite-parts: merge-diff-suite.sh merge-gate-suite.sh merge-scoring-suite.sh merge-review-wait-suite.sh merge-approval-suite.sh merge-macos-suite.sh merge-checks-suite.sh merge-rerun-suite.sh
exec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"
