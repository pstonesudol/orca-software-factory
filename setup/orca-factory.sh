#!/bin/bash
# orca-factory: one entry point for the factory setup scripts.
# Usage: orca-factory <command> [options]
# Commands:
#   install [options]   install the factory into ~/.orca/software-factory
#   add-repo [options]  append one project to an existing install
#   upgrade [options]   refresh an existing install from this template
#   update [options]    pause intake, wait for running work, upgrade and run doctor
#   doctor [options]    read-only health check of an installed factory
#   setup [options]     guided first-time setup: labels, bots and bot instructions
#   report [options]    write a local bug report file without private details
#   version             show the version of this command and of the installed factory
#   help                show this help
#
# install, add-repo and upgrade run setup/init.sh; update runs setup/update.sh; doctor runs setup/doctor.sh; setup runs setup/setup.sh; report runs setup/report.sh.
# Options and exit codes pass through unchanged, for example: orca-factory install --dry-run.
set -u
unset CDPATH
usage() { sed -n '2,16p' "$SELF" | sed 's/^# \{0,1\}//'; }
resolve_self() { # print the absolute real path of this script, following symbolic links
  local self="$0" hops=0 dir link
  case "$self" in
    */*) ;;
    *) [ -f "$self" ] || self=$(command -v -- "$self" 2>/dev/null) || { echo "orca-factory: cannot locate itself on PATH" >&2; return 1; } ;;
  esac
  while [ -L "$self" ]; do
    hops=$((hops+1))
    if [ "$hops" -gt 40 ]; then
      echo "orca-factory: too many symbolic links while resolving $0" >&2
      return 1
    fi
    dir=$(cd -P "$(dirname "$self")" && pwd) || return 1
    link=$(readlink "$self") || return 1
    case "$link" in
      /*) self="$link" ;;
      *) self="$dir/$link" ;;
    esac
  done
  dir=$(cd -P "$(dirname "$self")" && pwd) || return 1
  printf '%s\n' "$dir/$(basename "$self")"
}
SELF="$(resolve_self)" || exit 1
ROOT="$(cd "$(dirname "$SELF")/.." && pwd -P)" || exit 1
if [ ! -f "$ROOT/setup/init.sh" ] || [ ! -f "$ROOT/setup/doctor.sh" ] || [ ! -f "$ROOT/setup/setup.sh" ]; then
  echo "orca-factory: broken install at $ROOT: missing setup/init.sh, setup/doctor.sh or setup/setup.sh" >&2
  exit 1
fi
. "$ROOT/setup/lib-version.sh" || { echo "orca-factory: missing setup/lib-version.sh under $ROOT" >&2; exit 1; }

refuse_extra_subcommand() { # refuse a bare init.sh subcommand word after the wrapped command
  local a
  for a in "$@"; do
    case "$a" in
      -*) ;;
      add-repo|upgrade|update)
        echo "orca-factory: unexpected subcommand '$a'; run 'orca-factory $a' instead" >&2
        exit 2;;
    esac
  done
}

print_version() {
  local cmd_ver target manifest installed incomplete
  cmd_ver="$(template_version)"
  if [ -n "$cmd_ver" ]; then
    echo "orca-factory $cmd_ver ($SELF)"
  else
    echo "orca-factory unknown ($ROOT/VERSION)"
  fi
  target="${SF_TARGET:-$HOME/.orca/software-factory}"
  manifest="$target/snapshot/manifest.json"
  if ! command -v jq >/dev/null 2>&1; then
    echo "installed factory: unknown (jq is not installed)"
    return 0
  fi
  if [ ! -f "$manifest" ]; then
    if [ -f "$target/intake-policy.json" ]; then
      echo "installed factory: unknown ($target, older install with no snapshot/manifest.json)"
      echo "Next step: save $target/intake-policy.json, then run orca-factory install --force to move old files into backups/init-<timestamp>/ and write a fresh snapshot"
    else
      echo "installed factory: not installed ($target)"
      echo "Next step: orca-factory install"
    fi
    return 0
  fi
  installed=$(jq -r '.version // empty' "$manifest" 2>/dev/null)
  incomplete=$(jq -r '.incompleteVersion // empty' "$manifest" 2>/dev/null)
  if [ -n "$incomplete" ]; then
    echo "installed factory ${installed:-unknown}, upgrade to $incomplete not finished"
    echo "Next step: resolve the conflicts the upgrade listed, then run orca-factory upgrade again"
  elif [ -z "$installed" ]; then
    echo "installed factory: unknown"
    echo "Next step: orca-factory upgrade"
  else
    echo "installed factory $installed ($target)"
    if [ -z "$cmd_ver" ]; then
      :
    elif [ "$installed" = "$cmd_ver" ]; then
      echo "This command and the installed factory are both $cmd_ver."
    else
      echo "The installed factory is $installed and this command is $cmd_ver. Next step: orca-factory upgrade"
    fi
  fi
  return 0
}

CMD="${1:-}"
if [ $# -gt 0 ]; then shift; fi
case "$CMD" in
  install)
    refuse_extra_subcommand "$@"
    exec bash "$ROOT/setup/init.sh" "$@"
    ;;
  add-repo)
    refuse_extra_subcommand "$@"
    exec bash "$ROOT/setup/init.sh" add-repo "$@"
    ;;
  upgrade)
    refuse_extra_subcommand "$@"
    exec bash "$ROOT/setup/init.sh" upgrade "$@"
    ;;
  update)
    exec bash "$ROOT/setup/update.sh" "$@"
    ;;
  doctor)
    exec bash "$ROOT/setup/doctor.sh" "$@"
    ;;
  setup)
    refuse_extra_subcommand "$@"
    exec bash "$ROOT/setup/setup.sh" "$@"
    ;;
  report)
    exec bash "$ROOT/setup/report.sh" "$@"
    ;;
  version|--version|-V)
    print_version
    exit 0
    ;;
  help|--help|-h|"")
    usage
    exit 0
    ;;
  *)
    echo "unknown command: $CMD" >&2
    usage >&2
    exit 2
    ;;
esac
