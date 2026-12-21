#!/bin/bash
# docker-ok.sh [--timeout SECONDS]  report whether docker is usable; exit 0 usable, exit 1 not usable; never hangs
# Stdout is one status word: usable, hung, down or missing. A human sentence goes to stderr.
# Timeout: --timeout SECONDS, then $FACTORY_DOCKER_TIMEOUT, then 10. Invalid values exit 2.
# Only the probe's own child pid is ever signalled; no pattern matching against other processes.
TIMEOUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout)
      [ $# -ge 2 ] || { echo "docker-ok: --timeout needs a value" >&2; exit 2; }
      TIMEOUT="$2"; shift 2;;
    --timeout=*)
      TIMEOUT="${1#--timeout=}"; shift;;
    -h|--help)
      sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *)
      echo "docker-ok: unknown argument: $1" >&2; exit 2;;
  esac
done
[ -n "$TIMEOUT" ] || TIMEOUT="${FACTORY_DOCKER_TIMEOUT:-10}"
case "$TIMEOUT" in
  ''|*[!0-9]*) echo "docker-ok: timeout must be a positive integer: $TIMEOUT" >&2; exit 2;;
esac
TIMEOUT=$((10#$TIMEOUT))
if [ "$TIMEOUT" -le 0 ]; then
  echo "docker-ok: timeout must be a positive integer: $TIMEOUT" >&2; exit 2
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "missing"
  echo "docker-ok: docker is not installed" >&2
  exit 1
fi

docker info >/dev/null 2>&1 &
pid=$!
steps=$((TIMEOUT * 10))
i=0
while [ "$i" -lt "$steps" ]; do
  if ! kill -0 "$pid" 2>/dev/null; then
    break
  fi
  sleep 0.1
  i=$((i + 1))
done

if kill -0 "$pid" 2>/dev/null; then
  disown "$pid" 2>/dev/null || true
  kill -TERM "$pid" 2>/dev/null
  j=0
  while kill -0 "$pid" 2>/dev/null && [ "$j" -lt 10 ]; do
    sleep 0.1
    j=$((j + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null
  fi
  echo "hung"
  echo "docker-ok: docker info did not answer within ${TIMEOUT}s; the daemon looks hung" >&2
  exit 1
fi

if wait "$pid" 2>/dev/null; then
  echo "usable"
  exit 0
fi
echo "down"
echo "docker-ok: docker info failed; the daemon is not answering" >&2
exit 1
