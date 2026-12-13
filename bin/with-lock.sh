#!/bin/bash
# with-lock.sh NAME -- COMMAND...   shorthand for lock.sh with NAME 120 -- COMMAND. Use for runs that bind fixed ports: with-lock.sh e2e -- <e2e command>
N=$1; shift 2
exec "$(dirname "$0")/lock.sh" with "$N" 120 -- "$@"
