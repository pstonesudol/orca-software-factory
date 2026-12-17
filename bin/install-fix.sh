#!/bin/bash
# install-fix.sh <PR|commit> [TICKET]   install one owner-approved merged fix from this template into the live factory.
#
# Run from the template checkout at the merged commit. Target: SF_TARGET (default ~/.orca/software-factory).
# The ticket key is read from the PR branch/title/body or commit message; pass [TICKET] or set INSTALL_TICKET to override.
#
# Safety gate: refuses while any implementation or idea claim is active, or while the merge-queue or e2e lock is held.
# Approval gate: the Linear ticket must carry install-approved and must not carry install-approval-required.
# The fix may change only files the installer owns (template files that install into the live factory and ofs/ docs).
# Every install backs up every changed live and snapshot file plus snapshot/manifest.json to backups/install-<UTC-stamp>/,
# re-renders only the fix through setup/init.sh upgrade, runs the template test suites and the local checks, dry-runs the
# sweeps and prechecks, and rolls back on any failure. The backup path and the one-line rollback command are printed.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${SF_TARGET:-$HOME/.orca/software-factory}"
usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }
ARG="${1:-}"
case "$ARG" in
  -h|--help) usage; exit 0;;
  "") usage >&2; exit 2;;
esac
TICKET="${2:-${INSTALL_TICKET:-}}"

refuse() { echo "install-fix: refusing: $*" >&2; exit 1; }
die() { echo "install-fix: error: $*" >&2; exit 1; }

for c in jq git gh orca sed; do command -v "$c" >/dev/null 2>&1 || die "missing required command: $c"; done
# shellcheck disable=SC2034 # read by bin/forge.sh
FORGE_READONLY=1
. "$HERE/bin/forge.sh" || die "cannot load bin/forge.sh"
resolve_repo() {
  local url="" repo="${INSTALL_REPO:-}"
  if [ -z "$repo" ]; then
    url=$(git -C "$HERE" remote get-url origin 2>/dev/null || true)
    case "$url" in
      https://github.com/*/*) repo=${url#https://github.com/}; repo=${repo%.git};;
      git@github.com:*/*) repo=${url#git@github.com:}; repo=${repo%.git};;
      http://github.com/*/*) repo=${url#http://github.com/}; repo=${repo%.git};;
    esac
  fi
  [ -n "$repo" ] || repo="local/current"
  printf '%s\n' "$repo"
}
[ -d "$TARGET" ] || refuse "live factory target not found: $TARGET"
[ -f "$TARGET/intake-policy.json" ] || refuse "no live factory install at $TARGET (missing intake-policy.json)"
[ -f "$TARGET/snapshot/manifest.json" ] || refuse "no install snapshot at $TARGET/snapshot (run setup/init.sh upgrade or --force first)"

# ---- 1. Safety gate: no active claim, no merge or e2e lock ----
[ -x "$TARGET/bin/claimctl.sh" ] || refuse "missing executable: $TARGET/bin/claimctl.sh"
ACTIVE=$("$TARGET/bin/claimctl.sh" active all 2>/dev/null) || refuse "could not read active claims from $TARGET/bin/claimctl.sh"
ACTIVE=$(printf '%s\n' "$ACTIVE" | sed '/^$/d')
[ -z "$ACTIVE" ] || refuse "active claim(s) present: $(printf '%s' "$ACTIVE" | tr '\n' ' ')"
for L in merge-queue e2e; do
  if [ -x "$TARGET/bin/lock.sh" ]; then
    if OWNER=$("$TARGET/bin/lock.sh" show "$L" 2>/dev/null); then
      refuse "lock $L is held by ${OWNER:-unknown}"
    fi
  elif [ -d "$TARGET/state/locks/$L" ]; then
    refuse "lock $L is held"
  fi
done

# ---- 2. Approval gate: owner added install-approved and removed install-approval-required ----
IS_PR=0
PR_JSON=""
if [[ "$ARG" =~ ^[0-9]+$ ]]; then
  IS_PR=1
  REPO=$(resolve_repo)
  PR_JSON=$(cr_view "$REPO" "$ARG" baseBranch,headBranch,headSha,title,body 2>/dev/null) || die "could not read PR $ARG with gh pr view"
  printf '%s\n' "$PR_JSON" | jq -e . >/dev/null 2>&1 || die "gh pr view $ARG returned invalid JSON"
fi
extract_ticket() {
  printf '%s\n' "$1" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | head -1 || true
}
if [ -z "$TICKET" ]; then
  if [ "$IS_PR" = 1 ]; then
    TEXT=$(printf '%s\n' "$PR_JSON" | jq -r '[.headBranch // .headRefName // "", .title // "", .body // ""] | join("\n")')
    TICKET=$(extract_ticket "$TEXT")
  else
    TEXT=$(git -C "$HERE" log -1 --format='%s%n%b' "$ARG" 2>/dev/null) || die "cannot read commit $ARG"
    TICKET=$(extract_ticket "$TEXT")
  fi
fi
[ -n "$TICKET" ] || refuse "owner approval needs a Linear ticket key; pass it as the second argument or set INSTALL_TICKET"
ISSUE_JSON=$(orca linear issue "$TICKET" --json 2>/dev/null) || refuse "could not read Linear issue $TICKET for owner approval"
LABELS=$(printf '%s\n' "$ISSUE_JSON" | jq -r '.result.issue.labels // [] | map(if type=="object" then (.name // "") else . end) | .[]' 2>/dev/null) || refuse "could not parse labels of Linear issue $TICKET"
if printf '%s\n' "$LABELS" | grep -qx 'install-approval-required'; then
  refuse "Linear issue $TICKET has install-approval-required; the owner must remove it"
fi
printf '%s\n' "$LABELS" | grep -qx 'install-approved' || refuse "owner approval missing: add the Linear label install-approved to $TICKET"

# ---- 3. Resolve the fix and keep only installer-owned files ----
if [ "$IS_PR" = 1 ]; then
  BASE_BRANCH=$(printf '%s\n' "$PR_JSON" | jq -r '.baseBranch // .baseRefName // "main"')
  HEAD_BRANCH=$(printf '%s\n' "$PR_JSON" | jq -r '.headBranch // .headRefName // ""')
  HEAD_SHA=$(printf '%s\n' "$PR_JSON" | jq -r '.headSha // .headRefOid // ""')
  git -C "$HERE" fetch -q origin "$BASE_BRANCH" 2>/dev/null || true
  git -C "$HERE" fetch -q origin "pull/$ARG/head" 2>/dev/null || git -C "$HERE" fetch -q origin "$HEAD_BRANCH" 2>/dev/null || true
  HEAD_REF=""
  if [ -n "$HEAD_SHA" ] && git -C "$HERE" cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null; then
    HEAD_REF="$HEAD_SHA"
  elif git -C "$HERE" rev-parse -q --verify FETCH_HEAD >/dev/null 2>&1; then
    HEAD_REF="FETCH_HEAD"
  elif [ -n "$HEAD_BRANCH" ] && git -C "$HERE" rev-parse -q --verify "origin/$HEAD_BRANCH" >/dev/null 2>&1; then
    HEAD_REF="origin/$HEAD_BRANCH"
  elif [ -n "$HEAD_BRANCH" ] && git -C "$HERE" rev-parse -q --verify "$HEAD_BRANCH" >/dev/null 2>&1; then
    HEAD_REF="$HEAD_BRANCH"
  fi
  [ -n "$HEAD_REF" ] || die "could not resolve the head commit of PR $ARG"
  BASE_REF="origin/$BASE_BRANCH"
  git -C "$HERE" cat-file -e "${BASE_REF}^{commit}" 2>/dev/null || BASE_REF="$BASE_BRANCH"
  MB=$(git -C "$HERE" merge-base "$BASE_REF" "$HEAD_REF" 2>/dev/null) || MB=""
  if [ -n "$MB" ]; then
    CHANGED=$(git -C "$HERE" diff --name-only "$MB" "$HEAD_REF" 2>/dev/null) || die "could not diff PR $ARG"
  else
    CHANGED=$(git -C "$HERE" diff --name-only "$BASE_REF...$HEAD_REF" 2>/dev/null) || die "could not compute the merge-base diff of PR $ARG"
  fi
else
  git -C "$HERE" cat-file -e "${ARG}^{commit}" 2>/dev/null || die "commit not found in the template checkout: $ARG"
  if git -C "$HERE" cat-file -e "${ARG}^" 2>/dev/null; then
    CHANGED=$(git -C "$HERE" diff --name-only "${ARG}^" "$ARG" 2>/dev/null) || die "could not diff commit $ARG"
  else
    CHANGED=$(git -C "$HERE" show --pretty=format: --name-only "$ARG" 2>/dev/null) || die "could not show commit $ARG"
  fi
fi
CHANGED=$(printf '%s\n' "$CHANGED" | sed '/^$/d' | sort -u)
[ -n "$CHANGED" ] || refuse "the chosen fix changes no files"

SRC_ACTUAL_LIST=(); SRC_STAGE_LIST=(); DST_LIST=(); EXE_LIST=()
while IFS= read -r path; do
  [ -n "$path" ] || continue
  installable=1; src_actual=""; src_stage=""; dst=""; exe=0
  case "$path" in
    bin/*.sh) src_actual="$path"; src_stage="$path"; dst="$path"; exe=1;;
    shim/*)
      case "${path#shim/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="$path"; exe=1;;
    prechecks/*.sh)
      case "${path#prechecks/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="$(basename "$path")"; exe=1;;
    docs/PLAYBOOK.md) src_actual="$path"; src_stage="$path"; dst="PLAYBOOK.md"; exe=0;;
    automations/*.txt)
      case "${path#automations/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="prompts/$(basename "$path")"; exe=0;;
    automations/create-automations.sh) src_actual="$path"; src_stage="$path"; dst="prompts/create-automations.sh"; exe=1;;
    prompts/*.txt)
      case "${path#prompts/}" in */*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="automations/$(basename "$path")"; dst="$path"; exe=0;;
    prompts/create-automations.sh) src_actual="$path"; src_stage="automations/create-automations.sh"; dst="$path"; exe=1;;
    ofs/scorers/*/scorer.md)
      n=${path#ofs/scorers/}; n=${n%/scorer.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="scorers/$n/scorer.md"; exe=0;;
    scorers/*/scorer.md)
      n=${path#scorers/}; n=${n%/scorer.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="ofs/scorers/$n/scorer.md"; dst="$path"; exe=0;;
    bots/*/SOUL.md)
      n=${path#bots/}; n=${n%/SOUL.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="$path"; dst="bots-rendered/$n/SOUL.md"; exe=0;;
    bots-rendered/*/SOUL.md)
      n=${path#bots-rendered/}; n=${n%/SOUL.md}
      case "$n" in ""|*/*) refuse "not an installed template file: $path";; esac
      src_actual="$path"; src_stage="bots/$n/SOUL.md"; dst="$path"; exe=0;;
    ofs/*) installable=0;;
    *) refuse "changed file is outside the installer's ownership: $path";;
  esac
  if [ "$installable" = 1 ]; then
    [ -f "$HERE/$src_actual" ] || refuse "changed template file is missing from this checkout: $src_actual"
    SRC_ACTUAL_LIST+=("$src_actual"); SRC_STAGE_LIST+=("$src_stage"); DST_LIST+=("$dst"); EXE_LIST+=("$exe")
  fi
done <<< "$CHANGED"
[ "${#DST_LIST[@]}" -gt 0 ] || refuse "the fix changes no installable template files"

# ---- 4. Backup every changed live and snapshot file plus the prior manifest ----
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BK="$TARGET/backups/install-$STAMP"
base_bk="$BK"; n=1
while [ -e "$BK" ]; do BK="$base_bk-$n"; n=$((n+1)); done
mkdir -p "$BK" || die "could not create backup directory $BK"
ADDED=()
backup_rel() { # REL
  local rel=$1
  if [ -f "$TARGET/$rel" ]; then
    mkdir -p "$BK/$(dirname "$rel")" || die "could not create backup folder for $rel"
    cp -p "$TARGET/$rel" "$BK/$rel" || die "could not back up $rel"
  else
    ADDED+=("$rel")
  fi
}
for dst in "${DST_LIST[@]}"; do
  backup_rel "$dst"
  backup_rel "snapshot/$dst"
done
cp -p "$TARGET/snapshot/manifest.json" "$BK/snapshot/manifest.json" || die "could not back up snapshot/manifest.json"

ROLLBACK_CMD="cp -pR $(printf '%q' "$BK")/. $(printf '%q' "$TARGET")/"
if [ "${#ADDED[@]}" -gt 0 ]; then
  ADDED_CMD="rm -f"
  for p in "${ADDED[@]}"; do ADDED_CMD="$ADDED_CMD $(printf '%q' "$TARGET/$p")"; done
  ROLLBACK_CMD="$ROLLBACK_CMD && $ADDED_CMD"
fi
restore_backup() {
  cp -pR "$BK"/. "$TARGET"/ 2>/dev/null || return 1
  local p
  if [ "${#ADDED[@]}" -gt 0 ]; then
    for p in "${ADDED[@]}"; do rm -f "$TARGET/$p" || return 1; done
  fi
  return 0
}
fail_install() { # REASON
  echo "install-fix: FAILED: $1" >&2
  if restore_backup; then echo "install-fix: restored the live factory from $BK" >&2
  else echo "install-fix: automatic restore failed; run the rollback command below" >&2; fi
  echo "Backup: $BK"
  echo "Rollback: $ROLLBACK_CMD"
  exit 1
}

# ---- 5. Apply only the chosen files through the DEV-195 upgrade path ----
WORK=$(mktemp -d "${TMPDIR:-/tmp}/sf-install-fix.XXXXXX") || fail_install "could not create a temp folder"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/template"
mkdir -p "$STAGE/setup" "$STAGE/bin" || fail_install "could not stage setup and bin"
cp "$HERE/setup/init.sh" "$STAGE/setup/init.sh" || fail_install "missing setup/init.sh in template checkout"
for f in forge.sh forge-github.sh forge-gitlab.sh; do
  cp "$HERE/bin/$f" "$STAGE/bin/$f" || fail_install "missing bin/$f in template checkout"
done
GDIR=$(git -C "$HERE" rev-parse --absolute-git-dir 2>/dev/null || true)
if [ -z "$GDIR" ]; then
  GDIR=$(git -C "$HERE" rev-parse --git-dir 2>/dev/null || true)
  case "$GDIR" in ""|/*) ;; *) GDIR="$HERE/$GDIR";; esac
fi
if [ -n "$GDIR" ] && [ -d "$GDIR" ]; then printf 'gitdir: %s\n' "$GDIR" > "$STAGE/.git"; fi
# Mirror the current installed snapshot into the stage first, so setup/init.sh upgrade sees every file it loops over.
# Those files render to the same bytes as their snapshot base and stay untouched; only the chosen fix is re-rendered.
shopt -s nullglob
for f in "$TARGET"/snapshot/bin/*.sh; do
  b=$(basename "$f"); mkdir -p "$STAGE/bin"; cp "$f" "$STAGE/bin/$b" || fail_install "could not stage snapshot bin/$b"
done
for f in "$TARGET"/snapshot/shim/*; do
  [ -f "$f" ] || continue
  b=$(basename "$f"); mkdir -p "$STAGE/shim"; cp "$f" "$STAGE/shim/$b" || fail_install "could not stage snapshot shim/$b"
done
for f in "$TARGET"/snapshot/precheck-*.sh; do
  b=$(basename "$f"); mkdir -p "$STAGE/prechecks"; cp "$f" "$STAGE/prechecks/$b" || fail_install "could not stage snapshot $b"
done
if [ -f "$TARGET/snapshot/PLAYBOOK.md" ]; then mkdir -p "$STAGE/docs"; cp "$TARGET/snapshot/PLAYBOOK.md" "$STAGE/docs/PLAYBOOK.md" || fail_install "could not stage snapshot PLAYBOOK.md"; fi
for f in "$TARGET"/snapshot/prompts/*.txt; do
  b=$(basename "$f"); mkdir -p "$STAGE/automations"; cp "$f" "$STAGE/automations/$b" || fail_install "could not stage snapshot prompts/$b"
done
if [ -f "$TARGET/snapshot/prompts/create-automations.sh" ]; then
  mkdir -p "$STAGE/automations"
  cp "$TARGET/snapshot/prompts/create-automations.sh" "$STAGE/automations/create-automations.sh" || fail_install "could not stage snapshot create-automations.sh"
fi
for f in "$TARGET"/snapshot/scorers/*/scorer.md; do
  n=${f%/scorer.md}; n=${n##*/}
  mkdir -p "$STAGE/ofs/scorers/$n"
  cp "$f" "$STAGE/ofs/scorers/$n/scorer.md" || fail_install "could not stage snapshot scorer $n"
done
for f in "$TARGET"/snapshot/bots-rendered/*/SOUL.md; do
  n=${f%/SOUL.md}; n=${n##*/}
  mkdir -p "$STAGE/bots/$n"
  cp "$f" "$STAGE/bots/$n/SOUL.md" || fail_install "could not stage snapshot bot $n"
done
for i in "${!DST_LIST[@]}"; do
  src_stage="${SRC_STAGE_LIST[$i]}"
  src_actual="${SRC_ACTUAL_LIST[$i]}"
  mkdir -p "$STAGE/$(dirname "$src_stage")" || fail_install "could not stage $(dirname "$src_stage")"
  cp "$HERE/$src_actual" "$STAGE/$src_stage" || fail_install "could not stage $src_actual"
  if [ "${EXE_LIST[$i]}" = 1 ]; then chmod +x "$STAGE/$src_stage"; else chmod 644 "$STAGE/$src_stage"; fi
done

ls -d "$TARGET"/backups/upgrade-* 2>/dev/null | sort > "$WORK/up-before" || true
UP_OUT=$(SF_TARGET="$TARGET" bash "$STAGE/setup/init.sh" upgrade 2>&1)
UP_RC=$?
ls -d "$TARGET"/backups/upgrade-* 2>/dev/null | sort > "$WORK/up-after" || true
while IFS= read -r d; do
  [ -n "$d" ] || continue
  grep -qxF "$d" "$WORK/up-before" || rm -rf "$d"
done < "$WORK/up-after"
if [ "$UP_RC" != 0 ]; then
  printf '%s\n' "$UP_OUT" >&2
  fail_install "upgrade failed (exit $UP_RC)"
fi
printf '%s\n' "$UP_OUT" | sed '/^$/d'

# ---- 6 and 7. Template tests, local checks, dry-run sweeps and prechecks ----
run_checks() {
  local f s p rc out
  for f in "$TARGET"/bin/*.sh "$TARGET"/precheck-*.sh "$TARGET"/prompts/create-automations.sh "$TARGET"/shim/*; do
    [ -e "$f" ] || continue
    bash -n "$f" 2>/dev/null || { echo "install-fix: syntax error: $f" >&2; return 1; }
  done
  local suites=("$HERE"/tests/*-suite.sh)
  if [ -e "${suites[0]}" ]; then
    for s in "${suites[@]}"; do
      [ "$(basename "$s")" = "install-fix-suite.sh" ] && continue
      echo "install-fix: running $(basename "$s")"
      if ! out=$(bash "$s" "$HERE" 2>&1); then
        echo "install-fix: test suite failed: $s" >&2
        printf '%s\n' "$out" | tail -20 >&2
        return 1
      fi
    done
  fi
  for s in watchdog recover approvals; do
    [ -x "$TARGET/bin/$s.sh" ] || continue
    if ! out=$("$TARGET/bin/$s.sh" --dry 2>&1); then
      echo "install-fix: dry-run sweep failed: $s --dry" >&2
      printf '%s\n' "$out" | tail -20 >&2
      return 1
    fi
  done
  shopt -s nullglob
  for p in "$TARGET"/precheck-*.sh; do
    rc=0
    out=$("$p" 2>&1) || rc=$?
    case "$rc" in
      0|1) ;;
      2) echo "install-fix: precheck broken (exit 2): $p" >&2; printf '%s\n' "$out" >&2; return 1;;
      *) echo "install-fix: precheck unexpected exit $rc: $p" >&2; printf '%s\n' "$out" >&2; return 1;;
    esac
  done
  return 0
}
if ! run_checks; then fail_install "checks failed"; fi

# ---- 9. Success: leave the backup and the rollback command ----
echo "Backup: $BK"
echo "Rollback: $ROLLBACK_CMD"
echo "install-fix: installed $ARG into $TARGET ($(printf '%s' "${#DST_LIST[@]}") file(s))"
exit 0
