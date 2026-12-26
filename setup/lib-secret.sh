#!/bin/bash
# setup/lib-secret.sh: the one secret-shaped-value check, sourced by setup/init.sh and setup/report.sh.
# Only real secret SHAPES are refused (long token bodies, private key headers), never ordinary names such as task-manager or desk-app.
SECRET_RE='(^|[^A-Za-z0-9])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|lin_(api|oauth)_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,})|-----BEGIN [A-Z ]*PRIVATE KEY-----|[Bb]earer [A-Za-z0-9._~+/=-]{16,}'
looks_like_secret() { printf '%s' "$1" | grep -Eq "$SECRET_RE"; }
