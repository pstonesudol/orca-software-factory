#!/bin/bash
# with-lock.sh NAME -- COMMAND...   shorthand for lock.sh with NAME 120 -- COMMAND. Use for runs that bind fixed ports: with-lock.sh e2e -- <e2e command>
# e2e waits for the e2e lock first, then takes the single exclusive e2e place in the shared check queue before it runs.
DIR="$(dirname "$0")"
N=$1; shift 2
if [ "$N" = e2e ]; then
  exec "$DIR/lock.sh" with e2e 120 -- "$DIR/with-check.sh" --exclusive e2e -- "$@"
fi
exec "$DIR/lock.sh" with "$N" 120 -- "$@"
