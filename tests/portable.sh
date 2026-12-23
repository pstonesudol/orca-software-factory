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

# Linux images can ship gh in /usr/bin, so PATH=/usr/bin:/bin does not hide a real gh the way it does on macOS.
system_tools_without_gh() { # DIR -> fill DIR with links to every /usr/bin and /bin tool except gh, for use as a minimal PATH
  mkdir -p "$1"
  ln -sf /usr/bin/* "$1/"
  [ /bin -ef /usr/bin ] || ln -sf /bin/* "$1/"   # one folder on Linux, two on macOS
  rm -f "$1/gh"
}
