#!/bin/bash
# pr-shots.sh ISSUE MANIFEST [--reuse]
# Capture light, dark and phone screenshots of UI targets with Orca's headless browser and publish them to the orphan
# factory-pr-assets branch. Prints Markdown image lines pinned to the assets commit. The issue worktree is never changed.
# With --reuse, pictures already published for the same ISSUE and head commit are linked instead of captured again.
# Exit 0 success; exit 1 failure; exit 2 usage error or unknown option; exit 3 (only with --reuse) some pictures are
# already published and the rest could not be made, with links to every published picture printed on stdout.
. "$(dirname "$0")/lib.sh"
K=${1:-}; M=${2:-}; MODE=${3:-}
[ -n "$K" ] && [ -n "$M" ] || { echo "usage: pr-shots.sh ISSUE MANIFEST [--reuse]" >&2; exit 2; }
case "$MODE" in
  ""|--reuse) ;;
  *) echo "usage: pr-shots.sh ISSUE MANIFEST [--reuse]" >&2; exit 2;;
esac
REUSE=0
[ "$MODE" = --reuse ] && REUSE=1
SHOTS_POLICY=$(repo_value '.prScreenshots // $policy.prScreenshots // "off"' 2>/dev/null) || SHOTS_POLICY=off
case "$SHOTS_POLICY" in off|ui-only|always) ;; *) SHOTS_POLICY=off;; esac
if [ "$SHOTS_POLICY" = off ]; then
  echo "pr-shots: prScreenshots policy is off; skipping screenshots"
  exit 0
fi
[ "$FORGE" = github ] || { echo "screenshots are only supported on GitHub" >&2; exit 1; }
W=$(worktree_of "$K")
[ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
[ -f "$M" ] || { echo "manifest not found: $M" >&2; exit 1; }
SHA7=$(git -C "$W" rev-parse --short=7 HEAD 2>/dev/null) || { echo "cannot read worktree head for $K" >&2; exit 1; }
[ -n "$SHA7" ] || { echo "cannot read worktree head for $K" >&2; exit 1; }
W_REAL=$(realpath "$W" 2>/dev/null) || { echo "cannot resolve worktree for $K" >&2; exit 1; }

# A manifest target may be a repo-relative file under the worktree or a local URL only.
is_local_url() {
  local u=$1 host port
  case "$u" in
    http://*) u=${u#http://};;
    https://*) u=${u#https://};;
    *) return 1;;
  esac
  host=${u%%/*}; host=${host%%\?*}; host=${host%%#*}
  case "$host" in
    localhost|127.0.0.1) return 0;;
    localhost:*|127.0.0.1:*)
      port=${host#*:}
      case "$port" in ''|*[!0-9]*) return 1;; esac
      return 0;;
  esac
  return 1
}
# Prints the resolved path when it is a file under the worktree; returns 1 when missing, 2 when outside.
resolved_under_w() {
  local resolved
  resolved=$(realpath "$1" 2>/dev/null) || return 1
  case "$resolved" in
    "$W_REAL"/*) printf '%s\n' "$resolved"; return 0;;
    *) return 2;;
  esac
}

ASSET_BRANCH=factory-pr-assets
SHOT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pr-shots.XXXXXX") || { echo "cannot create temp dir" >&2; exit 1; }
PUBROOT=$(mktemp -d "${TMPDIR:-/tmp}/pr-shots-pub.XXXXXX") || { rm -rf "$SHOT_DIR"; echo "cannot create temp dir" >&2; exit 1; }
PUB="$PUBROOT/wt"
CUR_PAGE=""
TAB_OPEN=0
WT_ADDED=0
TMPBR=""
PUBLISHED=""
PUBLISHED_LIST=()
ENTRIES=()
LOOKUP_FAILED=0
cleanup() {
  if [ "$TAB_OPEN" = 1 ]; then
    if [ -n "$CUR_PAGE" ]; then
      orca tab close --worktree "$W" --page "$CUR_PAGE" >/dev/null 2>&1 || true
    else
      orca tab close --worktree "$W" >/dev/null 2>&1 || true
    fi
    TAB_OPEN=0
    CUR_PAGE=""
  fi
  if [ "$WT_ADDED" = 1 ]; then
    git -C "$W" worktree remove --force "$PUB" >/dev/null 2>&1 || rm -rf "$PUB"
    if [ -n "$TMPBR" ]; then
      git -C "$W" branch -D "$TMPBR" >/dev/null 2>&1 || true
    fi
    WT_ADDED=0
  fi
  rm -rf "$SHOT_DIR" "$PUBROOT"
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
print_link() { # FILE ASSETS_COMMIT
  printf '![%s](https://github.com/%s/blob/%s/%s/%s/%s?raw=true)\n' "${1%.png}" "$REPO_GH" "$2" "$K" "$SHA7" "$1"
}
fail() {
  local msg="$*" e
  if [ "$REUSE" = 1 ] && [ -n "$PUBLISHED" ] && [ "${#PUBLISHED_LIST[@]}" -gt 0 ]; then
    local f
    for f in "${PUBLISHED_LIST[@]}"; do
      print_link "$f" "$PUBLISHED"
    done
    for e in "${ENTRIES[@]}"; do
      case "$e" in skip:*) printf '%s\n' "${e#skip:}";; esac
    done
    echo "pr-shots: $msg" >&2
    exit 3
  fi
  if [ "$LOOKUP_FAILED" = 1 ]; then
    msg="$msg (published screenshot lookup failed)"
  fi
  echo "pr-shots: $msg" >&2
  exit 1
}
clean_reason() { # RAW
  printf '%s' "$1" | LC_ALL=C tr '\t\r\n' '   ' | LC_ALL=C tr -d '\001-\010\013\014\016-\037\177' \
    | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | cut -c1-300
}
reason_from() { # STDERR_FILE STDOUT_TEXT
  local raw r
  raw=$(cat "$1" 2>/dev/null) || raw=""
  r=$(clean_reason "$raw")
  if [ -z "$r" ]; then
    raw=$(printf '%s' "$2" | jq -r 'if (.error|type)=="object" then ((.error.code // "") | tostring) as $c | ((.error.message // "") | tostring) as $m | if ($c != "" and $m != "") then $c + ": " + $m elif $c != "" then $c elif $m != "" then $m else empty end else empty end' 2>/dev/null) || raw=""
    r=$(clean_reason "$raw")
  fi
  if [ -z "$r" ]; then
    r=$(clean_reason "$2")
  fi
  printf '%s' "$r"
}
step_reason() { # STDERR_FILE STDOUT_TEXT EXIT_CODE
  local r
  r=$(reason_from "$1" "$2")
  [ -n "$r" ] || r="exit code $3"
  printf '%s' "$r"
}
STEP_ERR="$SHOT_DIR/step.err"
step_run() { # VARNAME COMMAND...
  local vname=$1 out rc=0
  shift
  out=$("$@" 2>"$STEP_ERR") || rc=$?
  printf -v "$vname" '%s' "$out"
  return "$rc"
}
if [ "$REUSE" = 1 ]; then
  if git -C "$W" fetch -q origin "$ASSET_BRANCH" >/dev/null 2>&1; then
    PUBLISHED=$(git -C "$W" rev-parse FETCH_HEAD 2>/dev/null) || PUBLISHED=""
    if [ -n "$PUBLISHED" ]; then
      LS_OUT=""
      LS_RC=0
      LS_OUT=$(git -C "$W" ls-tree --name-only "$PUBLISHED" "$K/$SHA7/" 2>/dev/null) || LS_RC=$?
      if [ "$LS_RC" != 0 ]; then
        LOOKUP_FAILED=1
      else
        while IFS= read -r line; do
          [ -n "$line" ] || continue
          f=${line#"$K/$SHA7/"}
          case "$f" in *.png) ;; *) continue;; esac
          case "$f" in ''|*[!A-Za-z0-9._-]*) continue;; esac
          PUBLISHED_LIST+=("$f")
        done <<< "$LS_OUT"
      fi
    else
      LOOKUP_FAILED=1
    fi
  else
    LOOKUP_FAILED=1
  fi
fi
jq -e '.targets | type=="array"' "$M" >/dev/null 2>&1 || fail "invalid manifest: $M"

THEME=$(jq -r 'if (.theme|type)=="string" then .theme else "" end' "$M" 2>/dev/null) || THEME=""
# A persistent theme rule (localStorage, a cookie, etc.) survives the reload on its own; running it
# again afterwards would toggle it back. Only a DOM-only rule needs the second, post-reload run.
THEME_PERSISTS=$(jq -r 'if .themePersists==true then "1" else "0" end' "$M" 2>/dev/null) || THEME_PERSISTS="0"

while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  name=$(printf '%s' "$entry" | jq -r '.name // ""')
  target=$(printf '%s' "$entry" | jq -r '.target // ""')
  variant=$(printf '%s' "$entry" | jq -r '.variant // ""')
  [ -n "$name" ] && [ -n "$target" ] || fail "manifest target is missing name or target"
  case "$name" in .*|*[!A-Za-z0-9._-]*) fail "invalid screenshot name: $name";; esac
  case "$variant" in light|dark|phone) ;; *) fail "invalid variant for $name: $variant";; esac

  if [ "$REUSE" = 1 ]; then
    FOUND_PUBLISHED=0
    for pf in "${PUBLISHED_LIST[@]}"; do
      if [ "$pf" = "$name-$variant.png" ]; then FOUND_PUBLISHED=1; break; fi
    done
    if [ "$FOUND_PUBLISHED" = 1 ]; then
      ENTRIES+=("have:$name-$variant.png")
      continue
    fi
  fi

  RESOLVED_FILE=""
  IS_URL=0
  REJECT=""
  case "$target" in
    http://*|https://*)
      IS_URL=1
      is_local_url "$target" || REJECT="only localhost or 127.0.0.1 URLs are allowed"
      ;;
    file://*)
      raw=${target#file://}
      case "$raw" in
        /*) cand=$raw;;
        *) cand="$W/$raw";;
      esac
      [ -f "$cand" ] || fail "target file not found: $target"
      resolved_under_w "$cand" >/dev/null 2>&1
      rc=$?
      if [ "$rc" = 2 ]; then
        REJECT="target resolves outside the worktree"
      elif [ "$rc" != 0 ]; then
        fail "cannot resolve target: $target"
      else
        RESOLVED_FILE=$(realpath "$cand")
      fi
      ;;
    *)
      cand="$W/$target"
      [ -f "$cand" ] || fail "target file not found: $target"
      resolved_under_w "$cand" >/dev/null 2>&1
      rc=$?
      if [ "$rc" = 2 ]; then
        REJECT="target resolves outside the worktree"
      elif [ "$rc" != 0 ]; then
        fail "cannot resolve target: $target"
      else
        RESOLVED_FILE=$(realpath "$cand")
      fi
      ;;
  esac
  if [ -n "$REJECT" ]; then
    ENTRIES+=("skip:Screenshot skipped for $name: $REJECT.")
    continue
  fi

  APPLY_THEME=0
  if [ "$variant" = dark ]; then
    TARGET_IS_DARK=0
    if [ "$IS_URL" = 0 ]; then
      case "$RESOLVED_FILE" in
        *.dark.svg|*.dark.html) TARGET_IS_DARK=1;;
      esac
    fi
    sibling=""
    if [ "$TARGET_IS_DARK" = 0 ] && [ "$IS_URL" = 0 ]; then
      case "$RESOLVED_FILE" in
        *.light.svg) sibling="${RESOLVED_FILE%.light.svg}.dark.svg";;
        *.light.html) sibling="${RESOLVED_FILE%.light.html}.dark.html";;
        *.svg) sibling="${RESOLVED_FILE%.svg}.dark.svg";;
        *.html) sibling="${RESOLVED_FILE%.html}.dark.html";;
      esac
    fi
    if [ "$TARGET_IS_DARK" = 1 ]; then
      :
    elif [ -n "$sibling" ] && [ -f "$sibling" ]; then
      resolved_under_w "$sibling" >/dev/null 2>&1
      SIB_RC=$?
      if [ "$SIB_RC" = 2 ]; then
        ENTRIES+=("skip:Screenshot skipped for $name: dark sibling resolves outside the worktree.")
        continue
      elif [ "$SIB_RC" = 0 ]; then
        RESOLVED_FILE=$(realpath "$sibling")
      elif [ -n "$THEME" ]; then
        APPLY_THEME=1
      else
        ENTRIES+=("skip:Dark screenshot skipped for $name: no dark sibling and no theme rule.")
        continue
      fi
    elif [ -n "$THEME" ]; then
      APPLY_THEME=1
    else
      ENTRIES+=("skip:Dark screenshot skipped for $name: no dark sibling and no theme rule.")
      continue
    fi
  fi

  if [ "$IS_URL" = 1 ]; then
    URL="$target"
  else
    # Percent-encode the validated filesystem path so literal % sequences and other URL characters
    # cannot be reinterpreted by the browser as a different path.
    URL=$(jq -rn --arg p "$RESOLVED_FILE" '"file://" + ($p | split("/") | map(@uri) | join("/"))') || fail "cannot build file URL for $name"
  fi

  CREATE_RC=0
  step_run CREATE orca tab create --headless --worktree "$W" --url "$URL" --json || CREATE_RC=$?
  [ "$CREATE_RC" = 0 ] || fail "browser failed to open $URL: $(step_reason "$STEP_ERR" "$CREATE" "$CREATE_RC")"
  TAB_OPEN=1
  CUR_PAGE=$(printf '%s' "$CREATE" | jq -r '.result.browserPageId // .result.pageId // empty' 2>/dev/null) || CUR_PAGE=""

  if [ "$variant" = phone ]; then
    STEP_RC=0
    if [ -n "$CUR_PAGE" ]; then
      step_run STEP_OUT orca viewport --mobile --width 390 --height 844 --worktree "$W" --page "$CUR_PAGE" --json || STEP_RC=$?
    else
      step_run STEP_OUT orca viewport --mobile --width 390 --height 844 --worktree "$W" --json || STEP_RC=$?
    fi
    [ "$STEP_RC" = 0 ] || fail "phone viewport failed for $name: $(step_reason "$STEP_ERR" "$STEP_OUT" "$STEP_RC")"
  fi
  if [ "$APPLY_THEME" = 1 ]; then
    STEP_RC=0
    if [ -n "$CUR_PAGE" ]; then
      step_run STEP_OUT orca eval --expression "$THEME" --worktree "$W" --page "$CUR_PAGE" --json || STEP_RC=$?
    else
      step_run STEP_OUT orca eval --expression "$THEME" --worktree "$W" --json || STEP_RC=$?
    fi
    [ "$STEP_RC" = 0 ] || fail "theme rule failed for $name: $(step_reason "$STEP_ERR" "$STEP_OUT" "$STEP_RC")"
    STEP_RC=0
    if [ -n "$CUR_PAGE" ]; then
      step_run STEP_OUT orca reload --worktree "$W" --page "$CUR_PAGE" --json || STEP_RC=$?
    else
      step_run STEP_OUT orca reload --worktree "$W" --json || STEP_RC=$?
    fi
    [ "$STEP_RC" = 0 ] || fail "reload failed for $name: $(step_reason "$STEP_ERR" "$STEP_OUT" "$STEP_RC")"
  fi

  if [ -n "$CUR_PAGE" ]; then
    orca wait --load load --worktree "$W" --page "$CUR_PAGE" --timeout 15000 --json >/dev/null 2>&1 || true
  else
    orca wait --load load --worktree "$W" --timeout 15000 --json >/dev/null 2>&1 || true
  fi
  # Re-apply the theme after the reload so DOM-only theme changes are not lost when the page reloads.
  # A persistent rule already carried its state through the reload, so running it again would flip it back.
  if [ "$APPLY_THEME" = 1 ] && [ "$THEME_PERSISTS" != 1 ]; then
    STEP_RC=0
    if [ -n "$CUR_PAGE" ]; then
      step_run STEP_OUT orca eval --expression "$THEME" --worktree "$W" --page "$CUR_PAGE" --json || STEP_RC=$?
    else
      step_run STEP_OUT orca eval --expression "$THEME" --worktree "$W" --json || STEP_RC=$?
    fi
    [ "$STEP_RC" = 0 ] || fail "theme rule failed for $name: $(step_reason "$STEP_ERR" "$STEP_OUT" "$STEP_RC")"
  fi

  SHOT_PATH=""
  SHOT_RC=0
  FIRST_REASON=""
  LAST_REASON=""
  ATTEMPT=1
  while [ "$ATTEMPT" -le 2 ]; do
    SHOT_PATH=""
    SHOT_RC=0
    SHOT_ERR_FILE="$SHOT_DIR/shot-$name-$variant-$ATTEMPT.err"
    if [ -n "$CUR_PAGE" ]; then
      SHOT_JSON=$(orca full-screenshot --format png --worktree "$W" --page "$CUR_PAGE" --json 2>"$SHOT_ERR_FILE") || SHOT_RC=$?
    else
      SHOT_JSON=$(orca full-screenshot --format png --worktree "$W" --json 2>"$SHOT_ERR_FILE") || SHOT_RC=$?
    fi
    REASON=""
    if [ "$SHOT_RC" = 0 ]; then
      SHOT_PATH=$(printf '%s' "$SHOT_JSON" | jq -r '.result.path // .path // empty' 2>/dev/null) || SHOT_PATH=""
      if [ -z "$SHOT_PATH" ]; then
        SHOT_PATH=$(printf '%s\n' "$SHOT_JSON" | sed -n 's/^Screenshot saved to \(.*\) (png)$/\1/p' | head -1)
      fi
      if [ -n "$SHOT_PATH" ] && [ -f "$SHOT_PATH" ]; then
        break
      fi
      SHOT_PATH=""
      REASON="orca returned no picture file"
    else
      REASON=$(reason_from "$SHOT_ERR_FILE" "$SHOT_JSON")
    fi
    if [ "$ATTEMPT" -eq 1 ]; then
      FIRST_REASON=$REASON
      sleep "${PR_SHOTS_RETRY_DELAY:-1}"
    fi
    LAST_REASON=$REASON
    ATTEMPT=$((ATTEMPT + 1))
  done
  if [ -z "$SHOT_PATH" ] || [ ! -f "$SHOT_PATH" ]; then
    CAPTURE_REASON=$LAST_REASON
    [ -n "$CAPTURE_REASON" ] || CAPTURE_REASON=$FIRST_REASON
    [ -n "$CAPTURE_REASON" ] || CAPTURE_REASON="exit code $SHOT_RC"
    fail "screenshot failed for $name-$variant: $CAPTURE_REASON"
  fi
  cp "$SHOT_PATH" "$SHOT_DIR/$name-$variant.png" || fail "cannot save screenshot for $name-$variant"

  if [ "$variant" = phone ] && [ -n "$CUR_PAGE" ]; then
    orca viewport --reset --worktree "$W" --page "$CUR_PAGE" --json >/dev/null 2>&1 || true
  fi
  if [ -n "$CUR_PAGE" ]; then
    orca tab close --worktree "$W" --page "$CUR_PAGE" >/dev/null 2>&1 || true
  else
    orca tab close --worktree "$W" >/dev/null 2>&1 || true
  fi
  TAB_OPEN=0
  CUR_PAGE=""
  ENTRIES+=("file:$name-$variant.png")
done < <(jq -c '.targets[]?' "$M" 2>/dev/null)

HAS_FILE=0
for entry in "${ENTRIES[@]}"; do
  case "$entry" in file:*) HAS_FILE=1;; esac
done

COMMIT=""
if [ "$HAS_FILE" = 1 ]; then
  if git -C "$W" fetch -q origin "$ASSET_BRANCH" >/dev/null 2>&1; then
    git -C "$W" worktree add -q --detach "$PUB" FETCH_HEAD >/dev/null 2>&1 || fail "cannot create temporary assets worktree"
    WT_ADDED=1
  else
    git -C "$W" worktree add -q --detach "$PUB" HEAD >/dev/null 2>&1 || fail "cannot create temporary assets worktree"
    WT_ADDED=1
    TMPBR="pr-shots-tmp-$$-$RANDOM"
    git -C "$PUB" checkout -q --orphan "$TMPBR" >/dev/null 2>&1 || fail "cannot create orphan assets branch"
    git -C "$PUB" rm -rqf . >/dev/null 2>&1 || true
  fi

  mkdir -p "$PUB/$K/$SHA7" || fail "cannot create assets folder"
  for entry in "${ENTRIES[@]}"; do
    case "$entry" in
      file:*)
        f=${entry#file:}
        cp "$SHOT_DIR/$f" "$PUB/$K/$SHA7/$f" || fail "cannot stage screenshot $f"
        ;;
    esac
  done
  git -C "$PUB" add -- "$K/$SHA7" >/dev/null 2>&1 || fail "cannot stage screenshots"
  COMMIT_MSG="screenshots: $K ($SHA7)"
  if ! git -C "$PUB" rev-parse --verify -q HEAD >/dev/null 2>&1 || ! git -C "$PUB" diff --cached --quiet; then
    git -C "$PUB" commit -q -m "$COMMIT_MSG" >/dev/null 2>&1 || fail "cannot commit screenshots"
  fi

  PUSHED=0
  ATTEMPT=1
  while [ "$ATTEMPT" -le 2 ]; do
    if git -C "$PUB" push -q origin "HEAD:refs/heads/$ASSET_BRANCH" >/dev/null 2>"$PUBROOT/push.err"; then
      PUSHED=1
      break
    fi
    if [ "$ATTEMPT" -eq 1 ]; then
      if ! git -C "$PUB" fetch -q origin "$ASSET_BRANCH" >/dev/null 2>&1; then
        break
      fi
      if ! git -C "$PUB" reset -q --mixed FETCH_HEAD >/dev/null 2>&1; then
        break
      fi
      git -C "$PUB" add -- "$K/$SHA7" >/dev/null 2>&1 || break
      if ! git -C "$PUB" diff --cached --quiet; then
        git -C "$PUB" commit -q -m "$COMMIT_MSG" >/dev/null 2>&1 || break
      fi
    fi
    ATTEMPT=$((ATTEMPT + 1))
  done
  [ "$PUSHED" = 1 ] || fail "push failed twice"
  COMMIT=$(git -C "$PUB" rev-parse HEAD 2>/dev/null) || fail "cannot read assets commit"
fi

for entry in "${ENTRIES[@]}"; do
  case "$entry" in
    file:*)
      f=${entry#file:}
      print_link "$f" "$COMMIT"
      ;;
    have:*)
      f=${entry#have:}
      print_link "$f" "$PUBLISHED"
      ;;
    skip:*)
      printf '%s\n' "${entry#skip:}"
      ;;
  esac
done
