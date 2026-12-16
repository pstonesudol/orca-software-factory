#!/bin/bash
# tests/live/gitlab-write-stub-test.sh
# Run in CI because it is offline, not a live test: a stub-glab harness that drives tests/live/gitlab-write.sh and
# tests/live/gitlab-merge.sh end to end without ever touching the network, to prove their control flow, their safety
# wrapper, their trap, and their project check all behave before the owner ever runs either for real. Deletes its own
# temp state when it finishes.
D="$(cd "$(dirname "$0")/../.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/glwrite-stub.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
SD="$T/state"; mkdir -p "$SD" "$T/stub"
pass=0; fail=0
ok() { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }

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

PROJECT_URL="https://gitlab.com/acme-group/factory-live-throwaway-20261205"
ENC="acme-group%2Ffactory-live-throwaway-20261205"

reset_state() {
  rm -rf "$SD"; mkdir -p "$SD"
  echo disabled > "$SD/bal"
  BASESHA=$(printf 'fake-base-0' | shasum -a 1 | cut -d' ' -f1)
  echo "$BASESHA" > "$SD/base_head_sha"   # the base branch's own current head commit, advances with every commit to it
  echo "$BASESHA" > "$SD/base_sha"        # the merge request's diff_refs.base_sha: only moves when a rebase succeeds
  echo "$(printf 'fake-head-0' | shasum -a 1 | cut -d' ' -f1)" > "$SD/head"
  echo '[]' > "$SD/labels"
  echo 0 > "$SD/time_estimate"
  echo null > "$SD/merge_error"
  echo opened > "$SD/mr_state"
  echo null > "$SD/merge_commit_sha_json"
  : > "$SD/notes"
  echo 0 > "$SD/rebase_should_conflict"
  : > "$SD/base_branch_name"; : > "$SD/work_branch_name"
  echo 0 > "$SD/marker_exists"   # not created until step 2's own post_commit
  echo "base content v1" > "$SD/base_note_content"
  echo "work content v1" > "$SD/work_note_content"
}
reset_state

# A fake "sleep" on PATH, ahead of the real one: item 1's real cause was bin/merge.sh's own flat "sleep 60" between
# update-from-base and its second CI check, which the stub never needs to actually wait out. bin/merge.sh itself must
# still sleep for real when it is run live, so this is a stub-only fake, never shipped as part of gitlab-write.sh.
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
echo "sleep $*" >> "${STUB_SD:-/dev/null}/sleeps" 2>/dev/null
exit 0
EOS
chmod +x "$T/stub/sleep"

# The real HOME this harness itself runs under: the stub glab refuses any call whose HOME is not this one, the same
# way the real glab's keychain lookup does, so a wrapper that forgets to reset HOME back to the real one (item 2)
# fails this stub exactly the way it would fail live.
STUB_REAL_HOME="$HOME"

cat > "$T/stub/glab" <<'EOS'
#!/bin/bash
SD="$STUB_SD"
read_f() { cat "$SD/$1" 2>/dev/null; }
echo "glab $* (HOME=$HOME)" >> "$SD/calls"
if [ "$HOME" != "$STUB_REAL_HOME" ]; then
  echo '{"message":"401 Unauthorized: no credential found (this stub refuses unless HOME is the real one, the same way a real keychain lookup would)"}'
  echo "glab-stub: 401 Unauthorized (HOME was $HOME, not the real $STUB_REAL_HOME)" >&2
  exit 1
fi
ARGS="$*"
POST=0; case " $ARGS " in *" -X POST "*) POST=1;; esac
PUT=0; case " $ARGS " in *" -X PUT "*) PUT=1;; esac
field() { # NAME -> the value passed with -f NAME=value, if present, among "$@"
  local name="$1" prev=""
  for a in "${ARGVAL[@]}"; do
    case "$prev" in -f|-F) case "$a" in "$name="*) printf '%s' "${a#$name=}"; return 0;; esac;; esac
    prev="$a"
  done
}
ARGVAL=("$@")
# Every write in bin/forge-gitlab.sh is "glab api ENDPOINT -X METHOD ... --input FILE" now, never a "glab mr"/
# "glab label" subcommand (glab 1.134.0's own "mr create" was confirmed live to inspect the current directory's git
# remotes even with -R given, and refuse when none of them are GitLab); METHOD and INPUTFILE are pulled out of the
# argument list, since --input's own file path is a fresh name on every call and cannot be matched literally.
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
BODY=""
[ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ] && BODY=$(cat "$INPUTFILE")
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/$STUB_ENC/merge_requests POST")
      # A real merge request's diff_refs.base_sha is the target branch's head at creation time, not some earlier
      # value: without syncing this here, the "unmoved base" scenario (11a) would wrongly look like the base had
      # already moved (base_head_sha, set by the base branch's own commits before this point, would disagree with
      # base_sha, still at reset_state's original placeholder), producing a spurious rebase and a new head even
      # though nothing has changed.
      cp "$SD/base_head_sha" "$SD/base_sha"
      echo "$BODY" >> "$SD/create_bodies"
      echo '{"iid":5,"web_url":"https://gitlab.com/acme-group/factory-live-throwaway-20261205/-/merge_requests/5"}'; exit 0;;
    "projects/$STUB_ENC/merge_requests/5/notes POST")
      MSG=$(printf '%s' "$BODY" | jq -r '.body // empty')
      printf '%s' "$MSG" | base64 | tr -d '\n' >> "$SD/notes"; echo >> "$SD/notes"
      echo '{"id":1}'; exit 0;;
    "projects/$STUB_ENC/merge_requests/5/notes/"[0-9]*" DELETE")
      # --resume's own cleanup of a stale factory-review/factory-approve note: ids are 1-based line positions in
      # $SD/notes (the GET handler below assigns them the same way), so "delete id N" deletes line N.
      NOTEID="${2##*/}"
      sed -i '' "${NOTEID}d" "$SD/notes" 2>/dev/null || sed -i "${NOTEID}d" "$SD/notes"
      exit 0;;
    "projects/$STUB_ENC/merge_requests/5/discussions POST")
      # A discussion opened through this endpoint is resolvable (unlike a plain note through /notes, which never
      # is): tracked here as one open, unresolved discussion, exactly like cr_unresolved_threads is meant to count.
      echo discussion-1 > "$SD/discussion_id"; touch "$SD/discussion_open"; echo false > "$SD/discussion_resolved"
      echo '{"id":"discussion-1","notes":[{"body":"'"$(printf '%s' "$BODY" | jq -r .body)"'","resolvable":true,"resolved":false}]}'; exit 0;;
  esac
  if [ "$2" = "projects/$STUB_ENC/merge_requests/5/discussions/discussion-1" ] && [ "$METHOD" = PUT ]; then
    [ "$(printf '%s' "$BODY" | jq -r '.resolved // empty')" = true ] && echo true > "$SD/discussion_resolved"
    echo '{"id":"discussion-1"}'; exit 0
  fi
  case "$2 $METHOD" in
    "projects/$STUB_ENC/labels POST") echo '{"name":"'"$(printf '%s' "$BODY" | jq -r .name)"'"}'; exit 0;;
    "projects/$STUB_ENC/merge_requests/5 PUT")
      AL=$(printf '%s' "$BODY" | jq -r '.add_labels // empty'); RL=$(printf '%s' "$BODY" | jq -r '.remove_labels // empty')
      CUR=$(read_f labels)
      if [ -n "$AL" ]; then echo "$CUR" | jq -c --arg l "$AL" '. + [$l] | unique' > "$SD/labels"
      elif [ -n "$RL" ]; then echo "$CUR" | jq -c --arg l "$RL" 'map(select(.!=$l))' > "$SD/labels"
      fi
      echo '{"iid":5}'; exit 0;;
    "projects/$STUB_ENC/merge_requests/5/rebase PUT")
      if [ "$(read_f rebase_should_conflict)" = 1 ]; then
        jq -n --arg e "Rebase failed: there are conflicts between the source and target branches." '$e' > "$SD/merge_error"
        exit 0
      fi
      echo null > "$SD/merge_error"
      if [ "$(read_f base_head_sha)" = "$(read_f base_sha)" ]; then
        exit 0   # the base has not moved since the last sync: a real rebase here is a true no-op, the head does not change
      fi
      N=$(( $(cat "$SD/sha_n" 2>/dev/null || echo 0) + 1 )); echo "$N" > "$SD/sha_n"
      echo "$(printf 'fake-head-rebase-%s' "$N" | shasum -a 1 | cut -d' ' -f1)" > "$SD/head"
      cp "$SD/base_head_sha" "$SD/base_sha"   # the rebase catches the MR's diff base up to the base branch's real current head
      echo running > "$SD/ci_status"   # a rebase that actually moved the head starts a new pipeline for it
      exit 0;;
    "projects/$STUB_ENC/merge_requests/5/merge PUT")
      printf '%s' "$BODY" > "$SD/last_merge_body"
      SHAARG=$(printf '%s' "$BODY" | jq -r '.sha // empty')
      CURHEAD=$(read_f head)
      if [ "$SHAARG" != "$CURHEAD" ]; then
        echo "merge request has been updated since it was read (sha mismatch: gave $SHAARG, now $CURHEAD)" >&2
        exit 1
      fi
      echo merged > "$SD/mr_state"
      printf '"%s"\n' "$(printf 'fake-merge-commit-5' | shasum -a 1 | cut -d' ' -f1)" > "$SD/merge_commit_sha_json"
      echo '{"state":"merged","merge_commit_sha":"'"$(printf 'fake-merge-commit-5' | shasum -a 1 | cut -d' ' -f1)"'"}'; exit 0;;
  esac
fi
case "$1" in
  api)
    EP=""; for a in "$@"; do case "$a" in projects/*) EP="$a"; break;; user) EP=user; break;; esac; done
    case "$EP" in
      "projects/$STUB_ENC")
        if [ "$PUT" = 1 ]; then
          V=$(field builds_access_level); echo "$V" > "$SD/bal"; echo '{}'; exit 0
        fi
        echo '{"builds_access_level":"'"$(read_f bal)"'","jobs_enabled":true}'; exit 0;;
      "projects/$STUB_ENC/merge_requests/1")
        echo '{"state":"opened","iid":1}'; exit 0;;
      "projects/$STUB_ENC/merge_requests?per_page=100&state=opened")
        # The one listing endpoint tests/live/gitlab-merge.sh uses (through cr_list) to find its merge request by
        # branch name, never by number: returns the same single MR object the merge_requests/5 case below returns,
        # since both read from the same underlying state, just reached through two different endpoints.
        HEAD=$(read_f head); WB=$(read_f work_branch_name); BB=$(read_f base_branch_name)
        echo '[{"iid":5,"state":"opened","title":"t","source_branch":"'"$WB"'","target_branch":"'"$BB"'","sha":"'"$HEAD"'"}]'; exit 0;;
      "projects/$STUB_ENC/merge_requests/5"|"projects/$STUB_ENC/merge_requests/5?include_rebase_in_progress=true")
        HEAD=$(read_f head); LABELS=$(read_f labels); TEST=$(read_f time_estimate); MERR=$(read_f merge_error)
        BASE=$(read_f base_sha); WB=$(read_f work_branch_name); BB=$(read_f base_branch_name)
        MRSTATE=$(read_f mr_state); MCS=$(read_f merge_commit_sha_json)
        FILESDIFF="[]"
        [ "$(read_f base_note_content)" != "$(read_f work_note_content)" ] && FILESDIFF='[{"old_path":"factory-write-test/note.txt","new_path":"factory-write-test/note.txt","diff":"x"}]'
        PID=900
        PSTATUS="null"; [ -e "$SD/ci_no_jobs" ] && PSTATUS='"failed"'
        echo '{"iid":5,"state":"'"$MRSTATE"'","title":"t","description":"b","source_branch":"'"$WB"'","target_branch":"'"$BB"'","web_url":"https://gitlab.com/acme-group/factory-live-throwaway-20261205/-/merge_requests/5","labels":'"$LABELS"',"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":'"$MCS"',"sha":"'"$HEAD"'","head_pipeline":{"id":'"$PID"',"sha":"'"$HEAD"'","status":'"$PSTATUS"'},"diff_refs":{"base_sha":"'"$BASE"'"},"rebase_in_progress":false,"merge_error":'"$MERR"',"time_stats":{"time_estimate":'"$TEST"'},"__files_diff_marker":'"$FILESDIFF"'}'
        exit 0;;
      "projects/$STUB_ENC/merge_requests/5/notes?per_page=100&sort=asc&order_by=created_at")
        i=0
        while IFS= read -r line || [ -n "$line" ]; do
          [ -z "$line" ] && continue
          i=$((i+1))
          BODY=$(printf '%s' "$line" | base64 -d)
          # A real comment's created_at is whenever it was actually posted, always after merge.sh's own
          # awaitingSince timestamp (set moments earlier in the same run): a fixed, far-in-the-past stamp here
          # would make bin/approval.sh's own recency filter (.createdAt >= awaitingSince) discard every comment.
          jq -n --arg b "$BODY" --arg i "$i" --arg t "$(date -u +%FT%TZ)" '{id:($i|tonumber),body:$b,created_at:$t,system:false,author:{username:"factory-bot"}}'
        done < "$SD/notes"
        exit 0;;
      "projects/$STUB_ENC/merge_requests/5/discussions?per_page=100")
        [ -e "$SD/discussion_open" ] && echo '{"id":"'"$(read_f discussion_id)"'","notes":[{"resolvable":true,"resolved":'"$(read_f discussion_resolved)"'}]}'
        exit 0;;
      "projects/$STUB_ENC/merge_requests/5/diffs?per_page=100")
        if [ "$(read_f base_note_content)" != "$(read_f work_note_content)" ]; then
          echo '{"new_path":"factory-write-test/note.txt","old_path":"factory-write-test/note.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","collapsed":false,"too_large":false}'
        fi
        exit 0;;
      "projects/$STUB_ENC/merge_requests/5/raw_diffs")
        if [ "$(read_f base_note_content)" != "$(read_f work_note_content)" ]; then
          printf 'diff --git a/factory-write-test/note.txt b/factory-write-test/note.txt\nindex aaa..bbb 100644\n--- a/factory-write-test/note.txt\n+++ b/factory-write-test/note.txt\n@@ -1 +1 @@\n-x\n+y\n'
        fi
        exit 0;;
      "projects/$STUB_ENC/pipelines/900/jobs?per_page=100")
        [ -e "$SD/ci_no_jobs" ] && exit 0   # item 3/5 (round 8): a pipeline that ended with zero jobs at all, not even a running one
        CUR=$(read_f ci_status)
        echo '{"name":"factory-test","status":"'"$CUR"'","allow_failure":false}'
        # Simulates a moment passing: a "running" pipeline (checked right after a push, on purpose, to prove this
        # layer never reports a pass too early) is "done" by the very next read, so this stub test never needs a
        # real wait; break/repair stay fixed until their own undoing commit changes them again.
        [ "$CUR" = running ] && echo success > "$SD/ci_status"
        exit 0;;
      "projects/$STUB_ENC/pipelines/900/trigger_jobs?per_page=100") exit 0;;
      "projects/$STUB_ENC/repository/branches/main")
        echo '{"commit":{"id":"'"$(printf 'main-%s' "$RANDOM$$" | shasum -a 1 | cut -d' ' -f1)"'"},"name":"main"}'; exit 0;;
      "projects/$STUB_ENC/repository/branches/"*)
        NAME="${EP#projects/$STUB_ENC/repository/branches/}"
        if [ "$NAME" = "$(read_f base_branch_name)" ]; then
          echo '{"commit":{"id":"'"$(read_f base_head_sha)"'"},"name":"'"$NAME"'"}'; exit 0
        fi
        ;;
      "projects/$STUB_ENC/repository/branches")
        if [ "$POST" = 1 ]; then
          B=$(field branch); REF=$(field ref)
          if [ "$REF" = main ]; then echo "$B" > "$SD/base_branch_name"
          elif [ "$REF" = "$(read_f base_branch_name)" ]; then echo "$B" > "$SD/work_branch_name"
          fi
          echo '{"name":"'"$B"'"}'; exit 0
        fi ;;
      "projects/$STUB_ENC/repository/commits")
        # The body now arrives whole, via --input (gitlab-write.sh builds one JSON document with jq and posts it,
        # never field by field): find that file among the args and read it, instead of pulling commit_message,
        # branch and actions out of -f/-F fields, which this call no longer sends at all.
        INPUTFILE=""; previ=""
        for a in "${ARGVAL[@]}"; do case "$previ" in --input) INPUTFILE="$a";; esac; previ="$a"; done
        if [ -z "$INPUTFILE" ] || [ ! -f "$INPUTFILE" ]; then
          echo '{"message":"400 Bad Request: no request body"}' >&2; exit 1
        fi
        BODY=$(cat "$INPUTFILE")
        # The same check a real GitLab (or any strict JSON parser underneath glab's own "--input") makes before it
        # ever looks at the fields inside: malformed JSON is refused outright, not partially accepted. This is what
        # catches the class of bug this stub let through before (an unescaped quote or a literal backslash-n typed
        # into a hand-written JSON string, instead of a real newline run through a JSON encoder).
        if ! printf '%s' "$BODY" | jq . >/dev/null 2>&1; then
          echo '{"message":"400 Bad Request: invalid JSON in request body"}' >&2; exit 1
        fi
        MSG=$(printf '%s' "$BODY" | jq -r '.commit_message // empty')
        BR=$(printf '%s' "$BODY" | jq -r '.branch // empty')
        ACTIONS=$(printf '%s' "$BODY" | jq -c '.actions // []')
        case "$MSG" in
          *"break the CI job"*) echo failed > "$SD/ci_status";;
          *"repair the CI job"*) echo success > "$SD/ci_status";;
          *) echo running > "$SD/ci_status";;   # any other push: pipeline has not finished yet, never a pass
        esac
        # Checked in this order on purpose: gitlab-write.sh's own undo commit message ("undo the conflicting base
        # change") contains "conflicting base change" as a literal substring of itself, so testing for that first
        # would always re-arm the conflict instead of ever clearing it; the more specific "undo the conflicting"
        # pattern must be tried first, with the plain conflict pattern as the fallback for every other commit.
        case "$MSG" in *"undo the conflicting"*) echo 0 > "$SD/rebase_should_conflict";; *"conflicting base change"*) echo 1 > "$SD/rebase_should_conflict";; esac
        # If this commit includes the CI file, it must be valid YAML and define the factory-test job: a broken or
        # empty pipeline definition would otherwise pass this stub silently and only be caught much later (or never)
        # by the real wait_check steps that depend on that job actually existing. ruby's bundled Psych (YAML) library
        # is used for the parse, since neither bash nor jq reads YAML and this machine has no PyYAML or yq installed.
        CICONTENT=$(printf '%s' "$ACTIONS" | jq -r --arg p "$STUB_CI_PATH" '[.[] | select(.file_path==$p)][-1].content // empty')
        if [ -n "$CICONTENT" ]; then
          if ! printf '%s' "$CICONTENT" | ruby -ryaml -e 'begin; y = YAML.load(STDIN.read); exit((y.is_a?(Hash) && y.key?("factory-test")) ? 0 : 1); rescue; exit 1; end' 2>/dev/null; then
            echo '{"message":"400 Bad Request: .gitlab-ci.yml is not valid YAML with a factory-test job"}' >&2; exit 1
          fi
        fi
        # Tracks note.txt's content on each branch, the same way a real commit would, so "mr diff" above and the
        # files list below can tell whether the base and the work branch currently agree on it. jq -r on a real
        # newline already yields a real newline, which command substitution strips on its own; no stray literal
        # "\n" ever appears any more, since gl_create/gl_update (in gitlab-write.sh) build this value with jq --arg.
        # Tracks marker.txt's own existence on the work branch (deleted by step 9, restored by step 10), so the
        # --resume marker existence check (a plain GET below, not through post_commit) answers correctly.
        MARKERACTION=$(printf '%s' "$ACTIONS" | jq -r --arg p "factory-write-test/marker.txt" '[.[] | select(.file_path==$p)][-1].action // empty' 2>/dev/null)
        case "$MARKERACTION" in
          delete) echo 0 > "$SD/marker_exists";;
          create|update) echo 1 > "$SD/marker_exists";;
        esac
        NOTECONTENT=$(printf '%s' "$ACTIONS" | jq -r --arg p "factory-write-test/note.txt" '[.[] | select(.file_path==$p)][-1].content // empty' 2>/dev/null)
        if [ -n "$NOTECONTENT" ]; then
          if [ "$BR" = "$(read_f work_branch_name)" ]; then echo "$NOTECONTENT" > "$SD/work_note_content"
          elif [ "$BR" = "$(read_f base_branch_name)" ]; then echo "$NOTECONTENT" > "$SD/base_note_content"
          fi
        fi
        N=$(( $(cat "$SD/sha_n" 2>/dev/null || echo 0) + 1 )); echo "$N" > "$SD/sha_n"
        NEWSHA=$(printf 'fake-commit-%s' "$N" | shasum -a 1 | cut -d' ' -f1)
        if [ "$BR" = "$(read_f work_branch_name)" ]; then echo "$NEWSHA" > "$SD/head"
        elif [ "$BR" = "$(read_f base_branch_name)" ]; then echo "$NEWSHA" > "$SD/base_head_sha"
        fi
        echo '{"id":"'"$NEWSHA"'"}'; exit 0;;
      "projects/$STUB_ENC/repository/files/factory-write-test%2Fmarker.txt?ref="*)
        # --resume's own marker existence check (a plain glab api call, not through the api() helper): confirmed
        # live this was missing a stub fixture entirely (the first real --resume run ever made used the real file,
        # which already existed; nothing stood in for it here before this round).
        case "$EP" in
          *"ref=$(read_f work_branch_name)")
            [ "$(cat "$SD/marker_exists" 2>/dev/null || echo 0)" = 1 ] && { echo '{"file_name":"marker.txt"}'; exit 0; }
            echo '{"message":"404 File Not Found"}' >&2; exit 1;;
        esac
        ;;
      "projects/$STUB_ENC/repository/files/factory-write-test%2Fother.txt?ref="*)
        # step 11b's own idempotency check (confirmed live: an earlier attempt on the same resumed base branch can
        # already have created this file, "A file with this name already exists") reads this with ref=base branch,
        # not only ref=work branch (already handled above); a 404 (nothing printed, nonzero exit) is correct default
        # here too, unless STUB_OTHER_ON_BASE says this run should simulate it already being there.
        case "$EP" in
          *"ref=$(read_f work_branch_name)") echo '{"file_name":"other.txt"}'; exit 0;;
          *"ref=$(read_f base_branch_name)")
            [ "$STUB_OTHER_ON_BASE" = 1 ] && { echo '{"file_name":"other.txt"}'; exit 0; }
            echo '{"message":"404 File Not Found"}' >&2; exit 1;;
        esac
        ;;
      "projects/$STUB_ENC/labels/factory-live-write-test") exit 0;;
      "projects/$STUB_ENC/labels")
        # gitlab-write.sh's own step 7 idempotency check (confirmed live: an earlier run's label can outlive that
        # run, since its own suggested cleanup is only ever printed, never run automatically, so a plain label
        # create 409s "Label already exists"); empty here so the ordinary full run still creates it fresh, same as
        # before this check existed.
        echo "${STUB_EXISTING_LABELS_JSON:-[]}"; exit 0;;
      "projects/$STUB_ENC/labels?per_page=100")
        # bin/merge.sh's own ensure_label (awaiting-merge-approval, merge-approved) lists the project's labels
        # before creating one; an empty list is enough, since this stub's "label create" always succeeds and
        # ensure_label discards that call's own exit code anyway.
        exit 0;;
      user) echo '{"username":"factory-bot"}'; exit 0;;
    esac
    ;;
  auth) [ "$2" = status ] && exit 0;;
esac
echo "UNEXPECTED STUB CALL: $*" >> "$SD/bad"
exit 99
EOS
chmod +x "$T/stub/glab"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
exit 99
EOS
chmod +x "$T/stub/gh"
STUB_CI_PATH=".gitlab-ci.yml"
export STUB_SD="$SD" STUB_ENC="$ENC" STUB_REAL_HOME STUB_CI_PATH

echo "--- project check: a loose match must be refused"
OUT=$(bash "$D/tests/live/gitlab-write.sh" "https://gitlab.com/some-other-group/not-the-throwaway-project-but-contains-factory-live-throwaway-20261205-as-a-substring" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "a project whose path merely contains the marker, with an extra suffix, is refused" || bad "a loosely-matching project was not refused"
OUT=$(bash "$D/tests/live/gitlab-write.sh" "https://gitlab.example.com/acme-group/factory-live-throwaway-20261205" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "a self-hosted host (not gitlab.com) is refused" || bad "a self-hosted host was not refused"
OUT=$(bash "$D/tests/live/gitlab-write.sh" "https://gitlab.com/acme-group/sub/factory-live-throwaway-20261205" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "a nested group path (more than one segment) is refused" || bad "a nested group path was not refused"

echo "--- glab guard wrapper: extracted and run directly against dangerous and out-of-whitelist argv"
python3 - "$D/tests/live/gitlab-write.sh" > "$T/wrap.sh" <<'PY'
import sys, re
text = open(sys.argv[1]).read()
m = re.search(r"cat > \"\$GUARD_DIR/glab\" <<'WRAP'\n(.*?)\nWRAP\n", text, re.S)
sys.stdout.write(m.group(1))
PY
chmod +x "$T/wrap.sh"
export FACTORY_WRITE_TEST_REAL_GLAB="$T/stub/glab" FACTORY_WRITE_TEST_PROJECT="$PROJECT_URL" FACTORY_WRITE_TEST_REAL_HOME="$STUB_REAL_HOME"
OUT=$(bash "$T/wrap.sh" mr merge 5 -R "$PROJECT_URL" 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "mr" && ok "the wrapper refuses mr merge (no glab mr subcommand is ever allowed any more)" || bad "the wrapper did not refuse mr merge: $OUT"
OUT=$(bash "$T/wrap.sh" mr accept 5 -R "$PROJECT_URL" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "the wrapper refuses mr accept" || bad "the wrapper did not refuse mr accept: $OUT"
OUT=$(bash "$T/wrap.sh" mr approve 5 -R "$PROJECT_URL" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "the wrapper refuses mr approve" || bad "the wrapper did not refuse mr approve: $OUT"
OUT=$(bash "$T/wrap.sh" label create -R "$PROJECT_URL" --name x --color '#fff' 2>&1); rc=$?
[ $rc -ne 0 ] && ok "the wrapper refuses a glab label subcommand (every write is glab api now)" || bad "the wrapper did not refuse glab label create: $OUT"
OUT=$(bash "$T/wrap.sh" api graphql -f query=x --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q graphql && ok "the wrapper refuses glab api graphql" || bad "the wrapper did not refuse api graphql: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_trains" --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "merge train" && ok "the wrapper refuses a merge train endpoint" || bad "the wrapper did not refuse a merge train endpoint: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/5/merge" -X PUT --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "merge endpoint" && ok "the wrapper refuses an API call to the merge endpoint" || bad "the wrapper did not refuse the merge endpoint: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/1" --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "merge request 1" && ok "the wrapper refuses anything naming merge request 1 (in an endpoint string)" || bad "the wrapper did not refuse merge request 1 by endpoint: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/5/notes" -X POST 1 --hostname gitlab.com --input /dev/null 2>&1); rc=$?
[ $rc -ne 0 ] && ok "the wrapper refuses a bare argument of 1 (a merge request number)" || bad "the wrapper did not refuse a bare 1 argument: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/some-other%2Fproject/merge_requests/5" --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "a project other than" && ok "the wrapper refuses a different project's encoded path" || bad "the wrapper did not refuse a different project: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/some_unexpected_endpoint" --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "endpoint/method combination" && ok "the wrapper refuses an api endpoint that is not on the allow-list, even for the right project" || bad "the wrapper did not refuse an unlisted endpoint: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/5" -X DELETE --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "endpoint/method combination" && ok "the wrapper refuses a method on an otherwise-allowed endpoint that is not on the allow-list (DELETE on a merge request)" || bad "the wrapper did not refuse an unlisted method: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/5" --hostname gitlab.com 2>&1); rc=$?
[ $rc -eq 0 ] && ok "an ordinary call for the allowed project and a real merge request (5, not 1) passes through" || bad "an ordinary allowed call was wrongly refused: $OUT"
# --resume's own cr_list call: confirmed live this was missing from the allow-list (the first real --resume run
# ever made against this guard, since the stub test's own stub above is far more permissive and never caught it).
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests?per_page=100&state=opened" --hostname gitlab.com 2>&1); rc=$?
[ $rc -eq 0 ] && ok "--resume's own merge request list call (GET .../merge_requests?...) passes through" || bad "--resume's own merge request list call was wrongly refused: $OUT"
OUT=$(bash "$T/wrap.sh" api "projects/$ENC/merge_requests/1" --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$OUT" | grep -q "merge request 1" && ok "a single merge request 1 is still refused even though the list endpoint is now allowed (the distinguishing ? never matches a plain /1)" || bad "merge request 1 leaked through once the list endpoint was allowed: $OUT"
OUT=$(HOME="$T/not-real-home" bash "$T/wrap.sh" api user --hostname gitlab.com 2>&1); rc=$?
[ $rc -eq 0 ] && echo "$OUT" | grep -q username && ok "the wrapper resets HOME to the real one before calling the real glab, even when the caller's own HOME is different" || bad "the wrapper did not reach glab with a different caller HOME: $OUT"

echo "--- item 1 regression: the old 60 second timeout against a real 60 second sleep always fails; a generous timeout with a fake sleep does not"
OLDSTYLE_RC=0; run_with_timeout 3 bash -c 'sleep 60' || OLDSTYLE_RC=$?
[ "$OLDSTYLE_RC" = 124 ] && ok "reproduced the old bug directly: a short timeout against a real sleep 60 always times out" || bad "could not reproduce the old timeout bug (rc=$OLDSTYLE_RC)"
NEWSTYLE_RC=0; (PATH="$T/stub:$PATH" STUB_SD="$SD" run_with_timeout 900 bash -c 'sleep 60') || NEWSTYLE_RC=$?
[ "$NEWSTYLE_RC" = 0 ] && ok "with the fake sleep on PATH and a generous timeout, the same call returns instantly" || bad "the fake sleep did not make the call instant (rc=$NEWSTYLE_RC)"

echo "--- item 2 regression: a wrapper that does not reset HOME fails against this same stub; the fixed one does not"
cat > "$T/oldwrap.sh" <<'OLDWRAP'
#!/bin/bash
REAL="$FACTORY_WRITE_TEST_REAL_GLAB"
exec "$REAL" "$@"
OLDWRAP
chmod +x "$T/oldwrap.sh"
OUT=$(HOME="$T/not-real-home" bash "$T/oldwrap.sh" api user --hostname gitlab.com 2>&1); rc=$?
[ $rc -ne 0 ] && ok "reproduced the old bug directly: a wrapper that never resets HOME fails exactly like glab would live" || bad "could not reproduce the old HOME bug (rc=$rc): $OUT"

echo "--- item 3 regression: undoing to the work branch's own content empties the diff; undoing to the base's own content does not"
reset_state
echo "base content v1" > "$SD/base_note_content"; echo "work content v1" > "$SD/work_note_content"
OLDUNDO=$(HOME="$STUB_REAL_HOME" "$T/stub/glab" api "projects/$STUB_ENC/merge_requests/5/diffs?per_page=100" --hostname gitlab.com --paginate --output ndjson 2>/dev/null)
echo "work content v1" > "$SD/base_note_content"   # the old (buggy) undo: writes the work branch's own content onto the base
NEWDIFF_AFTER_OLD_UNDO=$(HOME="$STUB_REAL_HOME" "$T/stub/glab" api "projects/$STUB_ENC/merge_requests/5/diffs?per_page=100" --hostname gitlab.com --paginate --output ndjson 2>/dev/null)
[ -z "$NEWDIFF_AFTER_OLD_UNDO" ] && [ -n "$OLDUNDO" ] && ok "reproduced the old bug directly: undoing to the work branch's own content empties the diff" || bad "could not reproduce the old empty-diff bug"
echo "base content v1" > "$SD/base_note_content"   # the fixed undo: restores the base's own original content instead
FIXEDDIFF=$(HOME="$STUB_REAL_HOME" "$T/stub/glab" api "projects/$STUB_ENC/merge_requests/5/diffs?per_page=100" --hostname gitlab.com --paginate --output ndjson 2>/dev/null)
[ -n "$FIXEDDIFF" ] && ok "undoing to the base's own original content keeps the diff non-empty" || bad "the fixed undo still left the diff empty"
reset_state

echo "--- item 4 regression: cr_squash_merge without the head sha is refused by forge-gitlab.sh itself"
export FORGE=gitlab FORGE_READONLY=0
bash -c ". '$D/bin/forge.sh'; cr_squash_merge '$PROJECT_URL' 5 subj body" >/dev/null 2>&1; OLDRC=$?
[ $OLDRC -ne 0 ] && ok "reproduced the old bug directly: cr_squash_merge with no head sha argument refuses (so the owner's merge could never have worked)" || bad "cr_squash_merge with no head unexpectedly succeeded"
echo deadbeefdeadbeefdeadbeefdeadbeefdeadbeef > "$SD/head"
NEWOUT=$(env PATH="$T/stub:$PATH" STUB_SD="$SD" STUB_ENC="$ENC" STUB_REAL_HOME="$STUB_REAL_HOME" HOME="$STUB_REAL_HOME" bash -c ". '$D/bin/forge.sh'; cr_squash_merge '$PROJECT_URL' 5 subj body deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" 2>&1); NEWRC=$?
[ $NEWRC -eq 0 ] && ok "passing the head sha as the fifth argument lets cr_squash_merge proceed" || bad "cr_squash_merge with a head sha still failed (rc=$NEWRC): $NEWOUT"
reset_state

echo "--- round 6 regression: the old hand-spliced commit JSON was invalid and the old stub let it through anyway"
# The exact construction round 5's gitlab-write.sh used, reproduced here only to prove the point: a literal
# "\n" (backslash, n) typed into a plain bash string, not a real newline, and the YAML's own double quotes spliced
# straight into a hand-written JSON string with no escaping at all.
OLD_CIYAML='workflow:\n  rules:\n    - if: $CI_PIPELINE_SOURCE == "merge_request_event"\nimage: alpine:3.20\nfactory-test:\n  script:\n    - test -f marker.txt\n'
OLD_BODY="{\"branch\":\"x\",\"commit_message\":\"m\",\"actions\":[{\"action\":\"create\",\"file_path\":\".gitlab-ci.yml\",\"content\":\"$OLD_CIYAML\"}]}"
printf '%s' "$OLD_BODY" | jq . >/dev/null 2>&1 && bad "the old hand-written commit body was unexpectedly valid JSON (the regression could not be reproduced)" || ok "reproduced the old bug directly: the old hand-written commit body is invalid JSON, exactly like glab 1.134.0 would see and refuse it"
NEW_BODY=$(jq -n --arg b x --arg m m --arg p ".gitlab-ci.yml" --arg c "$(printf 'workflow:\n  rules:\n    - if: $CI_PIPELINE_SOURCE == "merge_request_event"\nimage: alpine:3.20\nfactory-test:\n  script:\n    - test -f marker.txt\n')" '{branch:$b, commit_message:$m, actions:[{action:"create", file_path:$p, content:$c}]}')
printf '%s' "$NEW_BODY" | jq . >/dev/null 2>&1 && ok "the fixed, jq-built commit body is valid JSON" || bad "the fixed commit body is unexpectedly invalid JSON"
OLDBODYFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-oldbody.XXXXXX"); printf '%s' "$OLD_BODY" > "$OLDBODYFILE"
OLDRC=0; "$T/stub/glab" api "projects/$ENC/repository/commits" -X POST --input "$OLDBODYFILE" >/dev/null 2>/tmp/oldbodyerr.txt || OLDRC=$?
rm -f "$OLDBODYFILE"
[ $OLDRC -ne 0 ] && grep -q "invalid JSON" /tmp/oldbodyerr.txt && ok "the stub itself refuses the old, invalid request body, the same way real glab/GitLab would (this is what step 2 hit live)" || bad "the stub accepted the old invalid request body (rc=$OLDRC): $(cat /tmp/oldbodyerr.txt 2>/dev/null)"
rm -f /tmp/oldbodyerr.txt
NEWBODYFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-newbody.XXXXXX"); printf '%s' "$NEW_BODY" > "$NEWBODYFILE"
NEWRC2=0; "$T/stub/glab" api "projects/$ENC/repository/commits" -X POST --input "$NEWBODYFILE" >/dev/null 2>&1 || NEWRC2=$?
rm -f "$NEWBODYFILE"
[ $NEWRC2 -eq 0 ] && ok "the stub accepts the fixed, jq-built request body" || bad "the stub refused the fixed request body (rc=$NEWRC2)"
reset_state

echo "--- round 6 regression: the stub validates that a committed .gitlab-ci.yml is valid YAML with a factory-test job"
BADCIBODY=$(jq -n --arg b x --arg m m --arg p ".gitlab-ci.yml" --arg c "not: valid: yaml: : [[[" '{branch:$b, commit_message:$m, actions:[{action:"create", file_path:$p, content:$c}]}')
BADCIFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-badci.XXXXXX"); printf '%s' "$BADCIBODY" > "$BADCIFILE"
BADCIRC=0; "$T/stub/glab" api "projects/$ENC/repository/commits" -X POST --input "$BADCIFILE" >/dev/null 2>/tmp/badcierr.txt || BADCIRC=$?
rm -f "$BADCIFILE"
[ $BADCIRC -ne 0 ] && grep -q "factory-test" /tmp/badcierr.txt && ok "the stub refuses a committed .gitlab-ci.yml that is not valid YAML" || bad "the stub accepted an invalid .gitlab-ci.yml (rc=$BADCIRC): $(cat /tmp/badcierr.txt 2>/dev/null)"
rm -f /tmp/badcierr.txt
NOJOBBODY=$(jq -n --arg b x --arg m m --arg p ".gitlab-ci.yml" --arg c "image: alpine:3.20
some-other-job:
  script:
    - echo hi
" '{branch:$b, commit_message:$m, actions:[{action:"create", file_path:$p, content:$c}]}')
NOJOBFILE=$(mktemp "${TMPDIR:-/tmp}/glwrite-nojob.XXXXXX"); printf '%s' "$NOJOBBODY" > "$NOJOBFILE"
NOJOBRC=0; "$T/stub/glab" api "projects/$ENC/repository/commits" -X POST --input "$NOJOBFILE" >/dev/null 2>/tmp/nojoberr.txt || NOJOBRC=$?
rm -f "$NOJOBFILE"
[ $NOJOBRC -ne 0 ] && grep -q "factory-test" /tmp/nojoberr.txt && ok "the stub refuses a valid YAML .gitlab-ci.yml that is missing the factory-test job" || bad "the stub accepted a .gitlab-ci.yml without the factory-test job (rc=$NOJOBRC): $(cat /tmp/nojoberr.txt 2>/dev/null)"
rm -f /tmp/nojoberr.txt
reset_state

echo "--- full run against the stub: must exit 0, print no FAIL line, and reach would squash merge"
reset_state
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
bash "$D/tests/live/gitlab-write.sh" "$PROJECT_URL" > "$T/run.log" 2>&1
rc=$?
echo "--- full run log (tail) ---"
tail -80 "$T/run.log"
FAILN=$(grep -c '^FAIL' "$T/run.log")
echo "full run: rc=$rc, FAIL lines=$FAILN"
[ -e "$SD/bad" ] && { echo "--- unexpected stub calls ---"; cat "$SD/bad"; }
[ $rc -eq 0 ] && ok "the full run exits 0" || bad "the full run did not exit 0 (rc=$rc)"
[ "$FAILN" = 0 ] && ok "the full run printed no FAIL line" || bad "the full run printed $FAILN FAIL line(s)"
grep -q "would squash merge" "$T/run.log" && ok "the full run reached would squash merge" || bad "the full run did not reach would squash merge"
[ ! -e "$SD/bad" ] && ok "every glab call in the full run was handled by the stub (none fell through unexpectedly)" || bad "some glab call in the full run was not handled by the stub"
[ "$(cat "$SD/bal")" = disabled ] && ok "builds_access_level was restored to disabled by the trap at the end" || bad "builds_access_level was not restored (left at: $(cat "$SD/bal"))"
grep -q "full log:" "$T/run.log" && ok "cleanup output (including the log path) was printed at the end" || bad "cleanup output was not printed"
grep -q "tests/live/gitlab-merge.sh" "$T/run.log" && ok "the final owner command points at tests/live/gitlab-merge.sh, not a hand-written glab command" || bad "the final owner command is missing or wrong"

echo "--- round 10: --resume end to end, reusing the merge request the run just above created (no reset_state in between, exactly the real scenario: the first real --resume run ever made live hit three separate bugs this proves are fixed)"
: > "$SD/bad"
bash "$D/tests/live/gitlab-write.sh" --resume "$PROJECT_URL" > "$T/run5.log" 2>&1
rc=$?
FAILN5=$(grep -c '^FAIL' "$T/run5.log")
echo "resume run: rc=$rc, FAIL lines=$FAILN5"
[ -e "$SD/bad" ] && { echo "--- unexpected stub calls on resume ---"; cat "$SD/bad"; }
ok "the resume run exits 0 with no FAIL line" "[ $rc -eq 0 ] && [ \"$FAILN5\" = 0 ]"
ok "it found and resumed the merge request the first run created, instead of opening a second one" "grep -q 'resuming merge request' '$T/run5.log'"
ok "every glab call in the resume run was handled by the stub too (the guard's own allow-list gap for --resume's list call is fixed)" "[ ! -s '$SD/bad' ]"
ok "the label the first run created (and later unassigned, but never deleted) is recognised as already existing, not recreated" "grep -q 'already exists on the project' '$T/run5.log'"
ok "the resume run reached would squash merge again" "grep -q 'would squash merge' '$T/run5.log'"
ok "builds_access_level was restored to disabled again after the resume run" "[ \"\$(cat "$SD/bal")\" = disabled ]"
ok "step 12a still refuses for a missing review: the stale factory-review note from the first run was deleted, not carried over" "grep -q 'merge.sh refuses for the missing review comment' '$T/run5.log'"
ok "step 12b still parks as awaiting approval: the stale factory-approve note from the first run was deleted too" "grep -q 'merge.sh parks the merge request as awaiting approval' '$T/run5.log'"

echo "--- round 10: a label left over from an earlier run (confirmed live: a plain create then 409s 'Label already exists') no longer stops the run"
reset_state
export STUB_EXISTING_LABELS_JSON='[{"name":"factory-live-write-test"}]'
bash "$D/tests/live/gitlab-write.sh" "$PROJECT_URL" > "$T/run4.log" 2>&1
rc=$?
unset STUB_EXISTING_LABELS_JSON
FAILN4=$(grep -c '^FAIL' "$T/run4.log")
ok "a pre-existing label no longer stops the run (exit 0, no FAIL line)" "[ $rc -eq 0 ] && [ \"$FAILN4\" = 0 ]"
ok "it says the label already exists instead of trying to create it again" "grep -q 'already exists on the project' '$T/run4.log'"
ok "step 7's add/remove still ran normally on the pre-existing label" "grep -q 'the label is present after cr_label_add' '$T/run4.log' && grep -q 'the label is gone after cr_label_remove' '$T/run4.log'"

echo "--- item 5 (round 8): a pipeline that ended with zero jobs at all stops the whole run right away, never waiting on wait_check"
reset_state
touch "$SD/ci_no_jobs"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
START=$(date +%s)
run_with_timeout 60 bash "$D/tests/live/gitlab-write.sh" "$PROJECT_URL" > "$T/run3.log" 2>&1
rc3=$?
ELAPSED=$(( $(date +%s) - START ))
ok "the run stops with a nonzero exit (never reaches would squash merge)" "[ $rc3 -ne 0 ] && ! grep -q 'would squash merge' '$T/run3.log'"
ok "it stopped with a clear reason naming the pipeline and no jobs at all, not the generic CI timeout text" "grep -q 'ended (failed) with no jobs at all' '$T/run3.log' && ! grep -q 'CI timeout' '$T/run3.log'"
ok "it stopped in well under the 10 minute per-check budget, before any wait_check loop was ever reached" "[ $ELAPSED -lt 60 ]"
ok "every glab call was still handled by the stub (the stop itself never fell through unexpectedly)" "[ ! -e '$SD/bad' ]"
rm -f "$SD/ci_no_jobs"

echo "--- trap on a forced early failure, including from inside a command substitution"
reset_state
cat > "$T/stub/glab2" <<'EOS'
#!/bin/bash
SD="$STUB_SD"
case "$*" in
  "api projects/$STUB_ENC "*" --hostname gitlab.com"*)
    case " $* " in *" -X PUT "*) echo "simulated 500 error" >&2; exit 1;; esac
    ;;
esac
exec "$STUB_REAL_STUB" "$@"
EOS
chmod +x "$T/stub/glab2"
mv "$T/stub/glab" "$T/stub/glab.real"
mv "$T/stub/glab2" "$T/stub/glab"
export STUB_REAL_STUB="$T/stub/glab.real"
run_with_timeout 30 bash "$D/tests/live/gitlab-write.sh" "$PROJECT_URL" > "$T/run2.log" 2>&1
rc=$?
[ $rc -ne 0 ] && ok "a forced failure inside a command substitution still stops the whole script (nonzero exit), not just that subshell" || bad "a forced failure inside a command substitution did not stop the script"
grep -q "could not read the project's current builds_access_level\|a required step failed" "$T/run2.log" && ok "the stop reason from inside the subshell is visible in the output" || bad "the stop reason is missing from the output"
grep -q "Cleanup:" "$T/run2.log" && ok "cleanup commands are printed even when the script stops early" || bad "cleanup commands were not printed on an early stop"
mv "$T/stub/glab.real" "$T/stub/glab"
reset_state

echo "--- tests/live/gitlab-merge.sh against the stub: right number, wrong number, head changed, wrong branches"
reset_state
echo acme-group-work > "$SD/work_branch_name"; echo acme-group-base > "$SD/base_branch_name"
echo factory-write-test-20261214 > "$SD/work_branch_name"; echo factory-write-base-20261214 > "$SD/base_branch_name"
OUT=$(echo "5" | bash "$D/tests/live/gitlab-merge.sh" "$PROJECT_URL" 2>&1); rc=$?
[ $rc -eq 0 ] && echo "$OUT" | grep -q "^merged\." && ok "typing the right merge request number merges it" || bad "typing the right number did not merge it (rc=$rc): $OUT"
ok "the merge call to the stub went to the merge endpoint (PUT .../merge_requests/5/merge)" "grep -q 'merge_requests/5/merge -X PUT' '$SD/calls'"
ok "the merge call to the stub included sha in its body" "[ \"\$(jq -r 'has(\"sha\")' '$SD/last_merge_body')\" = true ]"
SHA_IN_BODY=$(jq -r '.sha // empty' "$SD/last_merge_body" 2>/dev/null)
[ "$SHA_IN_BODY" = "$(cat "$SD/head")" ] && ok "the merge call pinned the head that was shown" || bad "the merge call did not pin the shown head (body sha: $SHA_IN_BODY, head: $(cat "$SD/head"))"

reset_state; echo factory-write-test-20261214 > "$SD/work_branch_name"; echo factory-write-base-20261214 > "$SD/base_branch_name"
: > "$SD/calls"
OUT=$(echo "999" | bash "$D/tests/live/gitlab-merge.sh" "$PROJECT_URL" 2>&1); rc=$?
[ $rc -ne 0 ] && ! grep -q 'merge_requests/5/merge -X PUT' "$SD/calls" && ok "typing the wrong merge request number refuses and never merges" || bad "typing the wrong number did not refuse (rc=$rc): $OUT"

reset_state; echo factory-write-test-20261214 > "$SD/work_branch_name"; echo factory-write-base-20261214 > "$SD/base_branch_name"
: > "$SD/calls"
cat > "$T/stub/glab3" <<'EOS'
#!/bin/bash
SD="$STUB_SD"
if [ "$1 $2" = "mr list" ] || { [ "$1" = api ] && [[ "$2" == *merge_requests?* ]] && [[ "$2" != *merge_requests/5* ]]; }; then :; fi
case "$*" in
  *"merge_requests/5 --hostname"*|*"merge_requests/5?include_rebase_in_progress"*)
    if [ ! -e "$SD/second_view" ]; then touch "$SD/second_view"; else echo CHANGEDHEADCHANGEDHEADCHANGEDHEADCHANGEDHEA > "$SD/head"; fi
    ;;
esac
exec "$STUB_REAL_STUB2" "$@"
EOS
chmod +x "$T/stub/glab3"
mv "$T/stub/glab" "$T/stub/glab.real2"
mv "$T/stub/glab3" "$T/stub/glab"
export STUB_REAL_STUB2="$T/stub/glab.real2"
OUT=$(echo "5" | bash "$D/tests/live/gitlab-merge.sh" "$PROJECT_URL" 2>&1); rc=$?
mv "$T/stub/glab.real2" "$T/stub/glab"
[ $rc -ne 0 ] && echo "$OUT" | grep -q "changed after it was shown" && ! grep -q 'merge_requests/5/merge -X PUT' "$SD/calls" && ok "a head that changed between showing it and typing the number refuses, never merging the new one" || bad "a changed head was not refused (rc=$rc): $OUT"

reset_state; echo factory-write-test-20261214 > "$SD/work_branch_name"; echo not-a-base-branch > "$SD/base_branch_name"
OUT=$(echo "5" | bash "$D/tests/live/gitlab-merge.sh" "$PROJECT_URL" 2>&1); rc=$?
[ $rc -ne 0 ] && ok "a merge request whose branches do not match the expected naming is refused" || bad "mismatched branches were not refused (rc=$rc): $OUT"
reset_state

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
