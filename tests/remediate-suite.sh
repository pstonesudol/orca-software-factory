#!/bin/bash
# tests/remediate-suite.sh [REPO_DIR]
# suite-parts: remediate-start-suite.sh remediate-holds-suite.sh remediate-clash-suite.sh remediate-finish-suite.sh remediate-adopt-suite.sh remediate-extra-review-suite.sh remediate-clash-review-suite.sh remediate-clash-merge-suite.sh remediate-handover-suite.sh remediate-rerun-suite.sh
exec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"
