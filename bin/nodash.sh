#!/bin/bash
# nodash.sh REAL_COMMAND ARGS...   run REAL_COMMAND with em dashes and en dashes rewritten to " - " style hyphens in every
# text argument that gets posted (title, body, subject, message, and the contents of --body-file files).
# Used by shim/gh and shim/orca so that any comment, PR, issue or bot message written through them has no em dashes.
REAL=$1; shift
nd() { printf '%s' "$1" | sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g'; }
san_file() { # FILE -> path of a sanitized copy
  local f="$1" t; t=$(mktemp "${TMPDIR:-/tmp}/nodash.XXXXXX"); sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$f" > "$t"; echo "$t"; }
SUB="$1 $2"; ACT=0
case "$REALNAME" in
 gh)   case "$SUB" in "pr comment"|"pr create"|"pr edit"|"pr merge"|"pr review"|"issue comment"|"issue create"|"issue edit") ACT=1;; esac;;
 orca) case "$1 $2 $3" in "linear comment add"|"linear comment edit"|"linear create "*|"linear save-issue "*|"orchestration send "*|"bot item "*|"bot reply "*) ACT=1;; esac
       case "$1 $2" in "linear create"|"linear save-issue"|"orchestration send") ACT=1;; "bot item"|"bot reply") ACT=1;; esac;;
esac
if [ $ACT = 1 ]; then
  ARGS=(); prev=""; TMPS=()
  for a in "$@"; do
    case "$prev" in
      --body|--title|--subject|--message|-b|-t|-m|--comment|--note|--ask|--description) a=$(nd "$a");;
      --body-file|-F|--file|--note-file) if [ "$a" != "-" ] && [ -f "$a" ]; then a=$(san_file "$a"); TMPS+=("$a"); fi;;
      *) case "$a" in --body=*|--title=*|--subject=*|--message=*|--comment=*|--note=*|--description=*) a="${a%%=*}=$(nd "${a#*=}")";; esac;;
    esac
    ARGS+=("$a"); prev="$a"
  done
  trap 'rm -f "${TMPS[@]}"' EXIT
  "$REAL" "${ARGS[@]}"; exit $?
fi
exec "$REAL" "$@"
