#!/bin/bash
# owner-pause.sh start 1|4|12          pause new work for the owner for 1, 4 or 12 hours
# owner-pause.sh stop                  end the owner's own pause, never one set by an update
# owner-pause.sh -h|--help             print this usage
# The pause lives in state/intake-pause.json through bin/intake-pause.sh. Running stages,
# reviews, fixes and approved merges continue; the pause ends by itself at its expiry.
# Exit codes: 0 done, 1 refused (another owner's pause), 2 bad arguments or unreadable or locked pause state.
# The flag is global, so load lib.sh without requiring a single-project selection or reading the policy.
# shellcheck disable=SC2034 # read by bin/lib.sh when sourced
FACTORY_DEFER_PROJECT=1
PAUSE_CMD="$(dirname "$0")/intake-pause.sh"
if [ ! -x "$PAUSE_CMD" ]; then
  echo "owner-pause: cannot find executable $PAUSE_CMD" >&2
  exit 2
fi
. "$(dirname "$0")/lib.sh"
PAUSE_OWNER="owner"
PAUSE_REASON="owner paused new work"

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }
pause_show() { # sets SHOW_OUT to the show line, returns show's status
  SHOW_OUT=$("$PAUSE_CMD" show)
  SHOW_RC=$?
  return "$SHOW_RC"
}

CMD="${1:-}"
[ $# -gt 0 ] && shift
case "$CMD" in
  start)
    [ $# -eq 1 ] || { usage >&2; exit 2; }
    case "$1" in
      1) MINUTES=60;;
      4) MINUTES=240;;
      12) MINUTES=720;;
      *) usage >&2; exit 2;;
    esac
    "$PAUSE_CMD" set "$PAUSE_OWNER" "$PAUSE_REASON" "$MINUTES"
    rc=$?
    [ "$rc" -eq 0 ] || exit "$rc"
    pause_show || exit "$SHOW_RC"
    EXPIRES_AT=${SHOW_OUT##* }
    printf 'new work is paused until %s\n' "$EXPIRES_AT"
    log "" owner-pause "new work is paused until $EXPIRES_AT"
    exit 0;;
  stop)
    [ $# -eq 0 ] || { usage >&2; exit 2; }
    pause_show
    rc=$?
    if [ "$rc" -eq 1 ]; then
      echo "no pause is active"
      exit 0
    fi
    [ "$rc" -eq 0 ] || exit "$rc"
    CUR_OWNER=${SHOW_OUT%% *}
    EXPIRES_AT=${SHOW_OUT##* }
    if [ "$CUR_OWNER" != "$PAUSE_OWNER" ]; then
      echo "intake is paused by $CUR_OWNER until $EXPIRES_AT; refusing to stop a pause you did not set" >&2
      exit 1
    fi
    "$PAUSE_CMD" clear "$PAUSE_OWNER"
    rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "new work is no longer paused"
      log "" owner-pause "new work is no longer paused"
    fi
    exit "$rc";;
  ""|-h|--help)
    usage
    [ -n "$CMD" ] && exit 0
    exit 2;;
  *)
    echo "owner-pause: unknown command: $CMD" >&2
    usage >&2
    exit 2;;
esac
