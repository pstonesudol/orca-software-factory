#!/bin/bash
# tests/portable.sh: date and stat helpers for the suites that work with BSD (macOS) and GNU (Linux) tools.
# Sourced by the suites, never run on its own (the name does not match *-suite.sh, so CI does not plan it).
# Bash 3.2 safe (macOS /bin/bash).

utc_ago() { # N UNIT(M minutes, H hours, d days) -> ISO-8601 UTC timestamp N units ago
  local word
  case "$2" in M) word=minutes;; H) word=hours;; d) word=days;; *) return 1;; esac
  date -u -v-"$1$2" +%FT%TZ 2>/dev/null || date -u -d "$1 $word ago" +%FT%TZ
}

epoch_to_iso() { # EPOCH_SECONDS -> ISO-8601 UTC timestamp
  date -u -r "$1" +%FT%TZ 2>/dev/null || date -u -d "@$1" +%FT%TZ
}

iso_epoch() { # ISO-8601 UTC timestamp -> epoch seconds
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || date -u -d "$1" +%s
}

# GNU stat reads -f as "file system status", so the format flag is picked once instead of tried per call.
if stat -f '%m' / >/dev/null 2>&1; then STAT_SNAP=(stat -f '%N %z %m'); else STAT_SNAP=(stat -c '%n %s %Y'); fi
tree_stat() { # DIR -> one "name size mtime" line per path under DIR, sorted by name
  (cd "$1" 2>/dev/null && find . -print0 | sort -z | xargs -0 "${STAT_SNAP[@]}" 2>/dev/null)
}

# _now_ms: milliseconds since the epoch, so wait_for never ends a timeout early through whole-second rounding.
_now_ms() {
  local ms
  ms=$(perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000' 2>/dev/null) || ms=""
  case "$ms" in
    ''|*[!0-9]*) ms=$(($(date +%s) * 1000)) ;;
  esac
  printf '%s\n' "$ms"
}

# wait_for TIMEOUT_SECONDS COMMAND...: poll COMMAND every 50ms until it succeeds or the timeout passes.
# Returns 0 as soon as the command succeeds and 1 once the timeout has passed, never earlier than requested.
wait_for() {
  local timeout="$1" now deadline
  shift
  deadline=$(( $(_now_ms) + timeout * 1000 ))
  while :; do
    "$@" && return 0
    now=$(_now_ms)
    [ "$now" -ge "$deadline" ] && return 1
    sleep 0.05
  done
}

# copy_tree SRC DST: copy SRC to DST with copy on write when the file system offers it, else plain cp -R.
# The copy path is probed once per run and cached in COPY_TREE_MODE so a fallback is not probed per call.
COPY_TREE_MODE=""
_copy_tree_probe() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/ofs-copy-tree.XXXXXX") || { COPY_TREE_MODE=plain; return 0; }
  mkdir -p "$d/src"
  : > "$d/src/f"
  if cp -Rc "$d/src" "$d/a" 2>/dev/null && cmp -s "$d/src/f" "$d/a/f"; then
    COPY_TREE_MODE=clone
  elif cp -R --reflink=auto "$d/src" "$d/b" 2>/dev/null && cmp -s "$d/src/f" "$d/b/f"; then
    COPY_TREE_MODE=reflink
  else
    COPY_TREE_MODE=plain
  fi
  rm -rf "$d"
}
copy_tree() { # SRC DST
  [ -n "$COPY_TREE_MODE" ] || _copy_tree_probe
  case "$COPY_TREE_MODE" in
    clone) cp -Rc "$1" "$2" ;;
    reflink) cp -R --reflink=auto "$1" "$2" ;;
    *) cp -R "$1" "$2" ;;
  esac
}

# git_init_fast DIR [BRANCH]: initialise a throwaway repository on BRANCH without copying sample hooks.
# Bash 3.2 safe; falls back to symbolic-ref in place on a git that rejects -b and never deletes DIR.
git_init_fast() {
  local dir="$1" branch="${2:-main}"
  if git init -q --template= -b "$branch" "$dir" 2>/dev/null; then return 0; fi
  git init -q --template= "$dir" || return 1
  git -C "$dir" symbolic-ref HEAD "refs/heads/$branch"
}

# Linux images can ship gh in /usr/bin, so PATH=/usr/bin:/bin does not hide a real gh the way it does on macOS.
system_tools_without_gh() { # DIR -> fill DIR with links to every /usr/bin and /bin tool except gh, for use as a minimal PATH
  mkdir -p "$1"
  ln -sf /usr/bin/* "$1/"
  [ /bin -ef /usr/bin ] || ln -sf /bin/* "$1/"   # one folder on Linux, two on macOS
  rm -f "$1/gh"
}
