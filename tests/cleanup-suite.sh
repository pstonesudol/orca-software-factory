#!/bin/bash
# tests/cleanup-suite.sh [REPO_DIR]
# suite-parts: cleanup-workspaces-suite.sh cleanup-released-suite.sh cleanup-handover-suite.sh cleanup-workers-suite.sh cleanup-claims-suite.sh cleanup-stranded-suite.sh
exec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"
