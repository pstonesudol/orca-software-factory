#!/bin/bash
# nodash.sh REAL_COMMAND ARGS...   run REAL_COMMAND with em dashes and en dashes rewritten to " - " style hyphens in every
# text argument that gets posted (title, body, subject, message, and the contents of text files passed with --body-file,
# --text-file, --comment-file, --note-file, --description-file or -F, whether the flag is given as a separate argument
# or in its --flag=value form). --file and --file=PATH are attachments, such as a picture, and are never rewritten: the
# real command receives the caller's own path and name. A text file that cannot be cleaned stops the command with an
# error and a non-zero exit before the real command runs.
# Used by shim/gh and shim/orca so that any comment, PR, issue or bot message written through them has no em dashes.
# shim/glab also runs through this for auth/status-style calls, but every glab write now goes through bin/forge-gitlab.sh's
# own "glab api ... --input" calls with a pre-built JSON body (never a "glab mr"/"glab label" subcommand, which glab
# 1.134.0's own "mr create" showed can depend on the current directory's git remotes), so there is no longer a "mr create"/
# "label create"-style subcommand and flag here to match; the dash cleaning for that text happens inside bin/forge-gitlab.sh
# itself, on the string before it ever becomes part of the JSON body.
REAL=$1; shift
nd() { printf '%s' "$1" | LC_ALL=C sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g'; }
san_file() { # FILE -> path of a sanitized copy, non-zero if it cannot be made
  local f="$1" t
  t=$(mktemp "${TMPDIR:-/tmp}/nodash.XXXXXX") || return 1
  if ! LC_ALL=C sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$f" > "$t"; then
    rm -f "$t"
    return 1
  fi
  printf '%s\n' "$t"
}
SUB="$1 $2"; ACT=0
case "$REALNAME" in
 gh)   case "$SUB" in "pr comment"|"pr create"|"pr edit"|"pr merge"|"pr review"|"issue comment"|"issue create"|"issue edit") ACT=1;; esac;;
 orca) case "$1 $2 $3" in "linear comment add"|"linear comment edit"|"linear create "*|"linear save-issue "*|"orchestration send "*|"bot item "*|"bot reply "*) ACT=1;; esac
       case "$1 $2" in "linear create"|"linear save-issue"|"orchestration send") ACT=1;; "bot item"|"bot reply") ACT=1;; esac;;
esac
if [ $ACT = 1 ]; then
  ARGS=(); prev=""; TMPS=(); t=""; f=""
  trap 'rm -f "${TMPS[@]}"' EXIT
  for a in "$@"; do
    case "$prev" in
      --body|--title|--subject|--message|-b|-t|-m|--comment|--note|--ask|--description|--squash-message) a=$(nd "$a");;
      --body-file|--text-file|--comment-file|--note-file|--description-file|-F)
        if [ "$a" != "-" ] && [ -f "$a" ]; then
          if ! t=$(san_file "$a"); then
            echo "nodash.sh: could not clean text file: $a" >&2
            exit 1
          fi
          a="$t"; TMPS+=("$a")
        fi;;
      *)
        case "$a" in
          --body-file=*|--text-file=*|--comment-file=*|--note-file=*|--description-file=*)
            f="${a#*=}"
            if [ "$f" != "-" ] && [ -f "$f" ]; then
              if ! t=$(san_file "$f"); then
                echo "nodash.sh: could not clean text file: $f" >&2
                exit 1
              fi
              a="${a%%=*}=$t"; TMPS+=("$t")
            fi;;
          --body=*|--title=*|--subject=*|--message=*|--comment=*|--note=*|--description=*|--squash-message=*) a="${a%%=*}=$(nd "${a#*=}")";;
        esac;;
    esac
    ARGS+=("$a"); prev="$a"
  done
  "$REAL" "${ARGS[@]}"; exit $?
fi
exec "$REAL" "$@"
