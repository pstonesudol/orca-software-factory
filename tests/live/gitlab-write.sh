#!/bin/bash
# tests/live/gitlab-write.sh PROJECT_URL
# PREPARED, NOT RUN THIS PHASE: review it, then the owner runs it by hand when ready. Not part of CI. Writes for real
# against a real GitLab project with whatever credentials "glab auth status" already holds on this machine, through
# the actual forge layer (bin/forge.sh: cr_create/cr_comment/cr_label_*/cr_update_from_base), not a hand-rolled
# imitation of it, and through the real bin/review-comment.sh and bin/approval.sh, and bin/merge.sh itself with
# DRY_MERGE=1: the whole point is to prove the real code against the real service.
#
# Touches no commit on main at all. Everything happens on two branches this script creates: a base branch cut from
# main (carrying the CI file), and a work branch cut from that base branch; the merge request this script opens goes
# work -> base, never work -> main, and the owner's own later merge (tests/live/gitlab-merge.sh) also only ever
# merges into the base branch. Main, and merge request 1 on it, are never written to by anything below.
#
# Refuses any project that is not exactly https://gitlab.com/<one group segment>/factory-live-throwaway-20261205: a
# bare host check or a substring check (accepting anything that merely contains that project name) would be too
# loose, so this matches the full path exactly, with no extra segments, no self-hosted host, and no http. The same
# check runs again before every write this script makes, in case a bug anywhere ever let a different value through.
# The project name itself is not a secret (the owner's own choice of name), safe to hardcode; the real account name
# that goes in front of it is only ever supplied at the command line, never written into this file.
set -u
# A portable stand-in for the "timeout" command: some macOS runners (confirmed on GitHub Actions' macos-latest,
# which still ships the older macOS 15 image) have no "timeout" binary at all, only recent macOS versions added
# one. Falls straight through to the real "timeout" wherever it exists, so behaviour there is unchanged; only
# backgrounds and kills the command itself when it is missing, which is enough to get the same exit code (124 on
# a real timeout, the command's own exit code otherwise) without needing a GNU/BSD timeout on PATH.
run_with_timeout() { # SECS CMD... -> same exit-code contract as "timeout SECS CMD..."
  if command -v timeout >/dev/null 2>&1; then
    timeout "$@"
    return $?
  fi
  local secs="$1"; shift
  "$@" &
  local cmd_pid=$!
  # /bin/sleep, not a bare "sleep": a fake "sleep" stub deliberately put ahead of PATH (to make an unrelated
  # internal "sleep 60" instant) must never also swallow this watchdog's own wait, or the watchdog fires at once.
  ( /bin/sleep "$secs"; kill -TERM "$cmd_pid" 2>/dev/null ) &
  local watch_pid=$!
  local rc=0
  wait "$cmd_pid" 2>/dev/null; rc=$?
  kill "$watch_pid" 2>/dev/null; wait "$watch_pid" 2>/dev/null
  [ "$rc" -eq 143 ] && rc=124
  return "$rc"
}
# --resume, before PROJECT_URL or after it: continues the one open factory-write-test merge request this script
# already created on an earlier run (branches and all), instead of opening a second one. Only one test merge request
# is ever allowed to exist at a time; --resume is how a fix gets re-tested without that limit ever being hit twice.
RESUME=0
ARGS=()
for a in "$@"; do case "$a" in --resume) RESUME=1;; *) ARGS+=("$a");; esac; done
PROJECT_URL="${ARGS[0]:?usage: gitlab-write.sh [--resume] PROJECT_URL (the throwaway project only)}"
assert_allowed_project() { # URL -> exits 2 if it is not exactly the one allowed project
  case "$1" in
    https://gitlab\.com/*)
      local rest="${1#https://gitlab.com/}"
      case "$rest" in
        */*/*) echo "refusing: project path has more than one group segment: $1" >&2; exit 2;;
      esac
      case "$rest" in
        */factory-live-throwaway-20261205) ;;
        *) echo "refusing: project is not factory-live-throwaway-20261205: $1" >&2; exit 2;;
      esac
      ;;
    *) echo "refusing: only https://gitlab.com is allowed, got: $1" >&2; exit 2;;
  esac
}
assert_allowed_project "$PROJECT_URL"

D="$(cd "$(dirname "$0")/../.." && pwd)"
REAL_HOME="$HOME"
REAL_GLAB="$(command -v glab)" || { echo "glab not found on PATH" >&2; exit 2; }
# $$ of this top-level process, captured before any subshell exists: stop_now (called from inside api(), which mostly
# runs as part of a "X=$(api ...)" command substitution) needs to kill this exact process, not just the subshell a
# command substitution runs in, or "exit 1" inside it only ends that subshell and the rest of the script carries on
# as if nothing failed. STOPFILE is the same kind of cross-boundary signal for the fact that a stop happened at all:
# a subshell's own "STOPPED=1" variable assignment never reaches this, the top-level, process's environment, but a
# file both sides can see does.
MAINPID=$$
STOPFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-stopped.XXXXXX"); rm -f "$STOPFILE"

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOGFILE="${TMPDIR:-/tmp}/gitlab-write-test-$STAMP.log"
exec > >(tee -a "$LOGFILE") 2>&1
echo "full log of this run: $LOGFILE"

BASE_BRANCH="factory-write-base-$STAMP"
WORK_BRANCH="factory-write-test-$STAMP"
LABEL="factory-live-write-test"
NOTE_PATH="factory-write-test/note.txt"
MARKER_PATH="factory-write-test/marker.txt"
OTHER_PATH="factory-write-test/other.txt"
CI_PATH=".gitlab-ci.yml"
CREATED=()
TMPFACTORY=""
pass=0; fail=0
step() { echo; echo "=== $1 ==="; }
ok()   { echo "PASS  $1"; pass=$((pass+1)); }
bad()  { echo "FAIL  $1"; fail=$((fail+1)); }

# The glab guard: a wrapper placed first on PATH that allows only the subcommands this script actually uses (api on
# this project or "api user", mr create/note create/update/rebase/diff, label create, auth status) and refuses
# everything else by name, including mr accept, mr approve, mr merge, api graphql, and a merge train endpoint, before
# it ever reaches the real glab; on top of that whitelist, it separately refuses anything naming merge request 1 or a
# project other than the one this run was given. This protects against a bug in our own forge-gitlab.sh too, not only
# an operator mistake: every argument forge-gitlab.sh (or anything else on this PATH) passes to "glab" goes through
# this, unconditionally. It also always runs the real glab with HOME set back to the real one: glab's own token lives
# in the macOS keychain, not in its configuration file, so a different HOME (as step 12's temporary factory folder
# uses) can never reach it, confirmed live ("HOME=<temp> GLAB_CONFIG_DIR=<real> glab api user" fails); resetting HOME
# inside the wrapper itself, rather than trying to carry the right config path through every caller, is what actually
# works, and it works regardless of what HOME the caller happens to have.
GUARD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/glab-guard.XXXXXX")
export FACTORY_WRITE_TEST_REAL_GLAB="$REAL_GLAB" FACTORY_WRITE_TEST_PROJECT="$PROJECT_URL" FACTORY_WRITE_TEST_REAL_HOME="$REAL_HOME"
cat > "$GUARD_DIR/glab" <<'WRAP'
#!/bin/bash
REAL="$FACTORY_WRITE_TEST_REAL_GLAB"
REALHOME="$FACTORY_WRITE_TEST_REAL_HOME"
ALLOWED="$FACTORY_WRITE_TEST_PROJECT"
ALLOWED_SUFFIX="${ALLOWED#https://gitlab.com/}"
PFX="projects/$(printf '%s' "$ALLOWED_SUFFIX" | sed 's#/#%2F#g')"
refuse() { echo "glab-guard: refused: $*" >&2; echo "glab-guard: argv was: $0 $*" >&2; exit 90; }
# bin/forge-gitlab.sh's own writes are all "glab api ENDPOINT -X METHOD ... --input FILE" now, never a "glab mr"/
# "glab label" subcommand (glab 1.134.0's own "mr create" was confirmed live to inspect the current directory's git
# remotes even with -R given, and refuse when none of them are GitLab); so this wrapper only ever allows "api" (plus
# "auth status", used once for the preflight sign-in check) and refuses every other subcommand outright, including
# every "mr"/"label" one -- there is no longer a reason for any of them to appear here at all.
case "$1" in
  api) ;;
  auth) [ "$2" = status ] || refuse "an unexpected glab auth subcommand is never allowed through this wrapper: $2"; exec env HOME="$REALHOME" "$REAL" "$@";;
  *) refuse "an unexpected glab subcommand is never allowed through this wrapper (no glab mr or glab label subcommand is ever sent any more): $1";;
esac
EP="$2"
METHOD="GET"; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; esac
  prevarg="$a"
done
for a in "$@"; do
  case "$a" in
    # Round 8's cr_checks (bin/forge-gitlab.sh's own _gl_pipeline_failure_reason) tries a GraphQL read for the headPipeline's
    # own failureReason text, best effort only, never fatal if it fails; this wrapper refuses it like every other GraphQL
    # call, on purpose, so when it runs through this guard the stop_now message below is the plain "ended with no jobs"
    # one, with no specific reason text. The reason text itself is never needed to stop the run safely.
    graphql|graphql\?*) refuse "glab api graphql is never allowed through this wrapper";;
  esac
  case "$a" in
    *merge_trains*) refuse "a merge train endpoint is never allowed through this wrapper: $a";;
  esac
  case "$a" in
    *merge_requests/*/merge|*merge_requests/*/merge\?*)
      refuse "an API call to a merge endpoint is never allowed: $a";;
  esac
  case "$a" in
    *merge_requests/1|*merge_requests/1\?*|*merge_requests/1\&*|*merge_requests/1/*)
      refuse "merge request 1 is never touched through this wrapper: $a";;
  esac
  case "$a" in
    1) refuse "a bare argument of 1 (a merge request number) is never allowed through this wrapper";;
  esac
  case "$a" in
    projects/*)
      case "$a" in "$PFX"|"$PFX"/*|"$PFX"\?*) ;;
        *) refuse "a project other than the one this run was given is never allowed: $a";;
      esac
      ;;
  esac
done
# Allow-list, checked by method and endpoint together, never by subcommand: everything bin/forge-gitlab.sh's cr_*
# functions and this script's own direct "api" calls use, and nothing else, including a merge (refused above by
# endpoint already, kept out of this list too as a second, independent line of defense).
case "$METHOD $EP" in
  "GET user") ;;
  "GET $PFX") ;;
  "PUT $PFX") ;;
  "GET $PFX/repository/branches/"*) ;;
  "GET $PFX/repository/files/"*) ;;
  "POST $PFX/repository/branches") ;;
  "POST $PFX/repository/commits") ;;
  "GET $PFX/pipelines/"*"/jobs"*) ;;
  "GET $PFX/pipelines/"*"/trigger_jobs"*) ;;
  "GET $PFX/pipelines/"*"/bridges"*) ;;
  "GET $PFX/labels"*) ;;
  "POST $PFX/labels") ;;
  "POST $PFX/merge_requests") ;;
  # --resume's own cr_list call (GET .../merge_requests?per_page=100&state=opened, to find the one open merge request
  # this script already created): confirmed live this was missing from this allow-list (the first real --resume run
  # ever made against the guard, since the stub test's own stub is far more permissive and never caught the gap).
  # The "?" right after "merge_requests" (never a "/", which every single-MR case above already has its own entry
  # for) is what keeps this from ever matching a single merge request path such as merge_requests/2 by accident.
  "GET $PFX/merge_requests?"*) ;;
  "GET $PFX/merge_requests/"[0-9]*"/notes"*) ;;
  "POST $PFX/merge_requests/"[0-9]*"/notes") ;;
  # --resume's own cleanup of a stale factory-review/factory-approve note left by an earlier attempt (see above).
  "DELETE $PFX/merge_requests/"[0-9]*"/notes/"[0-9]*) ;;
  "GET $PFX/merge_requests/"[0-9]*"/discussions"*) ;;
  "POST $PFX/merge_requests/"[0-9]*"/discussions") ;;
  "PUT $PFX/merge_requests/"[0-9]*"/discussions/"*) ;;
  "GET $PFX/merge_requests/"[0-9]*"/diffs"*) ;;
  "PUT $PFX/merge_requests/"[0-9]*"/rebase") ;;
  "GET $PFX/merge_requests/"[0-9]*) ;;
  "PUT $PFX/merge_requests/"[0-9]*) ;;
  *) refuse "an unexpected endpoint/method combination is never allowed through this wrapper: $METHOD $EP";;
esac
exec env HOME="$REALHOME" "$REAL" "$@"
WRAP
chmod +x "$GUARD_DIR/glab"
export PATH="$GUARD_DIR:$PATH"
[ "$(command -v glab)" = "$GUARD_DIR/glab" ] || { echo "the guard wrapper is not first on PATH; refusing to continue" >&2; exit 2; }
echo "glab guard wrapper installed: $GUARD_DIR/glab (real glab: $REAL_GLAB)"

echo "checking (read only) that the wrapper still reaches GitLab when the caller's own HOME is not the real one, since step 12 runs merge.sh with a temporary HOME"
TESTHOME_CHECK=$(mktemp -d "${TMPDIR:-/tmp}/glwrite-homecheck.XXXXXX")
# stdout and stderr kept apart, the same as api()'s own rule: glab 1.134.0 can print a notice to stderr (an
# update-available check, for one) even on an otherwise successful call, which a "2>&1" here would merge into the
# JSON on stdout and could make this preflight check fail for a reason that has nothing to do with the wrapper.
WHOAMICHECK_ERRF=$(mktemp "${TMPDIR:-/tmp}/glwrite-whoamierr.XXXXXX")
WHOAMI_CHECK=$(HOME="$TESTHOME_CHECK" glab api user --hostname "gitlab.com" 2>"$WHOAMICHECK_ERRF" | jq -r '.username // empty' 2>/dev/null)
rm -rf "$TESTHOME_CHECK" "$WHOAMICHECK_ERRF"
[ -n "$WHOAMI_CHECK" ] || { echo "the guard wrapper could not reach GitLab with a different HOME; glab's token lives in the keychain, which needs the real HOME, and the wrapper is supposed to reset it. Fix the wrapper before continuing." >&2; exit 2; }
echo "confirmed: the wrapper reaches GitLab from a different HOME (signed in as <redacted>)"

export FORGE=gitlab
. "$D/bin/forge.sh" || exit 2
_gl_split "$PROJECT_URL"; ENC="$GL_ENC"; HOST="$GL_HOST"

# api ENDPOINT [flags...] -> raw glab api output on stdout. Keeps stdout and stderr apart even on failure (a stray
# notice glab prints to stderr on an otherwise successful call must never be read as part of the JSON on stdout; see
# bin/forge-gitlab.sh's _gl_get for the same rule): stderr goes to a temp file, read only to report a failure. Never
# silently swallows an error either way. stop_now kills the whole script, not just this subshell: most calls to api()
# happen inside a "X=$(api ...)" command substitution, where a plain "exit" only ends that subshell, and the rest of
# the script would otherwise carry on as if the call had succeeded.
api() {
  assert_allowed_project "$PROJECT_URL"
  local out rc errf err
  errf=$(mktemp "${TMPDIR:-/tmp}/glwrite-apierr.XXXXXX")
  out=$(glab api "$@" --hostname "$HOST" 2>"$errf"); rc=$?
  err=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ $rc -ne 0 ]; then
    echo "GitLab API call failed (exit $rc): glab api $* --hostname $HOST" >&2
    echo "GitLab's response: $out" >&2
    echo "glab's own error: $err" >&2
    stop_now "a required step failed: $*"
  fi
  printf '%s' "$out"
}
# w CR_FUNC ARGS...   re-validates the project right before every cr_* write this script makes, then runs it. Checks
# the real exit code too and stops the whole script (see stop_now) the same way api() does, for the same reason: most
# calls to w are also inside a command substitution.
w() {
  assert_allowed_project "$PROJECT_URL"
  local out rc
  out=$("$@"); rc=$?
  [ $rc -eq 0 ] || stop_now "a required write failed (exit $rc): $*"
  printf '%s' "$out"
}

# gl_create/gl_update PATH CONTENT, gl_delete PATH -> one commit action object, on stdout. Built with jq --arg, never
# by hand-splicing strings into JSON text: a file path or a file's content containing a double quote, a backslash or
# a real newline would otherwise either break the JSON outright (GitLab, like any strict JSON parser, then refuses
# the whole request) or, for a literal "\n" typed into a bash string instead of an actual newline, get written to the
# file as the two characters backslash-n rather than a line break. jq's --arg always produces valid, correctly
# escaped JSON for whatever string it is given, so neither mistake is possible here.
gl_create() { jq -nc --arg p "$1" --arg c "$2" '{action:"create", file_path:$p, content:$c}'; }
gl_update() { jq -nc --arg p "$1" --arg c "$2" '{action:"update", file_path:$p, content:$c}'; }
gl_delete() { jq -nc --arg p "$1" '{action:"delete", file_path:$p}'; }
# post_commit BRANCH MESSAGE ACTION_JSON... -> the new commit's sha, or empty on failure. Sends the whole request
# body as one pre-built JSON document, via --input, never through -f/-F: those fields are glab's own placeholder
# substitution syntax (:branch, :namespace, :repo, and so on, documented in "glab api --help"), expanded inside
# both the endpoint and field values, including inside a JSON array or object field value; a commit message or a
# file's content that happens to contain a literal ":branch" (plausible here, since one of this script's own test
# files is literally about a branch update) would otherwise be silently rewritten before GitLab ever sees it.
# --input sends the body exactly as given, with no such substitution anywhere in it.
post_commit() {
  local branch="$1" msg="$2" bodyfile out
  shift 2
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glwrite-commit.XXXXXX")
  { for a in "$@"; do printf '%s\n' "$a"; done; } | jq -s --arg b "$branch" --arg m "$msg" '{branch:$b, commit_message:$m, actions:.}' > "$bodyfile"
  out=$(api "projects/$ENC/repository/commits" -X POST -H 'Content-Type: application/json' --input "$bodyfile" | jq -r '.id // empty')
  rm -f "$bodyfile"
  printf '%s' "$out"
}

# gl_discussion_create/gl_discussion_resolve: a discussion thread, unlike a plain note (cr_comment, the notes
# endpoint), is resolvable, so this script can open one on purpose and prove cr_unresolved_threads actually counts
# it, then resolve it and prove the count drops back down. Neither bin/forge-gitlab.sh nor any other script needs
# this, so it lives here, not as a new cr_* function.
gl_discussion_create() { # TEXT -> discussion id on stdout
  local text bodyfile raw
  text=$(printf '%s' "$1" | tr -d '\r' | sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' -e 's#^/# /#')
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glwrite-disc.XXXXXX")
  jq -nc --arg b "$text" '{body:$b}' > "$bodyfile"
  raw=$(api "projects/$ENC/merge_requests/$MRNUM/discussions" -X POST -H 'Content-Type: application/json' --input "$bodyfile")
  rm -f "$bodyfile"
  printf '%s' "$raw" | jq -r '.id'
}
gl_discussion_resolve() { # ID
  local bodyfile
  bodyfile=$(mktemp "${TMPDIR:-/tmp}/glwrite-disc.XXXXXX")
  echo '{"resolved":true}' > "$bodyfile"
  api "projects/$ENC/merge_requests/$MRNUM/discussions/$1" -X PUT -H 'Content-Type: application/json' --input "$bodyfile" >/dev/null
  rm -f "$bodyfile"
}

ORIG_BAL=""
ONEXIT_DONE=0
STOPPED=0
# Every line goes to stderr (>&2), never plain stdout: on_exit can run as a signal trap interrupting a statement
# whose own stdout is redirected (for example "api ... >/dev/null"), and a trap handler inherits whatever
# redirection was active at the moment it fires. A plain "echo" here would then silently vanish into that same
# /dev/null instead of ever reaching the log, exactly like the rest of on_exit's own output already (correctly)
# does via >&2.
print_cleanup() {
  echo >&2
  echo "================================================================" >&2
  echo "Created (clean these up when you are done looking at the result):" >&2
  for c in "${CREATED[@]:-}"; do [ -n "$c" ] && echo "  - $c" >&2; done
  echo >&2
  echo "Cleanup:" >&2
  if [ -n "${MRNUM:-}" ]; then
    echo "  glab mr close $MRNUM -R \"$PROJECT_URL\"   # or: glab api -X DELETE \"projects/$ENC/merge_requests/$MRNUM\" --hostname $HOST (owner/maintainer only); delete the branches only after that" >&2
  else
    echo "  (no merge request existed yet; this run's own branches, if they existed, were already deleted above)" >&2
  fi
  echo "  glab api -X DELETE \"projects/$ENC/labels/$LABEL\" --hostname $HOST" >&2
  echo "  (nothing was ever committed to main, so there is nothing to clean up there)" >&2
  echo "full log: $LOGFILE" >&2
}
# Restores builds_access_level, checks that it actually worked (never trusts the write call's own exit code alone:
# reads the value back), removes the temporary factory folder (so a killed merge.sh's lock cannot linger and block a
# later run; see bin/lock.sh, which never times out its own stale-lock check against a folder that no longer exists)
# and the guard folder, in that order, only after the restore. Guarded against running twice (EXIT fires after INT
# or TERM's own exit too).
on_exit() {
  local rc=$?
  [ "$ONEXIT_DONE" = 1 ] && return
  ONEXIT_DONE=1
  # stop_now sends itself SIGTERM to unwind out of a failed command substitution; bash can deliver that signal (and
  # so run this trap) before stop_now's own "exit 1" line ever executes, in which case "$?" above is whatever the
  # last ordinary command happened to return (often 0), not the failure stop_now exists to report. A plain variable
  # cannot carry this: stop_now usually runs inside the subshell a command substitution creates, and a subshell's
  # own assignments never reach back into this, the top-level, process. STOPFILE does, since both sides see the
  # same file, so the exit code here is never laundered back to success by either of those two gaps.
  { [ "$STOPPED" = 1 ] || [ -e "$STOPFILE" ]; } && rc=1
  if [ -n "$ORIG_BAL" ]; then
    glab api "projects/$ENC" -X PUT -f "builds_access_level=$ORIG_BAL" --hostname "$HOST" >/dev/null 2>&1
    local restore_rc=$? check
    check=$(glab api "projects/$ENC" --hostname "$HOST" 2>/dev/null | jq -r '.builds_access_level // empty')
    if [ $restore_rc -ne 0 ] || [ "$check" != "$ORIG_BAL" ]; then
      echo "################################################################" >&2
      echo "WARNING: builds_access_level was NOT confirmed restored to $ORIG_BAL (reads back as: ${check:-unknown}, restore call exit $restore_rc)." >&2
      echo "Restore it yourself:" >&2
      echo "  glab api \"projects/$ENC\" -X PUT -f builds_access_level=$ORIG_BAL --hostname $HOST" >&2
      echo "################################################################" >&2
    else
      echo "builds_access_level confirmed restored to $ORIG_BAL" >&2
    fi
  fi
  # No merge request was ever opened (this run stopped at or before step 4, or --resume itself never found one to
  # continue): this run's own base and work branches, if either was actually created, are deleted here rather than
  # only suggested to a human, so a plain retry (not even --resume) never finds them still lying around.
  if [ -z "${MRNUM:-}" ] && [ -n "${ENC:-}" ]; then
    [ -n "${BASE_BRANCH:-}" ] && glab api -X DELETE "projects/$ENC/repository/branches/$BASE_BRANCH" --hostname "$HOST" >/dev/null 2>&1
    [ -n "${WORK_BRANCH:-}" ] && glab api -X DELETE "projects/$ENC/repository/branches/$WORK_BRANCH" --hostname "$HOST" >/dev/null 2>&1
    echo "no merge request existed yet when this run ended; deleted its own branches ($BASE_BRANCH, $WORK_BRANCH) if they existed" >&2
  fi
  [ -n "$TMPFACTORY" ] && rm -rf "$TMPFACTORY"
  [ -n "${GUARD_DIR:-}" ] && rm -rf "$GUARD_DIR"
  rm -f "$STOPFILE"
  print_cleanup
  exit $rc
}
stop_now() { echo "STOPPING: $1" >&2; STOPPED=1; touch "$STOPFILE" 2>/dev/null; kill -TERM "$MAINPID" 2>/dev/null; exit 1; }
trap on_exit EXIT INT TERM

echo "merge request 1 is never addressed anywhere below, nor read at all: the glab guard wrapper already installed above refuses any glab call that even names it, so this script never tries."

step "1. read and switch on CI (builds_access_level), with a trap to restore it no matter how this script ends"
ORIG_BAL=$(api "projects/$ENC" | jq -r '.builds_access_level // empty')
[ -n "$ORIG_BAL" ] || stop_now "could not read the project's current builds_access_level"
echo "original builds_access_level: $ORIG_BAL"
api "projects/$ENC" -X PUT -f builds_access_level=enabled >/dev/null
echo "builds_access_level is now enabled; it will be restored to $ORIG_BAL when this script ends, including on an error or Ctrl-C"

if [ "$RESUME" = 0 ]; then
step "2. base branch $BASE_BRANCH from main, with the CI file and the two test files"
MAIN_HEAD=$(api "projects/$ENC/repository/branches/main" | jq -r '.commit.id // empty')
[ -n "$MAIN_HEAD" ] || stop_now "could not read main's current head"
BR=$(api "projects/$ENC/repository/branches" -X POST -f branch="$BASE_BRANCH" -f ref=main | jq -r '.name // empty')
[ "$BR" = "$BASE_BRANCH" ] || stop_now "could not create base branch $BASE_BRANCH"
CREATED+=("branch: $BASE_BRANCH (cut from main, never touches main itself)")
# A real newline-containing bash string, not a literal backslash-n sequence: jq's --arg (inside gl_create, above)
# writes whatever this variable holds, byte for byte, as the file's content, so a literal "\n" typed here would
# land in the committed file as the two characters backslash-n, never as a line break. $CI_PIPELINE_SOURCE and the
# other GitLab CI variables are backslash-escaped so bash leaves them alone; $MARKER_PATH is this script's own
# variable and is meant to expand.
CIYAML="workflow:
  rules:
    - if: \$CI_PIPELINE_SOURCE == \"merge_request_event\"
    - if: \$CI_COMMIT_BRANCH && \$CI_OPEN_MERGE_REQUESTS
      when: never
    - if: \$CI_COMMIT_BRANCH
image: alpine:3.20
factory-test:
  script:
    - test -f $MARKER_PATH
"
CM1=$(post_commit "$BASE_BRANCH" "factory write test: CI file and baseline test files on $BASE_BRANCH" \
  "$(gl_create "$CI_PATH" "$CIYAML")" "$(gl_create "$NOTE_PATH" "base content v1
")" "$(gl_create "$MARKER_PATH" "ok
")")
[ -n "$CM1" ] || stop_now "could not commit the CI file and baseline files to $BASE_BRANCH"
ok "base branch and its baseline commit created: $CM1"

step "3. work branch $WORK_BRANCH from the base branch, with its own edit of $NOTE_PATH (used by the conflict test later)"
BR=$(api "projects/$ENC/repository/branches" -X POST -f branch="$WORK_BRANCH" -f ref="$BASE_BRANCH" | jq -r '.name // empty')
[ "$BR" = "$WORK_BRANCH" ] || stop_now "could not create work branch $WORK_BRANCH"
CREATED+=("branch: $WORK_BRANCH (cut from $BASE_BRANCH)")
CM2=$(post_commit "$WORK_BRANCH" "factory write test: work branch edit of $NOTE_PATH" "$(gl_update "$NOTE_PATH" "work content v1
")")
[ -n "$CM2" ] || stop_now "could not commit to $WORK_BRANCH"
ok "work branch and its own commit created: $CM2"

step "4. open one merge request, $WORK_BRANCH -> $BASE_BRANCH, through cr_create (the real function bin/pr.sh calls)"
BODYFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-body.XXXXXX"); printf 'Factory live write test. See tests/live/gitlab-write.sh. Safe to close/delete; never merge by hand, use tests/live/gitlab-merge.sh.\n' > "$BODYFILE"
MRURL=$(w cr_create "$PROJECT_URL" "$BASE_BRANCH" "$WORK_BRANCH" "Factory live write test $STAMP (do not merge by hand)" "$BODYFILE" | tail -1)
rm -f "$BODYFILE"
MRNUM="${MRURL##*/}"
case "$MRNUM" in ''|*[!0-9]*) stop_now "cr_create did not return a usable merge request number (got: $MRURL)";; esac
[ "$MRNUM" != "1" ] || stop_now "the new merge request would be #1, which this script must never touch"
ok "merge request opened: !$MRNUM ($MRURL)"
CREATED+=("merge request: !$MRNUM ($MRURL), $WORK_BRANCH -> $BASE_BRANCH")
else
step "2-4 (--resume). finding the one open merge request this script already created, instead of opening a second one"
RLIST=$(cr_list "$PROJECT_URL" number,headBranch,baseBranch --state open --limit 100)
RCANDIDATES=$(printf '%s' "$RLIST" | jq -c '[.[] | select((.headBranch|startswith("factory-write-test-")) and (.baseBranch|startswith("factory-write-base-")))]')
RCOUNT=$(printf '%s' "$RCANDIDATES" | jq 'length')
if [ "$RCOUNT" != 1 ]; then
  echo "--resume found $RCOUNT open merge request(s) matching this script's own naming, need exactly 1 to resume. Candidates:" >&2
  printf '%s' "$RCANDIDATES" | jq . >&2
  stop_now "--resume is not possible: run without --resume to start a fresh one, or resolve the ambiguity by hand first"
fi
MRNUM=$(printf '%s' "$RCANDIDATES" | jq -r '.[0].number')
BASE_BRANCH=$(printf '%s' "$RCANDIDATES" | jq -r '.[0].baseBranch')
WORK_BRANCH=$(printf '%s' "$RCANDIDATES" | jq -r '.[0].headBranch')
case "$MRNUM" in ''|*[!0-9]*|1) stop_now "--resume found an unusable merge request number: $MRNUM";; esac
CREATED+=("merge request: !$MRNUM (resumed), $WORK_BRANCH -> $BASE_BRANCH")
ok "resuming merge request !$MRNUM: $WORK_BRANCH -> $BASE_BRANCH"
# Reset note.txt on both branches to the state a fresh run starts from: an earlier attempt that got as far as
# steps 11b/11c/11d (which edit it on the base branch) could otherwise leave the branches in a state later steps
# never expect. Both branches are known to already have this file (it is created in step 2, which only runs once,
# before any merge request, hence before --resume could ever apply), so "update" is always the right action here.
post_commit "$BASE_BRANCH" "factory write test: --resume, reset $NOTE_PATH on $BASE_BRANCH" "$(gl_update "$NOTE_PATH" "base content v1
")" >/dev/null
post_commit "$WORK_BRANCH" "factory write test: --resume, reset $NOTE_PATH on $WORK_BRANCH" "$(gl_update "$NOTE_PATH" "work content v1
")" >/dev/null
# marker.txt is removed by step 9 and restored by step 10: an earlier attempt that stopped in between those two
# would otherwise leave it missing. Checked first (a plain, non-fatal read, not through api(), which would stop
# the whole script on the 404 a missing file gives), then created or updated, whichever actually applies.
MARKER_EXISTS=$(glab api "projects/$ENC/repository/files/$(printf '%s' "$MARKER_PATH" | sed 's#/#%2F#g')?ref=$WORK_BRANCH" --hostname "$HOST" 2>/dev/null | jq -r '.file_name // empty')
if [ -n "$MARKER_EXISTS" ]; then
  post_commit "$WORK_BRANCH" "factory write test: --resume, ensure $MARKER_PATH on $WORK_BRANCH" "$(gl_update "$MARKER_PATH" "ok
")" >/dev/null
else
  post_commit "$WORK_BRANCH" "factory write test: --resume, ensure $MARKER_PATH on $WORK_BRANCH" "$(gl_create "$MARKER_PATH" "ok
")" >/dev/null
fi
# Confirmed live: an earlier attempt that reached step 12 (bin/merge.sh's own dry run) can leave a real factory
# review comment and a factory-approve comment behind; the note.txt content this script resets to is the same every
# run, so bin/merge.sh's own "the diff is unchanged, carry the review over" logic (intentional there, for a real
# branch update) would otherwise treat that stale review as still approved here, making steps 12a/12b exercise the
# carried-over path instead of the fresh "no review yet"/"review but no approval" ones they actually test. Deleting
# both kinds of note here, every time, is what makes 12a-12c's own assumptions hold again on a second run.
# Deleted highest id first: GitLab's own note ids are permanent, unaffected by deleting another one, but this
# matters for the stub this script is tested against, where a note's id is a 1-based line position; deleting the
# highest one first never disturbs the position of any lower one still waiting to be deleted in the same loop.
for NID in $(cr_list_comments "$PROJECT_URL" "$MRNUM" | jq -r '[.[] | select((.body|startswith("<!-- factory-review:v1")) or (.body=="factory-approve")) | .id] | sort | reverse | .[]'); do
  api "projects/$ENC/merge_requests/$MRNUM/notes/$NID" -X DELETE >/dev/null
done
# Confirmed live: the two reset commits just above landed on BASE_BRANCH and WORK_BRANCH separately, so the work
# branch is not yet rebased onto that base commit; step 11a's own check ("the base has not moved" means "the head
# does not change") only tracks moves made later, within this run's own 11b/11c, so it would otherwise see this
# pending rebase and wrongly report it as a bug. Absorbing it here, once, right after the reset, is what actually
# makes "the base has not moved" true again by the time 11a runs.
w cr_update_from_base "$PROJECT_URL" "$MRNUM" >/dev/null
fi

step "5. a plain comment, through cr_comment"
cr_comment "$PROJECT_URL" "$MRNUM" --body "Factory live write test: plain comment. Authored by AI"; RC5=$?
[ $RC5 -eq 0 ] || bad "posting the plain comment failed (exit $RC5)"
FOUND=$(cr_list_comments "$PROJECT_URL" "$MRNUM" | jq -r '[.[] | select(.body | startswith("Factory live write test: plain comment"))] | length')
[ "${FOUND:-0}" -ge 1 ] && ok "the plain comment is readable back through cr_list_comments" || bad "the plain comment did not show up through cr_list_comments"

step "6. SECURITY (item 1): a comment with CR+/estimate and a plain /estimate must never change the time estimate"
BEFORE=$(api "projects/$ENC/merge_requests/$MRNUM" | jq -r '.time_stats.time_estimate // 0')
cr_comment "$PROJECT_URL" "$MRNUM" --body $'Factory live write test: quick action probe.\n\r/estimate 1h\n/estimate 1h\nAuthored by AI'; RC6=$?
[ $RC6 -eq 0 ] || bad "posting the quick-action probe comment failed (exit $RC6)"
POSTED=$(cr_list_comments "$PROJECT_URL" "$MRNUM" | jq -r '[.[] | select(.body | startswith("Factory live write test: quick action probe"))][-1].body // empty')
LINES_OK=$(printf '%s' "$POSTED" | grep -c '/estimate 1h')
[ "$LINES_OK" = 2 ] && ok "the comment was posted and both /estimate lines are present in its body when read back" || bad "the posted comment is missing one or both /estimate lines when read back (found $LINES_OK, body: $POSTED)"
AFTER=$(api "projects/$ENC/merge_requests/$MRNUM" | jq -r '.time_stats.time_estimate // 0')
[ "$BEFORE" = 0 ] && [ "$AFTER" = 0 ] && ok "the time estimate is still 0 after both quick-action attempts (before=$BEFORE, after=$AFTER)" || bad "the time estimate changed (before=$BEFORE, after=$AFTER): the CR or plain /estimate line was not neutralised"

step "6b. LIVE CHECK: cr_unresolved_threads is 0 after all comments so far, then a thread opened on purpose counts as 1 until it is resolved"
UNRES=$(cr_unresolved_threads "$PROJECT_URL" "$MRNUM")
[ "$UNRES" = 0 ] && ok "cr_unresolved_threads is 0 after only plain notes (cr_comment posts to the notes endpoint, never a resolvable discussion)" || bad "cr_unresolved_threads is $UNRES, not 0, after only plain notes were posted"
DISCID=$(gl_discussion_create "Factory live write test: a thread opened on purpose, to prove cr_unresolved_threads counts it. Authored by AI")
[ -n "$DISCID" ] && [ "$DISCID" != null ] || stop_now "could not open a discussion thread for the unresolved-threads check"
UNRES=$(cr_unresolved_threads "$PROJECT_URL" "$MRNUM")
[ "$UNRES" = 1 ] && ok "cr_unresolved_threads counts the thread opened on purpose (1)" || bad "cr_unresolved_threads is $UNRES, not 1, with one unresolved thread open"
gl_discussion_resolve "$DISCID"
UNRES=$(cr_unresolved_threads "$PROJECT_URL" "$MRNUM")
[ "$UNRES" = 0 ] && ok "cr_unresolved_threads drops back to 0 once the thread is resolved" || bad "cr_unresolved_threads is $UNRES, not 0, after resolving the thread"

step "7. a label: create, add, verify present, remove, verify absent"
# Confirmed live: an earlier run's own label can outlive that run (its own suggested cleanup is only ever printed,
# never run automatically), so GitLab's own label endpoint 409s ("Label already exists") on a plain create. Idempotent
# the same way --resume's own branch/note repairs already are: only create it when it is not already there.
if api "projects/$ENC/labels" | jq -e --arg l "$LABEL" '[.[].name]|index($l)!=null' >/dev/null 2>&1; then
  echo "label $LABEL already exists on the project (left over from an earlier run); not creating it again"
else
  w cr_label_create "$PROJECT_URL" "$LABEL" "FBCA04" "Factory live write test label, safe to delete" >/dev/null
  CREATED+=("label: $LABEL (on the project)")
fi
w cr_label_add "$PROJECT_URL" "$MRNUM" "$LABEL" >/dev/null
HASLABEL=$(cr_view "$PROJECT_URL" "$MRNUM" labels | jq -r --arg l "$LABEL" '.labels | index($l) != null')
[ "$HASLABEL" = true ] && ok "the label is present after cr_label_add" || bad "the label is not present after cr_label_add"
w cr_label_remove "$PROJECT_URL" "$MRNUM" "$LABEL" >/dev/null
HASLABEL=$(cr_view "$PROJECT_URL" "$MRNUM" labels | jq -r --arg l "$LABEL" '.labels | index($l) != null')
[ "$HASLABEL" = false ] && ok "the label is gone after cr_label_remove" || bad "the label is still present after cr_label_remove"

# wait_check DESCRIPTION WANT_STATE -> polls cr_checks for the "factory-test" job's state, up to 10 minutes. Never
# counts a job that cannot start (for example, GitLab wants the account verified before it will run one) as a pass:
# a timeout is reported as "NOT PROVEN" with whatever GitLab's own job/pipeline status says, printed for a human to
# read, not folded into pass or fail.
wait_check() {
  local desc="$1" want="$2" start now st found pid
  start=$(date +%s)
  while :; do
    st=$(cr_checks "$PROJECT_URL" "$MRNUM"); rc=$?
    if [ $rc -ne 0 ]; then bad "$desc (cr_checks itself failed: $st)"; return 1; fi
    found=$(printf '%s' "$st" | jq -r --arg n factory-test '[.[]|select(.name==$n)][0].state // "missing"')
    if [ "$found" = "$want" ]; then ok "$desc ($found)"; return 0; fi
    now=$(date +%s)
    if [ $((now-start)) -ge 600 ]; then
      pid=$(api "projects/$ENC/merge_requests/$MRNUM" | jq -r '.head_pipeline.id // empty')
      echo "NOT PROVEN: $desc did not reach $want within 10 minutes. Last cr_checks: $st" >&2
      if [ -n "$pid" ]; then
        echo "GitLab's own job status for pipeline $pid:" >&2
        api "projects/$ENC/pipelines/$pid/jobs?per_page=100" | jq -c '.[] | {name, status}' >&2
      fi
      bad "$desc (NOT PROVEN; timed out, see the log for GitLab's reported job status, for example an unverified account blocking the runner)"
      return 1
    fi
    sleep 10
  done
}

step "8. CI (item 3): right after the push, cr_checks must not already report a pass for the new head"
# item 5 (round 8): this is the one check, before any of the several CI-dependent steps below (8, 9, 10, 11b, 11d),
# that would otherwise each call wait_check and wait out its own 10 minute budget for a job that will never start.
# cr_checks on GitLab now errors immediately (not after a timeout) for a pipeline that has definitively ended with no
# jobs at all, most commonly an unverified account; this read right here is the first one after the push, so it is
# reused for that upfront stop instead of an extra call of its own (which would consume this stub's own "running
# becomes success on the very next read" simulation one read early, see the pipelines/900/jobs case above).
CHECKS_NOW=$(cr_checks "$PROJECT_URL" "$MRNUM"); CHECKS_NOW_RC=$?
if [ $CHECKS_NOW_RC -ne 0 ]; then stop_now "CI cannot run on this merge request, stopping before any of the CI-dependent steps: $CHECKS_NOW"; fi
FOUND_NOW=$(printf '%s' "$CHECKS_NOW" | jq -r --arg n factory-test '[.[]|select(.name==$n)][0].state // "missing"')
# Confirmed live, now that the account is verified: a trivial pipeline can finish in well under 10 seconds, and the
# several real API round trips this script makes between the push (back in the --resume reset, or step 2-4 on a
# fresh run) and this read are easily enough wall-clock time for that. A "pass" already showing here is no longer
# proof of a bug on its own; what actually matters (cr_checks never reports a stale pipeline's result for a head
# that is not the current one) is confirmed separately below, against the live head sha.
if [ "$FOUND_NOW" = pass ]; then
  LIVEHEAD=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
  PIDSHA=$(api "projects/$ENC/merge_requests/$MRNUM" | jq -r '.head_pipeline.sha // empty')
  [ "$PIDSHA" = "$LIVEHEAD" ] && ok "the pipeline already finished (CI is fast now that the account is verified), but it is genuinely the current head's own pipeline, not a stale one (sha matches)" \
    || bad "cr_checks reported pass for a pipeline sha ($PIDSHA) that does not match the current head ($LIVEHEAD): a stale result"
else
  ok "the pipeline has not already reported a pass immediately after the push (state: $FOUND_NOW)"
fi

step "9. CI: a commit that breaks the job (removes $MARKER_PATH)"
CM3=$(post_commit "$WORK_BRANCH" "factory write test: break the CI job" "$(gl_delete "$MARKER_PATH")")
[ -n "$CM3" ] || stop_now "could not commit the breaking change to $WORK_BRANCH"
wait_check "the broken job is reported as a fail" fail

step "10. CI: a commit that repairs the job (restores $MARKER_PATH)"
CM4=$(post_commit "$WORK_BRANCH" "factory write test: repair the CI job" "$(gl_create "$MARKER_PATH" "ok
")")
[ -n "$CM4" ] || stop_now "could not commit the repair to $WORK_BRANCH"
wait_check "the repaired job is reported as a pass" pass

step "11a. update from base (item 4a): the base has not moved"
HEAD_BEFORE=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
UBS=$(w cr_update_from_base "$PROJECT_URL" "$MRNUM"); rc=$?
HEAD_AFTER=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
[ $rc -eq 0 ] && [ "$UBS" = updated ] && [ "$HEAD_AFTER" = "$HEAD_BEFORE" ] && ok "update from base reports updated with the head unchanged (base had not moved)" || bad "update from base with an unmoved base did not report updated with an unchanged head (rc=$rc, out=$UBS, before=$HEAD_BEFORE, after=$HEAD_AFTER)"

step "11b. update from base (item 4b): the base gets a new commit in another file"
HEAD_BEFORE=$HEAD_AFTER
# An earlier (incomplete) attempt on this same resumed base branch can already have created this file ("A file with
# this name already exists", confirmed live), the same leftover-state problem step 7's label had; check first and
# use update instead of create when it is already there, same as the resume reset above already does for note.txt.
OTHER_EXISTS=$(glab api "projects/$ENC/repository/files/$(printf '%s' "$OTHER_PATH" | sed 's#/#%2F#g')?ref=$BASE_BRANCH" --hostname "$HOST" 2>/dev/null | jq -r '.file_name // empty')
if [ -n "$OTHER_EXISTS" ]; then
  CM5=$(post_commit "$BASE_BRANCH" "factory write test: unrelated base change" "$(gl_update "$OTHER_PATH" "new on the base
")")
else
  CM5=$(post_commit "$BASE_BRANCH" "factory write test: unrelated base change" "$(gl_create "$OTHER_PATH" "new on the base
")")
fi
[ -n "$CM5" ] || stop_now "could not commit the unrelated change to $BASE_BRANCH"
UBS=$(w cr_update_from_base "$PROJECT_URL" "$MRNUM"); rc=$?
HEAD_AFTER=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
[ $rc -eq 0 ] && [ "$UBS" = updated ] && [ "$HEAD_AFTER" != "$HEAD_BEFORE" ] && ok "update from base reports updated with a new head (base had moved): $HEAD_AFTER" || bad "update from base with a moved base did not report updated with a new head (rc=$rc, out=$UBS, before=$HEAD_BEFORE, after=$HEAD_AFTER)"
OTHER_ON_WORK=$(api "projects/$ENC/repository/files/$(printf '%s' "$OTHER_PATH" | sed 's#/#%2F#g')?ref=$WORK_BRANCH" | jq -r '.file_name // empty')
[ "$OTHER_ON_WORK" = "$(basename "$OTHER_PATH")" ] && ok "the base's new file is now visible on the work branch (the new head really is a descendant of the base commit)" || bad "the base's new file is not visible on the work branch after the rebase"
FOUND_NOW=$(cr_checks "$PROJECT_URL" "$MRNUM" | jq -r --arg n factory-test '[.[]|select(.name==$n)][0].state // "missing"')
# See step 8's own note: CI is fast now that the account is verified, so a "pass" already showing here is not
# proof of a bug on its own; what matters is that it is genuinely the rebased head's own pipeline, not a stale one.
if [ "$FOUND_NOW" = pass ]; then
  PIDSHA=$(api "projects/$ENC/merge_requests/$MRNUM" | jq -r '.head_pipeline.sha // empty')
  [ "$PIDSHA" = "$HEAD_AFTER" ] && ok "the pipeline on the rebased head already finished, but it is genuinely this head's own pipeline, not a stale one (sha matches)" \
    || bad "cr_checks reported pass for a pipeline sha ($PIDSHA) that does not match the rebased head ($HEAD_AFTER): a stale result"
else
  ok "cr_checks does not already report a pass right after this rebase, before the new pipeline could have finished (state: $FOUND_NOW)"
fi
wait_check "the pipeline on the rebased head goes green" pass

step "11c. update from base (item 4c): the base gets a commit conflicting with the work branch's own edit"
HEAD_BEFORE=$HEAD_AFTER
CM6=$(post_commit "$BASE_BRANCH" "factory write test: conflicting base change" "$(gl_update "$NOTE_PATH" "base version 2, conflicting with the work branch
")")
[ -n "$CM6" ] || stop_now "could not commit the conflicting change to $BASE_BRANCH"
UBS=$(w cr_update_from_base "$PROJECT_URL" "$MRNUM"); rc=$?
HEAD_AFTER=$(cr_view "$PROJECT_URL" "$MRNUM" headSha | jq -r .headSha)
[ "$UBS" = conflict ] && [ "$HEAD_AFTER" = "$HEAD_BEFORE" ] && ok "update from base reports conflict with the head unchanged" || bad "update from base with a conflicting base did not report conflict with an unchanged head (rc=$rc, out=$UBS, before=$HEAD_BEFORE, after=$HEAD_AFTER)"

step "11d. undo the conflicting base change, then update again: must say updated, not a stale conflict, and the merge request must not go empty"
# Restores the base's own original content ("base content v1"), undoing only the conflicting edit: writing the work
# branch's own content here instead (an earlier, wrong version of this test) makes the base and the work branch agree
# on this file, which a real rebase then sees as no change left to apply at all, dropping the work branch's own
# commit and emptying the merge request's diff entirely (reproduced with plain git: 0 lines). The undo must restore
# the base's own prior state, not reach for the work branch's content.
CM7=$(post_commit "$BASE_BRANCH" "factory write test: undo the conflicting base change" "$(gl_update "$NOTE_PATH" "base content v1
")")
[ -n "$CM7" ] || stop_now "could not commit the undo to $BASE_BRANCH"
UBS=$(w cr_update_from_base "$PROJECT_URL" "$MRNUM"); rc=$?
if [ "$UBS" = conflict ]; then
  bad "update from base still reports conflict after the conflicting change was undone: this is a bug in forge_gitlab_update_from_base (a stale merge_error from the earlier conflict attempt, read again without being cleared); report it, do not fix it blind without seeing this output"
elif [ $rc -eq 0 ] && [ "$UBS" = updated ]; then
  ok "update from base reports updated once the conflict is gone, not a stale conflict"
else
  bad "update from base did not report updated after the undo (rc=$rc, out=$UBS)"
fi
DIFF_NOW=$(cr_diff "$PROJECT_URL" "$MRNUM")
[ -n "$DIFF_NOW" ] && ok "the merge request still has a non-empty diff after the undo" || bad "the merge request's diff is empty after the undo: the work branch's own change was dropped"
FILES_NOW=$(cr_view "$PROJECT_URL" "$MRNUM" files | jq -r --arg p "$NOTE_PATH" '[.files[]?.path] | index($p) != null')
[ "$FILES_NOW" = true ] && ok "$NOTE_PATH is still listed as a changed file after the undo" || bad "$NOTE_PATH is not listed as a changed file after the undo (files: $(cr_view "$PROJECT_URL" "$MRNUM" files | jq -c '[.files[]?.path]'))"
wait_check "the pipeline is green again after the final rebase" pass

step "12. run bin/merge.sh with DRY_MERGE=1 against this merge request, from a temporary factory folder"
echo "the guard wrapper resets HOME to the real one for every glab call, so merge.sh's own temporary HOME below never breaks glab's keychain-based sign-in"
TMPFACTORY=$(mktemp -d "${TMPDIR:-/tmp}/gitlab-write-factory.XXXXXX")
mkdir -p "$TMPFACTORY/.orca/software-factory/state" "$TMPFACTORY/stub-bin"
cat > "$TMPFACTORY/stub-bin/orca" <<'EOS'
#!/bin/bash
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"FWT-1","labels":[]}}}'; exit 0;;
  "linear comment") exit 0;;
esac
exit 0
EOS
chmod +x "$TMPFACTORY/stub-bin/orca"
CO="$TMPFACTORY/co"; mkdir -p "$CO"; git -C "$CO" init -q -b main
# FORGE=github here overrides this script's own exported FORGE=gitlab: setup/init.sh's bootstrap always builds a
# github-shaped policy first (patched to gitlab-shape right below), and its own cr_auth_check call (bin: setup/init.sh)
# takes no repository argument, which only forge_github_auth_check tolerates; inheriting FORGE=gitlab here would send
# it into forge_gitlab_auth_check with nothing to split a host from.
env HOME="$TMPFACTORY" PATH="$GUARD_DIR:$TMPFACTORY/stub-bin:$PATH" FORGE=github \
  PROJECT_NAME="Factory Write Test" GITHUB_REPO="placeholder/placeholder" TEAM=FWT LINEAR_WORKSPACE=fwt \
  CHECKOUT_PATH="$CO" CHECKS_RE='^factory-test$' "$D/setup/init.sh" </dev/null
SF="$TMPFACTORY/.orca/software-factory"
[ -f "$SF/intake-policy.json" ] || stop_now "could not set up the temporary factory folder"
# setup/init.sh's bootstrap always sets .slug from the dummy GITHUB_REPO above ("placeholder"); del(.github) alone
# leaves that stale slug in place, taking precedence over the gitlab-project-derived fallback claim_dir()/lock_dir()
# otherwise use, which would then disagree with the claim directory this script creates by hand right below.
jq --arg host "$HOST" --arg proj "$GL_PROJECT" '.enabled=true | .repositories["Factory Write Test"] |= (del(.github) + {forge:"gitlab",host:$host,project:$proj,baseBranch:"'"$BASE_BRANCH"'",slug:"factory-write-test",requiredCheckCount:1}) | .merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$SF/p.json" && mv "$SF/p.json" "$SF/intake-policy.json"
mkdir -p "$SF/state/claims/factory-write-test/FWT-1"
set_review_approved() { jq --argjson v "$1" '.reviewApproved=$v' "$SF/state/claims/factory-write-test/FWT-1/state.json" > "$SF/state/claims/factory-write-test/FWT-1/state.json.tmp" && mv "$SF/state/claims/factory-write-test/FWT-1/state.json.tmp" "$SF/state/claims/factory-write-test/FWT-1/state.json"; }
echo '{"issue":"FWT-1","stage":"review","reviewApproved":false}' > "$SF/state/claims/factory-write-test/FWT-1/state.json"
# 15 minutes: wait_ci alone can wait for a brand new pipeline to finish (up to 80 tries, 30s apart), and merge.sh's
# own update-from-base step always sleeps a flat 60 seconds before checking CI again; a real timeout here would be a
# real failure of this step, but it has to be generous enough that neither of those ordinary waits ever trips it by
# itself. On the stub this step runs against, a fake "sleep" the stub test harness puts on PATH (not this script,
# which must behave correctly live too) makes those waits instant, so this almost never actually waits that long.
RUN_MERGE() { run_with_timeout 900 env HOME="$TMPFACTORY" PATH="$GUARD_DIR:$TMPFACTORY/stub-bin:$PATH" DRY_MERGE=1 FACTORY_PROJECT="Factory Write Test" "$SF/bin/merge.sh" FWT-1 "$MRNUM" "Factory write test (#$MRNUM)" 2>&1; }

step "12a. without a review comment, merge.sh must refuse (the claim's reviewApproved is set true first, so this is really the missing review comment, not that flag)"
set_review_approved true
OUT=$(RUN_MERGE); rc=$?
[ $rc -ne 0 ] && printf '%s' "$OUT" | grep -q "no factory review comment with verdict APPROVED" && ok "merge.sh refuses for the missing review comment (exit $rc)" || bad "merge.sh did not refuse for the missing review comment (exit $rc): $OUT"
set_review_approved false

step "12b. a real review comment from bin/review-comment.sh must park the merge request as awaiting approval"
RF=$(mktemp "${TMPDIR:-/tmp}/glwrite-rf.XXXXXX"); echo "Factory write test review: looks fine." > "$RF"
QF=$(mktemp "${TMPDIR:-/tmp}/glwrite-qf.XXXXXX"); echo "Factory write test QA: covered." > "$QF"
RCOUT=$(env HOME="$TMPFACTORY" PATH="$GUARD_DIR:$TMPFACTORY/stub-bin:$PATH" FACTORY_PROJECT="Factory Write Test" \
  "$SF/bin/review-comment.sh" FWT-1 "$MRNUM" APPROVED "$RF" "$QF" reviewer-model qa-model 2>&1); RCRC=$?
rm -f "$RF" "$QF"
[ $RCRC -eq 0 ] || { echo "review-comment.sh failed (exit $RCRC): $RCOUT" >&2; stop_now "review-comment.sh failed, see the output above"; }
OUT=$(RUN_MERGE); rc=$?
[ $rc = 5 ] && printf '%s' "$OUT" | grep -q "awaiting approval" && ok "merge.sh parks the merge request as awaiting approval (exit 5)" || bad "merge.sh did not park as awaiting approval (exit $rc): $OUT"

step "12c. the approval comment (factory-approve): approval.sh finds it, then the dry run reaches would squash merge"
w cr_comment "$PROJECT_URL" "$MRNUM" --body "factory-approve" >/dev/null
APOUT=$(env HOME="$TMPFACTORY" PATH="$GUARD_DIR:$TMPFACTORY/stub-bin:$PATH" FACTORY_PROJECT="Factory Write Test" "$SF/bin/approval.sh" FWT-1 "$MRNUM")
printf '%s' "$APOUT" | grep -q "^comment factory-approve" && ok "bin/approval.sh finds the factory-approve comment" || bad "bin/approval.sh did not find the factory-approve comment: $APOUT"
OUT=$(RUN_MERGE); rc=$?
[ $rc = 0 ] && printf '%s' "$OUT" | grep -q "would squash merge" && ok "the dry run reaches would squash merge" || bad "the dry run did not reach would squash merge (exit $rc): $OUT"
rm -rf "$TMPFACTORY"; TMPFACTORY=""

step "final state"
FINAL=$(cr_view "$PROJECT_URL" "$MRNUM" state,mergeable)
echo "merge request !$MRNUM: $FINAL"
echo
echo "RESULT: $pass passed, $fail failed"
echo
echo "This script never merges anything. The owner merges separately, through our own merge function (never a hand-written glab command), by running:"
echo "  $D/tests/live/gitlab-merge.sh \"$PROJECT_URL\""
echo "That accepts only a merge request whose source and target are exactly these two branches (work=$WORK_BRANCH, base=$BASE_BRANCH), shows its details, and asks you to type the merge request number back before it does anything."
[ $fail = 0 ]
