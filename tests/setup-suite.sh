#!/bin/bash
# tests/setup-suite.sh [REPO_DIR]
# Stub test suite for setup/setup.sh. Uses a temporary HOME, a stub orca whose output is driven by
# fixture files, and a real install made by setup/init.sh into that temporary HOME. Never touches
# the real ~/.orca, real bots, real Linear labels, or the network.
set -u
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-setup-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd -P) || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

mkdir -p "$T/home" "$T/stub" "$T/co" "$T/fixtures/labels" "$T/log"
git_init_fast "$T/co" && git -C "$T/co" remote add origin https://github.com/acme/test-app.git
REAL_JQ=$(command -v jq) || { echo "jq is needed for tests" >&2; exit 2; }
REAL_AWK=$(command -v awk) || { echo "awk is needed for tests" >&2; exit 2; }
REAL_STAT=$(command -v stat) || { echo "stat is needed for tests" >&2; exit 2; }
export SUITE_REAL_STAT="$REAL_STAT"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
export STUB_LOG="$T/log/calls"
export STUB_BOT_JSON="$T/fixtures/bots.json"
export STUB_BOT_FAIL="$T/fixtures/bot.fail"
export STUB_LABELS_DIR="$T/fixtures/labels"
export STUB_LABELS_FAIL="$T/fixtures/labels.fail"
export STUB_PLUGIN_LIST_FAIL="$T/fixtures/plugin-list.fail"
export STUB_PLUGIN_JSON='{"result":{"plugins":[]}}'
export STUB_PLUGIN_INSTALL_OUT='Orca needs approval: orca plugin approve pstonesudol.software-factory --approve stub-fingerprint-1234'
export STUB_PLUGIN_INSTALL_RC=3
export STUB_AUTOMATIONS_FILE="$T/fixtures/automations.json"
export STUB_AUTOMATIONS_FAIL="$T/fixtures/automations.fail"
export DRYRUN_FIX="$T/fixtures/dryrun"

cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
printf 'orca %s\n' "$*" >> "$STUB_LOG"
if [ "$1" = bot ] && [ "$2" = list ] && [ "$3" = --json ]; then
  [ -f "$STUB_BOT_FAIL" ] && exit 1
  if [ -n "${STUB_BOT_JSON_AFTER:-}" ] && [ "$(grep -c '^orca bot list --json$' "$STUB_LOG")" -ge "${STUB_BOT_JSON_AFTER_AT:-2}" ]; then
    cat "$STUB_BOT_JSON_AFTER"
  else
    cat "$STUB_BOT_JSON"
  fi
  exit 0
fi
if [ "$1" = bot ] && [ "$2" = set ]; then
  bot=""
  prev=""
  for a in "$@"; do
    if [ "$prev" = "--bot" ]; then bot="$a"; fi
    prev="$a"
  done
  if [ -n "${STUB_BOT_SET_FAIL_BOT:-}" ]; then
    if [ "$bot" = "$STUB_BOT_SET_FAIL_BOT" ]; then
      printf '%s' "${STUB_BOT_SET_OUT:-}"
      exit "${STUB_BOT_SET_RC:-1}"
    fi
    exit 0
  fi
  printf '%s' "${STUB_BOT_SET_OUT:-}"
  exit "${STUB_BOT_SET_RC:-0}"
fi
if [ "$1" = automations ] && [ "$2" = list ] && [ "$3" = --json ]; then
  [ -n "${STUB_AUTOMATIONS_FAIL:-}" ] && [ -e "$STUB_AUTOMATIONS_FAIL" ] && exit 1
  if [ -n "${STUB_AUTOMATIONS_JSON:-}" ]; then
    printf '%s\n' "$STUB_AUTOMATIONS_JSON"
  elif [ -f "${STUB_AUTOMATIONS_FILE:-}" ]; then
    cat "$STUB_AUTOMATIONS_FILE"
  else
    printf '%s\n' '{"result":{"automations":[]}}'
  fi
  exit 0
fi
if [ "$1" = automations ] && [ "$2" = create ]; then
  name=""
  prev=""
  for a in "$@"; do
    if [ "$prev" = "--name" ]; then name="$a"; fi
    prev="$a"
  done
  rc="${STUB_AUTOMATIONS_CREATE_RC:-0}"
  if [ -n "${STUB_AUTOMATIONS_CREATE_FAIL_NAME:-}" ]; then
    if [ "$name" = "$STUB_AUTOMATIONS_CREATE_FAIL_NAME" ]; then
      printf '%s' "${STUB_AUTOMATIONS_CREATE_OUT:-}"
      exit "${STUB_AUTOMATIONS_CREATE_RC:-1}"
    fi
    rc=0
  fi
  if [ "$rc" = 0 ] && [ -z "${STUB_AUTOMATIONS_JSON:-}" ] && [ -f "${STUB_AUTOMATIONS_FILE:-}" ]; then
    tmpf="${STUB_AUTOMATIONS_FILE}.tmp.$$"
    if jq --arg n "$name" 'if (.result.automations | type) == "array" then .result.automations += [{"name":$n}] else . end' "$STUB_AUTOMATIONS_FILE" > "$tmpf" 2>/dev/null; then mv "$tmpf" "$STUB_AUTOMATIONS_FILE"; else rm -f "$tmpf"; fi
  fi
  printf '%s' "${STUB_AUTOMATIONS_CREATE_OUT:-}"
  exit "$rc"
fi
if [ "$1" = linear ] && [ "$2" = team ] && [ "$3" = labels ]; then
  team=""
  prev=""
  for a in "$@"; do
    if [ "$prev" = "--team" ]; then team="$a"; fi
    prev="$a"
  done
  [ -f "$STUB_LABELS_FAIL" ] && exit 1
  if [ -n "$team" ] && [ -f "$STUB_LABELS_DIR/$team.json" ]; then
    cat "$STUB_LABELS_DIR/$team.json"
  else
    echo '{"result":{"labels":[]}}'
  fi
  exit 0
fi
if [ "$1" = plugin ] && [ "$2" = list ] && [ "$3" = --json ]; then
  [ -f "$STUB_PLUGIN_LIST_FAIL" ] && exit 1
  printf '%s' "${STUB_PLUGIN_JSON:-}"
  exit 0
fi
if [ "$1" = plugin ] && [ "$2" = install ]; then
  printf '%s' "${STUB_PLUGIN_INSTALL_OUT:-}"
  exit "${STUB_PLUGIN_INSTALL_RC:-3}"
fi
echo "UNEXPECTED orca $*" >> "$STUB_LOG.bad"
exit 99
EOF
chmod +x "$T/stub/orca"

cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
chmod +x "$T/stub/docker"
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gitlab stub"
EOF
chmod +x "$T/stub/gh"
cat > "$T/stub/jq" <<EOF
#!/bin/bash
if [ -n "\${STUB_JQ_FAIL:-}" ]; then
  for a in "\$@"; do
    case "\$a" in *"\$STUB_JQ_FAIL"*) exit 1;; esac
  done
fi
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/stub/jq"
cat > "$T/stub/awk" <<EOF
#!/bin/bash
if [ -n "\${STUB_AWK_FAIL:-}" ]; then
  for a in "\$@"; do
    case "\$a" in *"\$STUB_AWK_FAIL"*) exit 1;; esac
  done
fi
exec "$REAL_AWK" "\$@"
EOF
chmod +x "$T/stub/awk"
mkdir -p "$T/gnustat"
cat > "$T/gnustat/stat" <<'EOF'
#!/bin/bash
if [ "$1" = "-c" ]; then
  if [ -n "${SUITE_REAL_STAT:-}" ] && "$SUITE_REAL_STAT" -c '%a' / >/dev/null 2>&1; then
    exec "$SUITE_REAL_STAT" "$@"
  fi
  case "$2" in
    '%a') exec "$SUITE_REAL_STAT" -f '%Lp' "$3";;
    *) exit 1;;
  esac
fi
echo '  File: "/"'
echo '    ID: 00000000 Namelen: 255 Type: fakefs'
exit 1
EOF
chmod +x "$T/gnustat/stat"

ALL_LABELS="agent-ready needs-human plan-approval-required aspirational security idea spec-ready needs-revision approve-split approve-project merge-approval-required auto-merge-ok install-approved install-approval-required"
BOT_SPECS=(
  "id-lead|Factory Lead"
  "id-arch|Architect"
  "id-spec|Spec Validator"
  "id-dev|Developer"
  "id-qa|QA Validator"
  "id-prm|PR Maintenance"
  "id-rev|Code Reviewer"
  "id-triage|Lightweight Triage"
  "id-esc|Complex Escalation"
  "id-inst|Installer"
)
ROLE_SLUGS=(factory-lead architect spec-validator developer qa-validator pr-maintenance code-reviewer lightweight-triage complex-escalation installer)
expected_new_mode=$(printf '%03o' $(( 0666 & ~0$(umask) )))

make_bots_json() { # DEST SPEC...
  local dest=$1; shift
  local first=1 spec id name
  {
    printf '{"result":{"bots":['
    for spec in "$@"; do
      [ $first = 1 ] || printf ','
      first=0
      id=${spec%%|*}; name=${spec#*|}
      printf '{"id":"%s","name":"%s","agent":"opencode"}' "$id" "$name"
    done
    printf '],"unreachable":[]}}\n'
  } > "$dest"
}
write_labels() { # TEAM LABELS...
  local team=$1; shift
  local first=1 l
  {
    printf '{"result":{"labels":['
    for l in "$@"; do
      [ $first = 1 ] || printf ','
      first=0
      printf '{"name":"%s"}' "$l"
    done
    printf ']}}\n'
  } > "$STUB_LABELS_DIR/$team.json"
}
write_all_labels() { write_labels ENG $ALL_LABELS; }
write_all_bots() { make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[@]}"; }
write_automations() { # NAME...
  local first=1 n
  {
    printf '{"result":{"automations":['
    for n in "$@"; do
      [ $first = 1 ] || printf ','
      first=0
      printf '{"name":"%s"}' "$n"
    done
    printf ']}}\n'
  } > "$STUB_AUTOMATIONS_FILE"
}
write_all_automations() { write_automations "Factory intake sweep" "Factory health sweep" "Factory idea sweep" "Factory approval sweep" "Factory score summary"; }
set_policy_models() { # [CLAUDE_POLICY_KEY]
  local ck=${1:-}
  jq --arg ck "$ck" '.models |= with_entries(.value = (if .key == $ck then ["claude/claude-sonnet-5-6"] else ["opencode-go/deepseek-v4.1-flash"] end))' "$SFT/intake-policy.json" > "$T/policy.models.tmp" && mv "$T/policy.models.tmp" "$SFT/intake-policy.json"
  cp "$SFT/intake-policy.json" "$T/policy.before"
}
state_json() {
  if [ -f "$SFT/state/setup.json" ]; then
    jq -r "$1" "$SFT/state/setup.json" 2>/dev/null
  else
    printf '{}\n' | jq -r "$1" 2>/dev/null
  fi
}

BASESF="$T/base-home/.orca/software-factory"
mkdir -p "$T/base-home"
env HOME="$T/base-home" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
  CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/base-install.log" 2>&1 || {
  echo "baseline install failed:" >&2; cat "$T/base-install.log" >&2; exit 2; }

CASEHOME=""; SFT=""
write_dryrun_stub() { # PATH NAME
  local path=$1 name=$2
  {
    echo '#!/bin/bash'
    printf 'printf "%s %%s pwd=%%s\\n" "$*" "$PWD" >> "%s/called"\n' "$name" "$DRYRUN_FIX"
    printf '[ -f "%s/%s.out" ] && cat "%s/%s.out"\n' "$DRYRUN_FIX" "$name" "$DRYRUN_FIX" "$name"
    printf 'exit "$(cat "%s/%s.rc" 2>/dev/null || echo 0)"\n' "$DRYRUN_FIX" "$name"
  } > "$path"
  chmod +x "$path"
}
reset_dryrun() {
  rm -rf "$DRYRUN_FIX"
  mkdir -p "$DRYRUN_FIX"
  printf '0\n' > "$DRYRUN_FIX/watchdog.rc"
  printf '0\n' > "$DRYRUN_FIX/recover.rc"
  printf '1\n' > "$DRYRUN_FIX/precheck.rc"
  : > "$DRYRUN_FIX/watchdog.out"
  : > "$DRYRUN_FIX/recover.out"
  : > "$DRYRUN_FIX/precheck.out"
  : > "$DRYRUN_FIX/called"
}
set_dryrun_codes() { # WATCHDOG RECOVER PRECHECK
  printf '%s\n' "$1" > "$DRYRUN_FIX/watchdog.rc"
  printf '%s\n' "$2" > "$DRYRUN_FIX/recover.rc"
  printf '%s\n' "$3" > "$DRYRUN_FIX/precheck.rc"
}
set_dryrun_out() { # NAME TEXT
  printf '%s' "$2" > "$DRYRUN_FIX/$1.out"
}
new_home() { # NAME
  CASEHOME="$T/home-$1"
  mkdir -p "$CASEHOME/.orca"
  copy_tree "$BASESF" "$CASEHOME/.orca/software-factory" || exit 2
  SFT="$CASEHOME/.orca/software-factory"
  cp "$SFT/intake-policy.json" "$T/policy.before"
  : > "$STUB_LOG"; rm -f "$STUB_LOG.bad" "$STUB_BOT_FAIL" "$STUB_LABELS_FAIL" "$STUB_PLUGIN_LIST_FAIL" "$STUB_AUTOMATIONS_FAIL"
  rm -f "$STUB_LABELS_DIR"/*.json
  printf '%s\n' '{"result":{"automations":[]}}' > "$STUB_AUTOMATIONS_FILE"
  reset_dryrun
  write_dryrun_stub "$SFT/bin/watchdog.sh" watchdog
  write_dryrun_stub "$SFT/bin/recover.sh" recover
  write_dryrun_stub "$SFT/precheck-intake.sh" precheck
  unset STUB_JQ_FAIL STUB_AWK_FAIL STUB_BOT_JSON_AFTER STUB_BOT_JSON_AFTER_AT STUB_AUTOMATIONS_JSON STUB_AUTOMATIONS_CREATE_RC STUB_AUTOMATIONS_CREATE_OUT STUB_AUTOMATIONS_CREATE_FAIL_NAME STUB_BOT_SET_RC STUB_BOT_SET_OUT STUB_BOT_SET_FAIL_BOT 2>/dev/null || true
  export STUB_PLUGIN_JSON='{"result":{"plugins":[]}}'
  export STUB_PLUGIN_INSTALL_OUT='Orca needs approval: orca plugin approve pstonesudol.software-factory --approve stub-fingerprint-1234'
  export STUB_PLUGIN_INSTALL_RC=3
}
run_setup() { # OUT ARGS...
  local out=$1; shift
  ( cd "$T" && env HOME="$CASEHOME" "$D/setup/setup.sh" --sf "$SFT" "$@" ) </dev/null > "$out" 2>&1
  echo $?
}
run_setup_path() { # OUT PATH_VALUE ARGS...
  local out=$1 p=$2; shift 2
  ( cd "$T" && env HOME="$CASEHOME" PATH="$p" "$D/setup/setup.sh" --sf "$SFT" "$@" ) </dev/null > "$out" 2>&1
  echo $?
}
run_setup_feed() { # OUT INPUT ARGS...
  local out=$1 input=$2; shift 2
  ( cd "$T" && printf '%s' "$input" | env HOME="$CASEHOME" "$D/setup/setup.sh" --sf "$SFT" "$@" ) > "$out" 2>&1
  echo $?
}
cat > "$T/pty_run.py" <<'PY'
import os, pty, select, sys
out_path, ans_path = sys.argv[1], sys.argv[2]
cmd = sys.argv[3:]
with open(ans_path, "r") as f:
    answers = [line.rstrip("\n") for line in f]
pid, fd = pty.fork()
if pid == 0:
    if "CHILD_HOME" in os.environ:
        os.environ["HOME"] = os.environ["CHILD_HOME"]
    os.execvp(cmd[0], cmd)
buf = b""
idx = 0
while True:
    r, _, _ = select.select([fd], [], [], 30)
    if not r:
        try:
            os.kill(pid, 9)
        except OSError:
            pass
        break
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    buf += data
    if idx < len(answers) and buf.endswith(b"[y/N] "):
        os.write(fd, (answers[idx] + "\n").encode())
        idx += 1
_, status = os.waitpid(pid, 0)
with open(out_path, "wb") as f:
    f.write(buf.replace(b"\r\n", b"\n"))
if os.WIFEXITED(status):
    sys.exit(os.WEXITSTATUS(status))
sys.exit(1)
PY
run_setup_sf() { # OUT SF_DIR ARGS...
  local out=$1 sf=$2; shift 2
  ( cd "$T" && env HOME="$CASEHOME" "$D/setup/setup.sh" --sf "$sf" "$@" ) </dev/null > "$out" 2>&1
  echo $?
}
run_setup_pty_sf() { # OUT ANSWERS_FILE SF_DIR ARGS...
  local out=$1 ans=$2 sf=$3; shift 3
  mkdir -p "$T/pyhome"
  ( cd "$T" && env HOME="$T/pyhome" CHILD_HOME="$CASEHOME" python3 "$T/pty_run.py" "$out" "$ans" "$D/setup/setup.sh" --sf "$sf" "$@" )
  echo $?
}
run_setup_pty() { # OUT ANSWERS_FILE ARGS...
  local out=$1 ans=$2; shift 2
  run_setup_pty_sf "$out" "$ans" "$SFT" "$@"
}
run_setup_file() { # OUT INPUT_FILE ARGS...
  local out=$1 input=$2; shift 2
  ( cd "$T" && env HOME="$CASEHOME" "$D/setup/setup.sh" --sf "$SFT" "$@" < "$input" ) > "$out" 2>&1
  echo $?
}
allowed_calls() {
  [ ! -e "$STUB_LOG.bad" ] || return 1
  ! grep -vE '^orca (bot list --json|bot set --bot .+ --agent (opencode|claude) --model [^ ]+|automations list --json|automations create --name .+ --trigger .+ --bot Factory Lead --agent opencode --runs-in new --results-to chat( --precheck [^ ]+)? --prompt .+|linear team labels --team [^ ]+ --json|plugin list --json|plugin install pstonesudol/orca-software-factory-plugin)$' "$STUB_LOG" | grep -q .
}
no_write_calls() { ! grep -qE '^orca (bot set|automations create)' "$STUB_LOG"; }
no_state_file() { [ ! -e "$SFT/state/setup.json" ]; }
no_install_call() { ! grep -q '^orca plugin install' "$STUB_LOG"; }
no_plugin_call() { ! grep -q '^orca plugin' "$STUB_LOG"; }
no_approve_call() { ! grep -q -- '--approve' "$STUB_LOG" && ! grep -q '^orca plugin enable' "$STUB_LOG"; }
policy_same() { cmp -s "$T/policy.before" "$SFT/intake-policy.json"; }
# GNU stat reads -f as file system status, so the format flag is picked once instead of tried per call.
if stat -c '%a' / >/dev/null 2>&1; then SUITE_STAT_MODE=gnu; else SUITE_STAT_MODE=bsd; fi
file_mode() { # FILE -> octal mode, returning 1 when stat fails or the result is not octal
  local m
  if [ "$SUITE_STAT_MODE" = gnu ]; then
    m=$(stat -c '%a' "$1" 2>/dev/null) || return 1
  else
    m=$(stat -f '%Lp' "$1" 2>/dev/null) || return 1
  fi
  case "$m" in ''|*[!0-7]*) return 1;; esac
  printf '%s\n' "$m"
}
make_folder() { # FOLDER ID
  mkdir -p "$CASEHOME/.orca/bots/$1"
  printf '{"id":"%s","name":"x","agent":"opencode","avatar":"","members":[]}\n' "$2" > "$CASEHOME/.orca/bots/$1/bot.json"
}
copy_soul() { # FOLDER ROLE [LEAD_ID]
  if [ "${3:-}" = "" ]; then
    cp "$SFT/bots-rendered/$2/SOUL.md" "$CASEHOME/.orca/bots/$1/SOUL.md"
  else
    sed "s|<factory-lead-bot-id>|$3|g" "$SFT/bots-rendered/$2/SOUL.md" > "$CASEHOME/.orca/bots/$1/SOUL.md"
  fi
}
all_folders() { # [LEAD_TO_FILL]
  local i
  for i in 0 1 2 3 4 5 6 7 8 9; do
    make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
    if [ "$i" = 1 ] && [ -n "${1:-}" ]; then
      copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" "$1"
    else
      copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
    fi
  done
}
steps123_done() { write_all_labels; write_all_bots; all_folders id-lead; }
record_dry_run_pass() {
  mkdir -p "$SFT/state"
  printf '%s\n' '{"version":1,"dryRun":{"at":"2026-01-01T00:00:00Z","result":"pass","watchdog":0,"recover":0,"precheckIntake":1}}' > "$SFT/state/setup.json"
}
ready_no_models() { steps123_done; record_dry_run_pass; }
dashboard_ready() { steps123_done; write_all_automations; record_dry_run_pass; }
no_bot_set_calls() { ! grep -q '^orca bot set' "$STUB_LOG"; }
no_automations_create_calls() { ! grep -q '^orca automations create' "$STUB_LOG"; }
step_lines() { grep -E '^[1-7]\. ' "$1"; }

echo "--- fresh start"
new_home fresh; write_labels ENG; make_bots_json "$STUB_BOT_JSON"
find "$CASEHOME" | sort > "$T/fresh.before"
rc=$(run_setup "$T/fresh.out" --offline)
ok "fresh start exits 1" "[ $rc = 1 ]"
ok "fresh start prints seven numbered steps in order" "[ \"\$(grep -c '^[1-7]\\. ' '$T/fresh.out')\" = 7 ] && [ \"\$(grep '^[1-7]\\. ' '$T/fresh.out' | sed -n 1p | cut -d. -f1)\" = 1 ] && [ \"\$(grep '^[1-7]\\. ' '$T/fresh.out' | sed -n 7p | cut -d. -f1)\" = 7 ]"
ok "fresh start shows labels not done with exact missing names and place" "grep -q '^1\\. Labels: not done' '$T/fresh.out' && grep -q 'team ENG missing labels:.*agent-ready' '$T/fresh.out' && grep -q 'Team settings, Labels' '$T/fresh.out'"
ok "fresh start shows bots not done with missing names and manual steps" "grep -q '^2\\. Bots: not done' '$T/fresh.out' && grep -q 'Factory Lead' '$T/fresh.out' && grep -q 'Installer' '$T/fresh.out' && grep -q 'manual steps' '$T/fresh.out'"
ok "fresh start shows bot instructions not done" "grep -q '^3\\. Bot instructions: not done' '$T/fresh.out'"
ok "fresh start shows steps 4 to 6 as unknown, not done and not done with their next steps" "grep -q '^4\\. Models: unknown' '$T/fresh.out' && grep -q '   next: fix step 2 (Bots)' '$T/fresh.out' && grep -q '^5\\. Automations: not done' '$T/fresh.out' && grep -q '^6\\. First dry run: not done' '$T/fresh.out'"
ok "fresh start ends with doctor and a list of what is left" "grep -q '== setup/doctor.sh' '$T/fresh.out' && grep -q '^What is left:' '$T/fresh.out' && grep -q -- '- 4\\. Models: unknown' '$T/fresh.out'"
ok "fresh start writes nothing under HOME" "find '$CASEHOME' | sort | cmp -s - '$T/fresh.before'"
ok "fresh start leaves the policy byte-identical" "policy_same"
ok "fresh start only makes the allowed read calls" "allowed_calls && grep -q '^orca bot list --json$' '$STUB_LOG' && grep -q '^orca linear team labels --team ENG --json$' '$STUB_LOG' && grep -q '^orca plugin list --json$' '$STUB_LOG'"

echo "--- rerun after a finished part 1"
new_home rerun; write_all_labels; write_all_bots; all_folders id-lead
tree_stat "$CASEHOME" > "$T/rerun.before"
rc1=$(run_setup "$T/rerun1.out" --offline)
tree_stat "$CASEHOME" > "$T/rerun.mid"
rc2=$(run_setup "$T/rerun2.out" --offline)
tree_stat "$CASEHOME" > "$T/rerun.after"
ok "rerun shows steps 1 to 3 done" "grep -q '^1\\. Labels: done' '$T/rerun1.out' && grep -q '^2\\. Bots: done' '$T/rerun1.out' && grep -q '^3\\. Bot instructions: done' '$T/rerun1.out'"
ok "rerun asks no prompt" "! grep -q '\\[y/N\\]' '$T/rerun1.out'"
ok "rerun rewrites no file (mtime and bytes unchanged)" "cmp -s '$T/rerun.before' '$T/rerun.mid' && cmp -s '$T/rerun.mid' '$T/rerun.after'"
ok "rerun is idempotent (same output and exit code twice)" "[ $rc1 = $rc2 ] && cmp -s '$T/rerun1.out' '$T/rerun2.out'"
ok "rerun leaves the policy byte-identical and makes only allowed calls" "policy_same && allowed_calls"
ok "rerun creates no backup" "! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"
# An architect SOUL.md copied literally from bots-rendered with the placeholder is not done when one lead exists.
new_home rerun-literal; write_all_labels; write_all_bots; all_folders
tree_stat "$CASEHOME" > "$T/rerun-lit.before"
rc=$(run_setup "$T/rerun-lit.out" --offline)
tree_stat "$CASEHOME" > "$T/rerun-lit.after"
ok "literal rendered Architect placeholder with one lead is not done without a terminal" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: not done' '$T/rerun-lit.out' && grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q -- '- Architect: <factory-lead-bot-id> remains' '$T/rerun-lit.out'"
ok "literal rendered Architect placeholder without a terminal is not rewritten" "cmp -s '$T/rerun-lit.before' '$T/rerun-lit.after' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- partly finished setup with --yes"
new_home partial; write_labels ENG agent-ready needs-human idea
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}"
make_folder folder-lead id-lead; copy_soul folder-lead factory-lead
make_folder folder-arch id-arch; copy_soul folder-arch architect id-lead
make_folder folder-spec id-spec; copy_soul folder-spec spec-validator
make_folder folder-dev id-dev
make_folder folder-qa id-qa; : > "$CASEHOME/.orca/bots/folder-qa/SOUL.md"; chmod 640 "$CASEHOME/.orca/bots/folder-qa/SOUL.md"
make_folder folder-prm id-prm; copy_soul folder-prm pr-maintenance
make_folder folder-rev id-rev; printf 'custom changed code reviewer instructions\n' > "$CASEHOME/.orca/bots/folder-rev/SOUL.md"
make_folder folder-triage id-triage; copy_soul folder-triage lightweight-triage
rc=$(run_setup "$T/partial.out" --yes --offline)
ok "partly finished with --yes exits 1 while steps remain" "[ $rc = 1 ]"
ok "partly finished lists only the missing labels" "grep -q '^1\\. Labels: not done' '$T/partial.out' && grep -q 'team ENG missing labels:.*security' '$T/partial.out' && ! grep -q 'missing labels:.*agent-ready' '$T/partial.out'"
ok "partly finished lists the two missing bots" "grep -q '^2\\. Bots: not done' '$T/partial.out' && grep -q 'Complex Escalation' '$T/partial.out' && grep -q 'Installer' '$T/partial.out'"
ok "partly finished fills the missing and empty SOUL.md files after --yes" "cmp -s '$CASEHOME/.orca/bots/folder-dev/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md' && cmp -s '$CASEHOME/.orca/bots/folder-qa/SOUL.md' '$SFT/bots-rendered/qa-validator/SOUL.md'"
ok "filling an existing empty SOUL.md keeps its file mode and leaves no temporary file" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-qa/SOUL.md')\" = 640 ] && ! find '$CASEHOME/.orca/bots' -name '.SOUL.md.setup.*' | grep -q ."
ok "filling a previously missing SOUL.md gets the normal new-file mode from 0666 and the umask" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-dev/SOUL.md')\" = '$expected_new_mode' ]"
ok "partly finished leaves the changed SOUL.md alone with --yes and lists it remaining" "grep -qx 'custom changed code reviewer instructions' '$CASEHOME/.orca/bots/folder-rev/SOUL.md' && grep -q '^3\\. Bot instructions: not done' '$T/partial.out' && grep -q 'Code Reviewer: SOUL.md differs' '$T/partial.out'"
ok "partly finished writes a backup only for a replacement actually made (none here)" "! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"
ok "partly finished leaves the policy byte-identical and makes only allowed calls" "policy_same && allowed_calls"

echo "--- GNU-style stat first in PATH"
new_home gnustat; write_all_labels; write_all_bots; all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-3/SOUL.md"
: > "$CASEHOME/.orca/bots/folder-4/SOUL.md"; chmod 640 "$CASEHOME/.orca/bots/folder-4/SOUL.md"
printf 'old gnu stat changed\n' > "$CASEHOME/.orca/bots/folder-6/SOUL.md"; chmod 640 "$CASEHOME/.orca/bots/folder-6/SOUL.md"
ok "fake GNU stat prints text and fails for -f, and works for -c" "! PATH='$T/gnustat:$PATH' stat -f '%Lp' '$CASEHOME' >/dev/null 2>&1 && [ \"\$(PATH='$T/gnustat:$PATH' stat -c '%a' '$CASEHOME/.orca/bots/folder-4/SOUL.md')\" = 640 ]"
printf 'y\ny\nn\nn\nn\nn\n' > "$T/gnustat.ans"
old_path=$PATH; PATH="$T/gnustat:$PATH"; export PATH
rc=$(run_setup_pty "$T/gnustat.out" "$T/gnustat.ans" --offline)
PATH=$old_path; export PATH
ok "GNU-style stat first in PATH exits 1 while steps remain and asks both questions" "[ $rc = 1 ] && grep -q '\\[y/N\\]' '$T/gnustat.out' && grep -q '^3\\. Bot instructions: not done' '$T/gnustat.out'"
ok "GNU-style stat first in PATH keeps the mode of an existing empty SOUL.md" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-4/SOUL.md')\" = 640 ] && cmp -s '$CASEHOME/.orca/bots/folder-4/SOUL.md' '$SFT/bots-rendered/qa-validator/SOUL.md'"
ok "GNU-style stat first in PATH fills a missing SOUL.md with the new-file mode, not 0600" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-3/SOUL.md')\" = '$expected_new_mode' ]"
ok "GNU-style stat first in PATH keeps the mode of a replaced changed SOUL.md" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-6/SOUL.md')\" = 640 ] && cmp -s '$CASEHOME/.orca/bots/folder-6/SOUL.md' '$SFT/bots-rendered/code-reviewer/SOUL.md' && ! find '$CASEHOME/.orca/bots' -name '.SOUL.md.setup.*' | grep -q ."

echo "--- changed SOUL.md with an explicit yes on a pseudo terminal"
new_home changed; write_all_labels; write_all_bots; all_folders id-lead
mkdir -p "$CASEHOME/.orca/bots/folder-3"
printf 'my old custom instructions\n' > "$CASEHOME/.orca/bots/folder-3/SOUL.md"
chmod 640 "$CASEHOME/.orca/bots/folder-3/SOUL.md"
printf 'y\nn\nn\nn\nn\n' > "$T/changed.ans"
rc=$(run_setup_pty "$T/changed.out" "$T/changed.ans" --offline)
ok "changed SOUL.md with a terminal yes exits 1 (steps 4 to 6 remain)" "[ $rc = 1 ]"
ok "changed SOUL.md asks on the terminal and prints the first 40 lines of a unified diff" "grep -q '\\[y/N\\]' '$T/changed.out' && grep -q 'diff for Developer' '$T/changed.out' && grep -q '^--- ' '$T/changed.out' && grep -q '^+++ ' '$T/changed.out' && grep -q '^@@' '$T/changed.out'"
ok "changed SOUL.md diff goes from current to rendered so plus lines are what will be added" "grep -qxF -- \"+\$(sed -n '1p' '$SFT/bots-rendered/developer/SOUL.md')\" '$T/changed.out' && grep -qxF -- '-my old custom instructions' '$T/changed.out'"
ok "changed SOUL.md replaces the file with the rendered content" "cmp -s '$CASEHOME/.orca/bots/folder-3/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md'"
ok "replacing a SOUL.md keeps its file mode and leaves no temporary file" "[ \"\$(file_mode '$CASEHOME/.orca/bots/folder-3/SOUL.md')\" = 640 ] && ! find '$CASEHOME/.orca/bots' -name '.SOUL.md.setup.*' | grep -q ."
ok "changed SOUL.md writes the old content under backups/setup-<timestamp>/<folder>/SOUL.md" "[ \"\$(find '$SFT/backups' -path '*/setup-*/*/SOUL.md' 2>/dev/null | wc -l | tr -d ' ')\" = 1 ] && grep -rqx 'my old custom instructions' '$SFT/backups'"
ok "changed SOUL.md never modifies bots-rendered and leaves the policy identical" "grep -q '<factory-lead-bot-id>' '$SFT/bots-rendered/architect/SOUL.md' && policy_same && allowed_calls"

echo "--- piped and file stdin without a terminal change nothing"
new_home pipe; write_all_labels; write_all_bots; all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-3/SOUL.md"
printf 'changed piped content\n' > "$CASEHOME/.orca/bots/folder-6/SOUL.md"
find "$CASEHOME" | sort > "$T/pipe.before"
rc=$(run_setup_feed "$T/pipe.out" "yes
yes
yes
" --offline)
find "$CASEHOME" | sort > "$T/pipe.after"
ok "piped yes without --yes changes nothing and exits 1" "[ $rc = 1 ] && cmp -s '$T/pipe.before' '$T/pipe.after' && [ ! -e '$CASEHOME/.orca/bots/folder-3/SOUL.md' ] && grep -qx 'changed piped content' '$CASEHOME/.orca/bots/folder-6/SOUL.md'"
ok "piped yes without a terminal prompts for nothing, prints what is left and leaves no backup" "! grep -q '\\[y/N\\]' '$T/pipe.out' && grep -q '^What is left:' '$T/pipe.out' && grep -q 'without a terminal or --yes' '$T/pipe.out' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1 && policy_same && allowed_calls"
printf 'yes\nyes\nyes\n' > "$T/file.ans"
rc=$(run_setup_file "$T/file.out" "$T/file.ans" --offline)
ok "file stdin yes without --yes changes nothing and exits 1" "[ $rc = 1 ] && cmp -s '$T/pipe.before' '$T/pipe.after' && grep -q '^What is left:' '$T/file.out' && ! grep -q '\\[y/N\\]' '$T/file.out'"

echo "--- dry run"
new_home dry; write_labels ENG agent-ready needs-human
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}"
all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-3/SOUL.md"
: > "$CASEHOME/.orca/bots/folder-4/SOUL.md"
printf 'changed dry run content\n' > "$CASEHOME/.orca/bots/folder-6/SOUL.md"
rm -rf "$CASEHOME/.orca/bots/folder-9"
find "$CASEHOME" | sort > "$T/dry.before"
rc=$(run_setup "$T/dry.out" --dry-run --offline)
find "$CASEHOME" | sort > "$T/dry.after"
ok "dry run exits 1 while steps remain" "[ $rc = 1 ]"
ok "dry run prints the same numbered step list as a real run" "grep -E '^[1-7]\\. ' '$T/dry.out' | cut -d. -f1 > '$T/dry.steps' && run_setup '$T/dry-real.out' --offline >/dev/null && grep -E '^[1-7]\\. ' '$T/dry-real.out' | cut -d. -f1 > '$T/dry-real.steps' && cmp -s '$T/dry.steps' '$T/dry-real.steps' && grep -E '^[1-6]\\. ' '$T/dry.out' > '$T/dry.steps16' && grep -E '^[1-6]\\. ' '$T/dry-real.out' > '$T/dry-real.steps16' && cmp -s '$T/dry.steps16' '$T/dry-real.steps16'"
ok "dry run describes the actions it would take without doing them" "grep -q 'dry run: would fill' '$T/dry.out' && grep -q 'dry run: would show a diff' '$T/dry.out' && grep -q 'dry run: would run: bash' '$T/dry.out' && grep -q 'setup/doctor.sh' '$T/dry.out'"
ok "dry run prompts for nothing and does not run doctor" "! grep -q '\\[y/N\\]' '$T/dry.out' && ! grep -q '^RESULT: ' '$T/dry.out' && ! grep -q '== setup/doctor.sh' '$T/dry.out'"
ok "dry run creates or changes no file under HOME" "cmp -s '$T/dry.before' '$T/dry.after'"
ok "dry run leaves the policy identical" "policy_same"
# With steps 1 to 3 done the dry run still exits 1, because steps 4 to 6 remain and doctor is not run.
new_home drydone; write_all_labels; write_all_bots; all_folders id-lead
find "$CASEHOME" | sort > "$T/drydone.before"
rc=$(run_setup "$T/drydone.out" --dry-run --offline)
find "$CASEHOME" | sort > "$T/drydone.after"
ok "dry run exits 1 when steps 1 to 3 are done but steps 4 to 6 remain" "[ $rc = 1 ] && grep -q '^1\\. Labels: done' '$T/drydone.out' && grep -q '^3\\. Bot instructions: done' '$T/drydone.out' && grep -q '^4\\. Models: not done' '$T/drydone.out'"
ok "dry run with steps 1 to 3 done runs no doctor, prompts nothing and changes nothing" "! grep -q '== setup/doctor.sh' '$T/drydone.out' && ! grep -q 'RESULT: ' '$T/drydone.out' && ! grep -q '\\[y/N\\]' '$T/drydone.out' && cmp -s '$T/drydone.before' '$T/drydone.after'"

echo "--- no terminal: without and with --yes"
new_home notty; write_all_labels; write_all_bots; all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-3/SOUL.md"
printf 'changed no terminal\n' > "$CASEHOME/.orca/bots/folder-6/SOUL.md"
find "$CASEHOME" | sort > "$T/notty.before"
rc=$(run_setup "$T/notty.out" --offline)
find "$CASEHOME" | sort > "$T/notty.after"
ok "no terminal without --yes changes nothing, prints the list and exits 1" "[ $rc = 1 ] && cmp -s '$T/notty.before' '$T/notty.after' && grep -q '^What is left:' '$T/notty.out'"
ok "no terminal without --yes does not prompt or wait" "! grep -q '\\[y/N\\]' '$T/notty.out' && grep -q 'without a terminal or --yes' '$T/notty.out'"
rc=$(run_setup "$T/yes.out" --yes --offline)
ok "no terminal with --yes fills the allowed missing file and exits 1" "[ $rc = 1 ] && cmp -s '$CASEHOME/.orca/bots/folder-3/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md'"
ok "no terminal with --yes still never replaces changed instructions and writes no backup" "grep -qx 'changed no terminal' '$CASEHOME/.orca/bots/folder-6/SOUL.md' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1 && allowed_calls && policy_same"

echo "--- labels check again and skip for now on a pseudo terminal"
new_home labelrecheck; write_labels ENG agent-ready; write_all_bots; all_folders id-lead
printf 'y\nn\nn\nn\nn\nn\n' > "$T/labelrecheck.ans"
rc=$(run_setup_pty "$T/labelrecheck.out" "$T/labelrecheck.ans" --offline)
ok "labels check again asks again and re-reads the labels before skipping" "[ $rc = 1 ] && grep -q '^1\\. Labels: not done' '$T/labelrecheck.out' && [ \"\$(grep -c 'check again now (y) or skip for now' '$T/labelrecheck.out')\" -ge 2 ] && [ \"\$(grep -c '^orca linear team labels --team ENG --json$' '$STUB_LOG')\" = 2 ]"
new_home labelskip; write_labels ENG agent-ready; write_all_bots; all_folders id-lead
tree_stat "$CASEHOME" > "$T/labelskip.before"
printf 'n\nn\nn\nn\nn\n' > "$T/labelskip.ans"
rc=$(run_setup_pty "$T/labelskip.out" "$T/labelskip.ans" --offline)
tree_stat "$CASEHOME" > "$T/labelskip.after"
ok "labels skip for now asks once, reads once and changes nothing" "[ $rc = 1 ] && grep -q '^1\\. Labels: not done' '$T/labelskip.out' && [ \"\$(grep -c 'check again now (y) or skip for now' '$T/labelskip.out')\" = 1 ] && [ \"\$(grep -c '^orca linear team labels --team ENG --json$' '$STUB_LOG')\" = 1 ] && cmp -s '$T/labelskip.before' '$T/labelskip.after'"

echo "--- bots check again and skip for now on a pseudo terminal"
new_home botrecheck; write_all_labels; make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}"
for i in 0 1 2 3 4 5 6 7 8; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" id-lead; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
printf 'y\nn\nn\nn\nn\nn\n' > "$T/botrecheck.ans"
rc=$(run_setup_pty "$T/botrecheck.out" "$T/botrecheck.ans" --offline)
ok "bots check again asks again and re-reads the bot list before skipping" "[ $rc = 1 ] && grep -q '^2\\. Bots: not done' '$T/botrecheck.out' && grep -q 'Installer' '$T/botrecheck.out' && [ \"\$(grep -c 'check again now (y) or skip for now' '$T/botrecheck.out')\" -ge 2 ] && [ \"\$(grep -c '^orca bot list --json$' '$STUB_LOG')\" = 2 ]"
new_home botsskip; write_all_labels; make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}"
for i in 0 1 2 3 4 5 6 7 8; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" id-lead; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
tree_stat "$CASEHOME" > "$T/botsskip.before"
printf 'n\nn\nn\nn\nn\n' > "$T/botsskip.ans"
rc=$(run_setup_pty "$T/botsskip.out" "$T/botsskip.ans" --offline)
tree_stat "$CASEHOME" > "$T/botsskip.after"
ok "bots skip for now asks once, reads once and changes nothing" "[ $rc = 1 ] && grep -q '^2\\. Bots: not done' '$T/botsskip.out' && [ \"\$(grep -c 'check again now (y) or skip for now' '$T/botsskip.out')\" = 1 ] && [ \"\$(grep -c '^orca bot list --json$' '$STUB_LOG')\" = 1 ] && cmp -s '$T/botsskip.before' '$T/botsskip.after'"

echo "--- bots check again picks up a newly created Factory Lead for step 3"
new_home leadrecheck; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
make_bots_json "$T/fixtures/bots-after.json" "${BOT_SPECS[@]}"
export STUB_BOT_JSON_AFTER="$T/fixtures/bots-after.json"
all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-1/SOUL.md"
printf 'y\ny\nn\nn\nn\nn\n' > "$T/leadrecheck.ans"
rc=$(run_setup_pty "$T/leadrecheck.out" "$T/leadrecheck.ans" --offline)
unset STUB_BOT_JSON_AFTER
ok "check again after the user creates the Factory Lead refreshes the bot list before step 3" "[ $rc = 1 ] && grep -q 'check again: bots are now done' '$T/leadrecheck.out' && grep -q 'filled Architect: .*folder-1/SOUL.md' '$T/leadrecheck.out' && ! grep -q -- '- 3\\. Bot instructions:' '$T/leadrecheck.out'"
ok "step 3 fills the missing Architect SOUL.md with the refreshed Factory Lead id, not the placeholder" "grep -q 'bot:id-lead' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' <(sed 's|<factory-lead-bot-id>|id-lead|g' '$SFT/bots-rendered/architect/SOUL.md')"
ok "the check again flow makes exactly two bot list reads and only allowed calls" "[ \"\$(grep -c '^orca bot list --json$' '$STUB_LOG')\" = 2 ] && allowed_calls && policy_same"

echo "--- unreadable reads"
new_home unreadable; write_all_labels; write_all_bots; all_folders id-lead
: > "$STUB_BOT_FAIL"; : > "$STUB_LABELS_FAIL"
rm -rf "$CASEHOME/.orca/bots"; mkdir -p "$CASEHOME/.orca/bots/folder-3"
find "$CASEHOME" | sort > "$T/unread.before"
rc=$(run_setup "$T/unread.out" --yes --offline)
find "$CASEHOME" | sort > "$T/unread.after"
grep -vF "$SFT/state/setup.json" "$T/unread.after" > "$T/unread.after.nostate"
ok "failing reads show unknown, never not done" "[ $rc = 1 ] && grep -q '^1\\. Labels: unknown' '$T/unread.out' && grep -q '^2\\. Bots: unknown' '$T/unread.out' && grep -q '^3\\. Bot instructions: unknown' '$T/unread.out' && ! grep -qE '^[123]\\. (Labels|Bots|Bot instructions): not done' '$T/unread.out'"
ok "failing reads create nothing, set no bot and only the dry run pass is recorded" "cmp -s '$T/unread.before' '$T/unread.after.nostate' && [ \"\$(state_json '.dryRun.result')\" = pass ] && no_write_calls && policy_same && allowed_calls"

echo "--- unreachable Orca server"
new_home unreachable; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}"
jq '.result.unreachable = [{"name":"remote","error":"connection refused"}]' "$STUB_BOT_JSON" > "$T/unreachable.json" && mv "$T/unreachable.json" "$STUB_BOT_JSON"
all_folders id-lead
find "$CASEHOME" | sort > "$T/unreachable.before"
rc=$(run_setup "$T/unreachable.out" --yes --offline)
find "$CASEHOME" | sort > "$T/unreachable.after"
grep -vF "$SFT/state/setup.json" "$T/unreachable.after" > "$T/unreachable.after.nostate"
ok "an unreachable Orca server makes Bots and Bot instructions unknown, not missing or leftover" "[ $rc = 1 ] && grep -q '^2\\. Bots: unknown' '$T/unreachable.out' && grep -q '^3\\. Bot instructions: unknown' '$T/unreachable.out' && ! grep -q 'missing bots' '$T/unreachable.out' && ! grep -q 'leftover' '$T/unreachable.out' && ! grep -qE '^[23]\\. (Bots|Bot instructions): not done' '$T/unreachable.out'"
ok "an unreachable Orca server is named as the reason and changes nothing but the dry run record" "grep -q 'unreachable' '$T/unreachable.out' && cmp -s '$T/unreachable.before' '$T/unreachable.after.nostate' && [ \"\$(state_json '.dryRun.result')\" = pass ] && no_write_calls && policy_same && allowed_calls && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- failed jq or awk gives unknown, never missing or no duplicates"
new_home jqlabels; write_all_labels; write_all_bots; all_folders id-lead
export STUB_JQ_FAIL='.result.labels'
rc=$(run_setup "$T/jqlabels.out" --offline)
unset STUB_JQ_FAIL
ok "failed jq on labels shows Labels unknown, not not done" "[ $rc = 1 ] && grep -q '^1\\. Labels: unknown' '$T/jqlabels.out' && ! grep -q '^1\\. Labels: not done' '$T/jqlabels.out' && ! grep -q 'missing labels' '$T/jqlabels.out'"

new_home jqteams; write_all_labels; write_all_bots; all_folders id-lead
export STUB_JQ_FAIL='.repositories[]?'
rc=$(run_setup "$T/jqteams.out" --offline)
unset STUB_JQ_FAIL
ok "failed jq reading teams shows Labels unknown, not not done with no team" "[ $rc = 1 ] && grep -q '^1\\. Labels: unknown' '$T/jqteams.out' && ! grep -q 'no team found' '$T/jqteams.out'"

new_home jqbots; write_all_labels; write_all_bots; all_folders id-lead
export STUB_JQ_FAIL='.result.bots[]?'
rc=$(run_setup "$T/jqbots.out" --offline)
unset STUB_JQ_FAIL
ok "failed jq on bot rows shows Bots and Bot instructions unknown, not missing" "[ $rc = 1 ] && grep -q '^2\\. Bots: unknown' '$T/jqbots.out' && grep -q '^3\\. Bot instructions: unknown' '$T/jqbots.out' && ! grep -q 'missing bots' '$T/jqbots.out'"

new_home awkcnt; write_all_labels; write_all_bots; all_folders id-lead
export STUB_AWK_FAIL='$2 == n'
rc=$(run_setup "$T/awkcnt.out" --offline)
unset STUB_AWK_FAIL
ok "failed awk counting bots shows Bots unknown, not done or missing" "[ $rc = 1 ] && grep -q '^2\\. Bots: unknown' '$T/awkcnt.out' && ! grep -q '^2\\. Bots: \\(done\\|not done\\)' '$T/awkcnt.out' && ! grep -q 'missing bots' '$T/awkcnt.out'"

new_home awkdup; write_all_labels; write_all_bots; all_folders id-lead
export STUB_AWK_FAIL='for (n in c)'
rc=$(run_setup "$T/awkdup.out" --offline)
unset STUB_AWK_FAIL
ok "failed awk for duplicates shows Bots unknown, not done with no duplicates" "[ $rc = 1 ] && grep -q '^2\\. Bots: unknown' '$T/awkdup.out' && ! grep -q '^2\\. Bots: done' '$T/awkdup.out' && ! grep -q 'duplicate bot name' '$T/awkdup.out'"

new_home awklead; write_all_labels; write_all_bots; all_folders id-lead
export STUB_AWK_FAIL='Factory Lead'
rc=$(run_setup "$T/awklead.out" --offline)
unset STUB_AWK_FAIL
ok "failed awk resolving the Factory Lead shows Bots and Bot instructions unknown" "[ $rc = 1 ] && grep -q '^2\\. Bots: unknown' '$T/awklead.out' && grep -q '^3\\. Bot instructions: unknown' '$T/awklead.out' && ! grep -q '^2\\. Bots: \\(done\\|not done\\)' '$T/awklead.out'"

echo "--- dashboard (optional) step"
new_home dashno; dashboard_ready
printf '\n' > "$T/dashno.ans"
rc=$(run_setup_pty "$T/dashno.out" "$T/dashno.ans" --offline)
ok "dashboard default no on a terminal asks once and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not installed$' '$T/dashno.out' && [ \"\$(grep -c '\\[y/N\\]' '$T/dashno.out')\" = 1 ] && grep -q 'orca plugin install pstonesudol/orca-software-factory-plugin later' '$T/dashno.out' && no_install_call && no_approve_call && allowed_calls"
ok "dashboard step sits after step 6 and before setup/doctor.sh" "n6=\$(grep -n '^6\\. First dry run: ' '$T/dashno.out' | cut -d: -f1); n7=\$(grep -n '^7\\. Dashboard (optional): ' '$T/dashno.out' | cut -d: -f1); nd=\$(grep -n '^== setup/doctor.sh' '$T/dashno.out' | cut -d: -f1); [ -n \"\$n6\" ] && [ -n \"\$n7\" ] && [ -n \"\$nd\" ] && [ \"\$n6\" -lt \"\$n7\" ] && [ \"\$n7\" -lt \"\$nd\" ]"
new_home dashn; dashboard_ready
printf 'n\n' > "$T/dashn.ans"
rc=$(run_setup_pty "$T/dashn.out" "$T/dashn.ans" --offline)
ok "dashboard answering n installs nothing and prints the install command for later" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not installed$' '$T/dashn.out' && grep -q 'orca plugin install pstonesudol/orca-software-factory-plugin later' '$T/dashn.out' && [ \"\$(grep -c '\\[y/N\\]' '$T/dashn.out')\" = 1 ] && no_install_call && no_approve_call && allowed_calls"

new_home dashyes; dashboard_ready
printf 'y\n' > "$T/dashyes.ans"
rc=$(run_setup_pty "$T/dashyes.out" "$T/dashyes.ans" --offline)
ok "dashboard answering y runs the exact install once and never passes --approve" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not installed$' '$T/dashyes.out' && [ \"\$(grep -c '^orca plugin install pstonesudol/orca-software-factory-plugin$' '$STUB_LOG')\" = 1 ] && no_approve_call && allowed_calls"
ok "dashboard install exit 3 prints Orca output unchanged, its approve command and fingerprint, and the exact approval line" "grep -qxF '$STUB_PLUGIN_INSTALL_OUT' '$T/dashyes.out' && grep -qF 'orca plugin approve pstonesudol.software-factory --approve stub-fingerprint-1234' '$T/dashyes.out' && grep -qxF 'Read what the dashboard is allowed to do. If you agree, run the command above yourself. Setup never approves it.' '$T/dashyes.out' && no_approve_call"

new_home dash3yes; dashboard_ready
rc=$(run_setup "$T/dash3yes.out" --yes --offline)
ok "dashboard --yes without a terminal attempts the install and treats exit 3 as the normal approval path" "[ $rc = 1 ] && grep -qxF '$STUB_PLUGIN_INSTALL_OUT' '$T/dash3yes.out' && grep -qxF 'Read what the dashboard is allowed to do. If you agree, run the command above yourself. Setup never approves it.' '$T/dash3yes.out' && [ \"\$(grep -c '^orca plugin install pstonesudol/orca-software-factory-plugin$' '$STUB_LOG')\" = 1 ] && no_approve_call && allowed_calls"

new_home dash0; dashboard_ready
STUB_PLUGIN_INSTALL_RC=0; STUB_PLUGIN_INSTALL_OUT='Installed pstonesudol.software-factory 0.4.2'
rc=$(run_setup "$T/dash0.out" --yes --offline)
ok "dashboard install exit 0 reports the dashboard as installed, keeps one step 7 line and never approves" "[ $rc = 1 ] && grep -qx '7\\. Dashboard (optional): installed' '$T/dash0.out' && [ \"\$(grep -c '^7\\. ' '$T/dash0.out')\" = 1 ] && ! grep -q 'not installed' '$T/dash0.out' && grep -qxF 'Installed pstonesudol.software-factory 0.4.2' '$T/dash0.out' && ! grep -q 'Setup never approves it' '$T/dash0.out' && [ \"\$(grep -c '^orca plugin install pstonesudol/orca-software-factory-plugin$' '$STUB_LOG')\" = 1 ] && no_approve_call && allowed_calls"

new_home dash1; dashboard_ready
STUB_PLUGIN_INSTALL_RC=1; STUB_PLUGIN_INSTALL_OUT='Orca error: no release found for pstonesudol/orca-software-factory-plugin'
rc=$(run_setup "$T/dash1.out" --yes --offline)
ok "dashboard install failure prints Orca error and a plain line naming the exit code and continues" "[ $rc = 1 ] && grep -qxF 'Orca error: no release found for pstonesudol/orca-software-factory-plugin' '$T/dash1.out' && grep -q 'dashboard install failed: orca plugin install exited 1; setup continues' '$T/dash1.out' && grep -q '^== setup/doctor.sh' '$T/dash1.out' && grep -q '^What is left:' '$T/dash1.out' && ! grep -q 'Setup never approves it' '$T/dash1.out' && ! grep -q 'the dashboard is installed' '$T/dash1.out' && no_approve_call && allowed_calls"

mkdir -p "$T/noorca"
for f in /bin/* /usr/bin/*; do
  [ -x "$f" ] && [ ! -d "$f" ] || continue
  b=${f##*/}
  [ "$b" = orca ] && continue
  [ -e "$T/noorca/$b" ] || ln -s "$f" "$T/noorca/$b"
done
for c in jq awk docker gh; do ln -sf "$T/stub/$c" "$T/noorca/$c"; done
ok "the no-orca test PATH really has no orca command" "! PATH='$T/noorca' command -v orca >/dev/null 2>&1"
new_home dashnoorca; dashboard_ready
rc=$(run_setup_path "$T/dashnoorca.out" "$T/noorca" --offline)
ok "dashboard missing orca prints a plain reason, asks nothing and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): unknown$' '$T/dashnoorca.out' && grep -q 'skipped: orca is not on PATH' '$T/dashnoorca.out' && ! grep -q '\\[y/N\\]' '$T/dashnoorca.out' && no_install_call && no_approve_call && ! grep -q '^orca plugin list --json$' '$STUB_LOG'"

new_home dashbadlist; dashboard_ready
: > "$STUB_PLUGIN_LIST_FAIL"
rc=$(run_setup "$T/dashbadlist.out" --yes --offline)
ok "dashboard unreadable plugin list from a failed read prints a plain reason, asks nothing and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): unknown$' '$T/dashbadlist.out' && grep -q 'skipped: could not read orca plugin list --json' '$T/dashbadlist.out' && ! grep -q '\\[y/N\\]' '$T/dashbadlist.out' && no_install_call && no_approve_call && allowed_calls"
new_home dashbadjson; dashboard_ready
export STUB_PLUGIN_JSON='not json'
rc=$(run_setup "$T/dashbadjson.out" --yes --offline)
ok "dashboard malformed plugin list prints a plain reason, asks nothing and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): unknown$' '$T/dashbadjson.out' && grep -q 'skipped: could not read orca plugin list --json' '$T/dashbadjson.out' && ! grep -q '\\[y/N\\]' '$T/dashbadjson.out' && no_install_call && no_approve_call && allowed_calls"
new_home dashbadshape; dashboard_ready
export STUB_PLUGIN_JSON='{"result":{"plugins":"not an array"}}'
rc=$(run_setup "$T/dashbadshape.out" --yes --offline)
ok "dashboard plugin list whose plugins field is not an array prints a plain reason and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): unknown$' '$T/dashbadshape.out' && grep -q 'skipped: could not read orca plugin list --json' '$T/dashbadshape.out' && ! grep -q '\\[y/N\\]' '$T/dashbadshape.out' && no_install_call && no_approve_call && allowed_calls"

new_home dashinstalled; dashboard_ready
export STUB_PLUGIN_JSON='{"result":{"plugins":[{"pluginKey":"pstonesudol.software-factory","version":"0.4.2"}]}}'
rc=$(run_setup "$T/dashinstalled.out" --yes --offline)
ok "dashboard already installed shows its version, asks nothing, installs nothing and names the update command" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): installed (0\\.4\\.2)$' '$T/dashinstalled.out' && grep -q 'orca plugin update pstonesudol\\.software-factory' '$T/dashinstalled.out' && grep -q 'setup never updates it' '$T/dashinstalled.out' && ! grep -q '\\[y/N\\]' '$T/dashinstalled.out' && no_install_call && no_approve_call && allowed_calls && [ \"\$(grep -c '^orca plugin list --json$' '$STUB_LOG')\" = 1 ]"
new_home dashinstalledunknown; dashboard_ready
export STUB_PLUGIN_JSON='{"result":{"plugins":[{"pluginKey":"pstonesudol.software-factory"}]}}'
rc=$(run_setup "$T/dashinstalledunknown.out" --offline)
ok "dashboard already installed without a version shows unknown as its version" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): installed (unknown)$' '$T/dashinstalledunknown.out' && grep -q 'orca plugin update pstonesudol\\.software-factory' '$T/dashinstalledunknown.out' && no_install_call && no_approve_call && allowed_calls"

new_home dashdry; dashboard_ready
find "$CASEHOME" | sort > "$T/dashdry.before"
rc=$(run_setup "$T/dashdry.out" --dry-run --offline)
find "$CASEHOME" | sort > "$T/dashdry.after"
ok "dashboard dry run prints step 7 not checked and the exact install command without any plugin call or writing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not checked because this is a dry run$' '$T/dashdry.out' && grep -qF 'dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin' '$T/dashdry.out' && no_plugin_call && no_approve_call && allowed_calls && cmp -s '$T/dashdry.before' '$T/dashdry.after' && policy_same"
new_home dashdryyes; dashboard_ready
rc=$(run_setup "$T/dashdryyes.out" --dry-run --yes --offline)
ok "dashboard dry run with --yes still prints not checked and the command and makes no plugin call" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not checked because this is a dry run$' '$T/dashdryyes.out' && grep -qF 'dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin' '$T/dashdryyes.out' && no_plugin_call && no_approve_call && allowed_calls"
new_home dashdryinstalled; dashboard_ready
export STUB_PLUGIN_JSON='{"result":{"plugins":[{"pluginKey":"pstonesudol.software-factory","version":"0.4.2"}]}}'
rc=$(run_setup "$T/dashdryinstalled.out" --dry-run --offline)
ok "dashboard dry run with the plugin installed makes no plugin call and still prints not checked and the command" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not checked because this is a dry run$' '$T/dashdryinstalled.out' && grep -qF 'dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin' '$T/dashdryinstalled.out' && no_plugin_call && no_approve_call && allowed_calls"
new_home dashdrybadlist; dashboard_ready
: > "$STUB_PLUGIN_LIST_FAIL"
rc=$(run_setup "$T/dashdrybadlist.out" --dry-run --offline)
ok "dashboard dry run with an unreadable plugin list makes no plugin call and still prints not checked and the command" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not checked because this is a dry run$' '$T/dashdrybadlist.out' && grep -qF 'dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin' '$T/dashdrybadlist.out' && no_plugin_call && no_approve_call && allowed_calls"
new_home dashdrynoorca; dashboard_ready
rc=$(run_setup_path "$T/dashdrynoorca.out" "$T/noorca" --dry-run --offline)
ok "dashboard dry run without orca makes no plugin call and still prints not checked and the command" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not checked because this is a dry run$' '$T/dashdrynoorca.out' && grep -qF 'dry run: would offer to install the dashboard with: orca plugin install pstonesudol/orca-software-factory-plugin' '$T/dashdrynoorca.out' && no_plugin_call && no_approve_call && ! grep -q '^orca plugin list --json$' '$STUB_LOG'"

new_home dashnotty; dashboard_ready
rc=$(run_setup "$T/dashnotty.out" --offline)
ok "dashboard without a terminal and without --yes skips the question, names the install command and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not installed$' '$T/dashnotty.out' && grep -qF 'skipped: no terminal and no --yes; run orca plugin install pstonesudol/orca-software-factory-plugin later' '$T/dashnotty.out' && ! grep -q '\\[y/N\\]' '$T/dashnotty.out' && no_install_call && no_approve_call && allowed_calls"
new_home dashpipe; dashboard_ready
printf 'y\ny\ny\ny\n' > "$T/dashpipe.feed"
rc=$(run_setup_file "$T/dashpipe.out" "$T/dashpipe.feed" --offline)
ok "dashboard file stdin with yes but no terminal skips the question and installs nothing" "[ $rc = 1 ] && grep -q '^7\\. Dashboard (optional): not installed$' '$T/dashpipe.out' && ! grep -q '\\[y/N\\]' '$T/dashpipe.out' && no_install_call && no_approve_call && allowed_calls"

echo "--- dashboard changes neither What is left nor the exit code"
new_home eq-base; dashboard_ready
rc=$(run_setup "$T/eq-base.out" --offline)
printf '%s\n' "$rc" > "$T/eq.base.rc"; sed -n '/^What is left:/,$p' "$T/eq-base.out" > "$T/eq.base.left"
new_home eq-0; dashboard_ready
STUB_PLUGIN_INSTALL_RC=0; STUB_PLUGIN_INSTALL_OUT='Installed pstonesudol.software-factory 0.4.2'
rc=$(run_setup "$T/eq-0.out" --yes --offline)
printf '%s\n' "$rc" > "$T/eq-0.rc"; sed -n '/^What is left:/,$p' "$T/eq-0.out" > "$T/eq-0.left"
new_home eq-3; dashboard_ready
rc=$(run_setup "$T/eq-3.out" --yes --offline)
printf '%s\n' "$rc" > "$T/eq-3.rc"; sed -n '/^What is left:/,$p' "$T/eq-3.out" > "$T/eq-3.left"
new_home eq-1; dashboard_ready
STUB_PLUGIN_INSTALL_RC=1; STUB_PLUGIN_INSTALL_OUT='Orca error: install failed'
rc=$(run_setup "$T/eq-1.out" --yes --offline)
printf '%s\n' "$rc" > "$T/eq-1.rc"; sed -n '/^What is left:/,$p' "$T/eq-1.out" > "$T/eq-1.left"
new_home eq-badlist; dashboard_ready
: > "$STUB_PLUGIN_LIST_FAIL"
rc=$(run_setup "$T/eq-badlist.out" --offline)
printf '%s\n' "$rc" > "$T/eq-badlist.rc"; sed -n '/^What is left:/,$p' "$T/eq-badlist.out" > "$T/eq-badlist.left"
new_home eq-installed; dashboard_ready
export STUB_PLUGIN_JSON='{"result":{"plugins":[{"pluginKey":"pstonesudol.software-factory","version":"0.4.2"}]}}'
rc=$(run_setup "$T/eq-installed.out" --offline)
printf '%s\n' "$rc" > "$T/eq-installed.rc"; sed -n '/^What is left:/,$p' "$T/eq-installed.out" > "$T/eq-installed.left"
mkdir -p "$T/eqnoorca"
for f in "$T"/noorca/*; do ln -s "$f" "$T/eqnoorca/${f##*/}"; done
cat > "$T/eqnoorca/orca" <<EOF
#!/bin/bash
marker="\${STUB_PLUGIN_SELF_REMOVE_MARKER:-/dev/null}"
if [ -e "\$marker" ]; then
  n="\$(cat "\$marker")"
  if [ "\$n" -ge 2 ]; then
    rm -f -- "\$0"
  else
    printf '%s\n' "\$((n + 1))" > "\$marker"
  fi
else
  printf '1\n' > "\$marker"
fi
exec "$T/stub/orca" "\$@"
EOF
chmod +x "$T/eqnoorca/orca"
new_home eq-noorca; dashboard_ready
export STUB_PLUGIN_SELF_REMOVE_MARKER="$T/eq-self-remove.marker"; rm -f "$STUB_PLUGIN_SELF_REMOVE_MARKER"
rc=$(run_setup_path "$T/eq-noorca.out" "$T/eqnoorca" --offline)
unset STUB_PLUGIN_SELF_REMOVE_MARKER
printf '%s\n' "$rc" > "$T/eq-noorca.rc"; sed -n '/^What is left:/,$p' "$T/eq-noorca.out" > "$T/eq-noorca.left"
ok "dashboard outcomes 0, 3, other, unreadable list, installed and missing orca leave What is left and the exit code identical" "eqok=1; for f in 0 3 1 badlist installed noorca; do cmp -s '$T/eq.base.left' '$T/eq-'\${f}'.left' && cmp -s '$T/eq.base.rc' '$T/eq-'\${f}'.rc' || eqok=0; done; [ \"\$eqok\" = 1 ]"
ok "a missing orca during the dashboard step still leaves what is left identical to a normal run" "grep -q '^7\\. Dashboard (optional): unknown$' '$T/eq-noorca.out' && grep -q 'skipped: orca is not on PATH' '$T/eq-noorca.out'"

echo "--- guards"
new_home guard; write_all_labels; write_all_bots
rc=$(run_setup "$T/help.out" --help)
ok "--help header matches the real exit codes" "[ $rc = 0 ] && grep -q 'Exit 0 = every step is done and setup/doctor.sh passes' '$T/help.out' && grep -q '2 = usage error or unreadable install' '$T/help.out' && grep -q '1 = anything is left' '$T/help.out'"
rc=$(run_setup "$T/noinstall.out" --offline --sf "$T/no-such-install")
ok "no install exits 2 and names orca-factory install as the next step" "[ $rc = 2 ] && grep -q 'orca-factory install' '$T/noinstall.out'"
rc=$(run_setup "$T/bogus.out" --bogus)
ok "--bogus exits 2 with unknown option" "[ $rc = 2 ] && grep -q 'unknown option: --bogus' '$T/bogus.out'"
rc=$(run_setup "$T/sfmiss.out" --sf)
ok "--sf with no value exits 2" "[ $rc = 2 ]"
ok "guards change no file and leave the policy identical" "policy_same && [ ! -d '$T/no-such-install' ]"

echo "--- factory-lead-bot-id"
new_home lead1; write_all_labels; write_all_bots; all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-1/SOUL.md"
rc=$(run_setup "$T/lead1.out" --yes --offline)
ok "exactly one Factory Lead fills the id when setup writes the Architect file" "[ $rc = 1 ] && grep -q 'bot:id-lead' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md'"
ok "the rendered Architect file keeps its placeholder" "grep -q '<factory-lead-bot-id>' '$SFT/bots-rendered/architect/SOUL.md'"
new_home lead0; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
make_folder folder-arch id-arch
rc=$(run_setup "$T/lead0.out" --yes --offline)
ok "zero Factory Lead bots leaves the placeholder and reports it remaining with a clear next step" "[ $rc = 1 ] && grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-arch/SOUL.md' && grep -q '<factory-lead-bot-id>' '$T/lead0.out' && grep -q 'exactly one Factory Lead bot exists in Orca' '$T/lead0.out'"
new_home lead2; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[@]}" "id-lead-2|Factory Lead"
make_folder folder-arch id-arch
rc=$(run_setup "$T/lead2.out" --yes --offline)
ok "two Factory Lead bots leaves the placeholder, reports it remaining with a clear next step and reports the duplicate" "[ $rc = 1 ] && grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-arch/SOUL.md' && grep -q '<factory-lead-bot-id>' '$T/lead2.out' && grep -q 'exactly one Factory Lead bot exists in Orca' '$T/lead2.out' && grep -q 'duplicate bot name.*Factory Lead' '$T/lead2.out'"

echo "--- leftover folder"
new_home leftover; write_all_labels; write_all_bots; all_folders id-lead
make_folder stale-lead old-removed-id
printf 'stale leftover content\n' > "$CASEHOME/.orca/bots/stale-lead/SOUL.md"
rc=$(run_setup "$T/leftover.out" --offline)
ok "a leftover folder does not keep bot instructions open and is reported" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: done' '$T/leftover.out' && grep -q 'stale-lead' '$T/leftover.out' && grep -q 'leftover' '$T/leftover.out'"
ok "a leftover folder is never written and is not counted as a duplicate bot" "grep -qx 'stale leftover content' '$CASEHOME/.orca/bots/stale-lead/SOUL.md' && ! grep -q 'duplicate bot name' '$T/leftover.out'"
ok "a leftover folder creates no backup and only allowed calls happen" "! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1 && allowed_calls"

echo "--- two folders matching one role, then another role"
new_home ambig; write_all_labels; write_all_bots
make_folder a-arch id-arch; copy_soul a-arch architect id-lead
make_folder b-dev1 id-dev; copy_soul b-dev1 developer
make_folder c-dev2 id-dev; copy_soul c-dev2 developer
make_folder d-qa id-qa; copy_soul d-qa qa-validator
rc=$(run_setup "$T/ambig.out" --yes --offline)
ok "ambiguous role keeps one entry per line and later roles still match" "[ $rc = 1 ] && grep -q '   Architect: done' '$T/ambig.out' && grep -q '   QA Validator: done' '$T/ambig.out' && grep -q 'Developer: unknown (multiple bot folders match this role' '$T/ambig.out'"
ok "ambiguous role reports both folders and step 3 unknown" "grep -q 'bot folder b-dev1: unknown' '$T/ambig.out' && grep -q 'bot folder c-dev2: unknown' '$T/ambig.out' && grep -q '^3\\. Bot instructions: unknown' '$T/ambig.out'"
ok "ambiguous role writes nothing to either folder" "cmp -s '$CASEHOME/.orca/bots/b-dev1/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md' && cmp -s '$CASEHOME/.orca/bots/c-dev2/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- symlinks are never written through"
new_home symsoul; write_all_labels; write_all_bots; all_folders id-lead
rm -f "$CASEHOME/.orca/bots/folder-3/SOUL.md"
printf 'outside target\n' > "$T/outside-soul"
ln -s "$T/outside-soul" "$CASEHOME/.orca/bots/folder-3/SOUL.md"
rm -f "$CASEHOME/.orca/bots/folder-4/SOUL.md"
ln -s "$T/no-such-target" "$CASEHOME/.orca/bots/folder-4/SOUL.md"
find "$CASEHOME" | sort > "$T/symsoul.before"
rc=$(run_setup "$T/symsoul.out" --yes --offline)
ok "live and dangling SOUL.md symlinks are reported and listed as remaining" "[ $rc = 1 ] && grep -q 'Developer: SOUL.md is a symlink at .*folder-3/SOUL.md; never written' '$T/symsoul.out' && grep -q 'QA Validator: SOUL.md is a symlink at .*folder-4/SOUL.md; never written' '$T/symsoul.out' && grep -q '^3\\. Bot instructions: not done' '$T/symsoul.out' && grep -q -- '- Developer: SOUL.md is a symlink' '$T/symsoul.out'"
ok "live SOUL.md symlink target is unchanged and dangling target is not created" "grep -qx 'outside target' '$T/outside-soul' && [ ! -e '$T/no-such-target' ] && [ -L '$CASEHOME/.orca/bots/folder-3/SOUL.md' ] && [ -L '$CASEHOME/.orca/bots/folder-4/SOUL.md' ]"
find "$CASEHOME" | sort | grep -vF "$SFT/state/setup.json" > "$T/symsoul.after.nostate"
ok "symlinked SOUL.md makes no backup and leaves the bot tree unchanged apart from the state record" "! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1 && cmp -s '$T/symsoul.after.nostate' '$T/symsoul.before' && [ \"\$(state_json '.automations | length')\" = 4 ] && policy_same && allowed_calls"

new_home symfolder; write_all_labels; write_all_bots
mkdir -p "$T/outside-bot"
printf '{"id":"id-dev","name":"x","agent":"opencode","avatar":"","members":[]}\n' > "$T/outside-bot/bot.json"
printf 'outside folder soul\n' > "$T/outside-bot/SOUL.md"
for i in 0 1 2 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" id-lead; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
ln -s "$T/outside-bot" "$CASEHOME/.orca/bots/link-dev"
rc=$(run_setup "$T/symfolder.out" --yes --offline)
ok "a symlinked bot folder is reported, not matched and listed as remaining" "[ $rc = 1 ] && grep -q 'bot folder link-dev: unknown (bot folder is a symlink; never written)' '$T/symfolder.out' && grep -q 'Developer: no bot folder matched' '$T/symfolder.out' && grep -q -- '- bot folder link-dev: unknown (bot folder is a symlink; never written)' '$T/symfolder.out'"
ok "a symlinked bot folder never writes through to its target" "grep -qx 'outside folder soul' '$T/outside-bot/SOUL.md' && [ -L '$CASEHOME/.orca/bots/link-dev' ] && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- unreadable or invalid bot.json makes step 3 unknown"
new_home badjson; write_all_labels; write_all_bots; all_folders id-lead
rm -rf "$CASEHOME/.orca/bots/folder-3"; mkdir -p "$CASEHOME/.orca/bots/folder-3"
printf '{not json\n' > "$CASEHOME/.orca/bots/folder-3/bot.json"
printf 'bad json soul\n' > "$CASEHOME/.orca/bots/folder-3/SOUL.md"
rm -rf "$CASEHOME/.orca/bots/folder-4"; mkdir -p "$CASEHOME/.orca/bots/folder-4/bot.json"
printf 'unreadable soul\n' > "$CASEHOME/.orca/bots/folder-4/SOUL.md"
find "$CASEHOME" | sort > "$T/badjson.before"
rc=$(run_setup "$T/badjson.out" --yes --offline)
find "$CASEHOME" | sort > "$T/badjson.after"
grep -vF "$SFT/state/setup.json" "$T/badjson.after" > "$T/badjson.after.nostate"
ok "invalid and unreadable bot.json make step 3 unknown and name both folders" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: unknown' '$T/badjson.out' && grep -q 'bot folder folder-3: unknown (bot.json is not valid JSON; never written)' '$T/badjson.out' && grep -q 'bot folder folder-4: unknown (no readable bot.json; never written)' '$T/badjson.out'"
ok "invalid and unreadable bot.json folders are left untouched, listed remaining and create no backup" "cmp -s '$T/badjson.before' '$T/badjson.after.nostate' && grep -qx 'bad json soul' '$CASEHOME/.orca/bots/folder-3/SOUL.md' && grep -qx 'unreadable soul' '$CASEHOME/.orca/bots/folder-4/SOUL.md' && grep -q -- '- bot folder folder-3: unknown' '$T/badjson.out' && grep -q -- '- bot folder folder-4: unknown' '$T/badjson.out' && [ \"\$(state_json '.automations | length')\" = 4 ] && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- architect placeholder fills and keeps other changes"
new_home phfill; write_all_labels; write_all_bots; all_folders
rc=$(run_setup "$T/phfill.out" --yes --offline)
ok "one lead fills the placeholder in the otherwise identical Architect SOUL.md with --yes and a backup" "[ $rc = 1 ] && grep -q 'bot:id-lead' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && [ \"\$(find '$SFT/backups' -path '*/setup-*/folder-1/SOUL.md' | wc -l | tr -d ' ')\" = 1 ] && grep -rq '<factory-lead-bot-id>' '$SFT/backups'"
ok "placeholder fill leaves the other files untouched and writes no other backup" "[ \"\$(find '$SFT/backups' -path '*/setup-*/*/SOUL.md' | wc -l | tr -d ' ')\" = 1 ] && ! ls -d '$SFT'/backups/setup-*/folder-3 >/dev/null 2>&1"
rc2=$(run_setup "$T/phfill2.out" --offline)
ok "after the placeholder is filled a rerun shows step 3 done and prompts nothing" "[ $rc2 = 1 ] && grep -q '^3\\. Bot instructions: done' '$T/phfill2.out' && ! grep -q '\\[y/N\\]' '$T/phfill2.out' && [ \"\$(find '$SFT/backups' -path '*/setup-*/*/SOUL.md' | wc -l | tr -d ' ')\" = 1 ]"

new_home phkeep; write_all_labels; write_all_bots; all_folders id-lead
{ printf 'custom architect preamble\n'; cat "$SFT/bots-rendered/architect/SOUL.md"; } > "$CASEHOME/.orca/bots/folder-1/SOUL.md"
printf 'y\nn\nn\nn\nn\n' > "$T/phkeep.ans"
rc=$(run_setup_pty "$T/phkeep.out" "$T/phkeep.ans" --offline)
ok "changed Architect file with a placeholder is offered placeholder-only replacement and keeps the rest" "[ $rc = 1 ] && grep -q 'bot:id-lead' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -qx 'custom architect preamble' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q 'replaced only <factory-lead-bot-id> in Architect' '$T/phkeep.out'"
ok "placeholder-only replacement writes a backup of the old file" "grep -rqx 'custom architect preamble' '$SFT/backups' && grep -rq '<factory-lead-bot-id>' '$SFT/backups'"

new_home phkeepyes; write_all_labels; write_all_bots; all_folders id-lead
{ printf 'custom architect preamble\n'; cat "$SFT/bots-rendered/architect/SOUL.md"; } > "$CASEHOME/.orca/bots/folder-1/SOUL.md"
cp "$CASEHOME/.orca/bots/folder-1/SOUL.md" "$T/phkeepyes.before"
rc=$(run_setup "$T/phkeepyes.out" --yes --offline)
ok "--yes never changes an Architect SOUL.md that has other content and holds the placeholder" "[ $rc = 1 ] && cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' '$T/phkeepyes.before' && grep -qx 'custom architect preamble' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q '^3\\. Bot instructions: not done' '$T/phkeepyes.out' && grep -q -- '- Architect: <factory-lead-bot-id> remains' '$T/phkeepyes.out'"
ok "--yes changed placeholder Architect file creates no backup for it" "! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1 && policy_same && allowed_calls"

echo "--- changed Architect placeholder with zero or two Factory Leads gets the normal diff and question"
new_home phnext0; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then
    { printf 'custom zero lead preamble\n'; cat "$SFT/bots-rendered/architect/SOUL.md"; } > "$CASEHOME/.orca/bots/folder-1/SOUL.md"
  else
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
  fi
done
printf 'n\ny\nn\nn\nn\nn\n' > "$T/phnext0.ans"
rc=$(run_setup_pty "$T/phnext0.out" "$T/phnext0.ans" --offline)
ok "zero Factory Lead changed Architect placeholder shows the normal diff and asks" "[ $rc = 1 ] && grep -q 'diff for Architect' '$T/phnext0.out' && grep -q 'Replace changed Architect SOUL.md' '$T/phnext0.out' && grep -q 'replaced Architect:' '$T/phnext0.out'"
ok "zero Factory Lead yes replaces with the rendered placeholder, backs up, and still lists the placeholder remaining" "cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' '$SFT/bots-rendered/architect/SOUL.md' && grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -rqx 'custom zero lead preamble' '$SFT/backups' && grep -q -- '- Architect: <factory-lead-bot-id> remains' '$T/phnext0.out'"

new_home phnext2; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[@]}" "id-lead-2|Factory Lead"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then
    { printf 'custom two lead preamble\n'; cat "$SFT/bots-rendered/architect/SOUL.md"; } > "$CASEHOME/.orca/bots/folder-1/SOUL.md"
  else
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
  fi
done
cp "$CASEHOME/.orca/bots/folder-1/SOUL.md" "$T/phnext2.before"
rc=$(run_setup "$T/phnext2.out" --yes --offline)
ok "two Factory Leads changed Architect placeholder shows the normal diff and --yes leaves it unchanged" "[ $rc = 1 ] && cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' '$T/phnext2.before' && grep -q 'diff for Architect' '$T/phnext2.out' && grep -q 'leaving changed Architect unchanged: --yes never replaces changed bot instructions' '$T/phnext2.out' && grep -q -- '- Architect: <factory-lead-bot-id> remains' '$T/phnext2.out' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- real id in Architect SOUL.md when the Factory Lead id cannot be resolved"
new_home realid; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" some-real-id; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
tree_stat "$CASEHOME" > "$T/realid.before"
rc=$(run_setup "$T/realid.out" --offline)
tree_stat "$CASEHOME" > "$T/realid.after"
ok "zero Factory Lead bots accepts an Architect file with a real id in place of the placeholder as done" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: not done' '$T/realid.out' && grep -q '   Architect: done (SOUL.md matches' '$T/realid.out' && ! grep -q 'Architect: SOUL.md differs' '$T/realid.out' && grep -q 'some-real-id' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && cmp -s '$T/realid.before' '$T/realid.after'"

new_home realchange; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" some-real-id; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
printf 'extra architect change\n' >> "$CASEHOME/.orca/bots/folder-1/SOUL.md"
printf 'n\nn\nn\nn\nn\n' > "$T/realchange.ans"
rc=$(run_setup_pty "$T/realchange.out" "$T/realchange.ans" --offline)
ok "a changed Architect file with a real id is never replaced by a placeholder" "[ $rc = 1 ] && grep -q 'some-real-id' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -qx 'extra architect change' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q 'not replacing changed Architect' '$T/realchange.out' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

new_home realchange2; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[@]}" "id-lead-2|Factory Lead"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" some-real-id; else copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"; fi
done
printf 'extra architect change\n' >> "$CASEHOME/.orca/bots/folder-1/SOUL.md"
cp "$CASEHOME/.orca/bots/folder-1/SOUL.md" "$T/realchange2.before"
rc=$(run_setup "$T/realchange2.out" --yes --offline)
ok "with two Factory Leads a changed Architect file holding a real bot id stays byte-for-byte untouched" "[ $rc = 1 ] && cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' '$T/realchange2.before' && grep -q 'not replacing changed Architect' '$T/realchange2.out' && ! grep -q 'over the existing id' '$T/realchange2.out' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

new_home realprose; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" some-real-id
    sed 's|When my owner says|When the owner says|' "$CASEHOME/.orca/bots/folder-1/SOUL.md" > "$T/arch-prose"
    cp "$T/arch-prose" "$CASEHOME/.orca/bots/folder-1/SOUL.md"
  else
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
  fi
done
cp "$CASEHOME/.orca/bots/folder-1/SOUL.md" "$T/realprose.before"
rc=$(run_setup "$T/realprose.out" --yes --offline)
ok "with no Factory Lead changed prose around a real handoff id is never replaced by a placeholder" "[ $rc = 1 ] && cmp -s '$CASEHOME/.orca/bots/folder-1/SOUL.md' '$T/realprose.before' && grep -q 'bot:some-real-id' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q 'not replacing changed Architect' '$T/realprose.out' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

new_home realprose2; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[@]}" "id-lead-2|Factory Lead"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  if [ "$i" = 1 ]; then
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}" some-real-id
    sed 's|When my owner says|When the owner says|' "$CASEHOME/.orca/bots/folder-1/SOUL.md" > "$T/arch-prose2"
    cp "$T/arch-prose2" "$CASEHOME/.orca/bots/folder-1/SOUL.md"
  else
    copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
  fi
done
rc=$(run_setup "$T/realprose2.out" --yes --offline)
ok "with two Factory Leads changed prose around a real handoff id is never replaced even after a yes" "[ $rc = 1 ] && grep -q 'bot:some-real-id' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -q 'not replacing changed Architect' '$T/realprose2.out' && ! grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

new_home realnoid; write_all_labels
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
for i in 1 2 3 4 5 6 7 8 9; do
  make_folder "folder-$i" "${BOT_SPECS[$i]%%|*}"
  copy_soul "folder-$i" "${ROLE_SLUGS[$i]}"
done
printf 'default architect instructions\n' > "$CASEHOME/.orca/bots/folder-1/SOUL.md"
printf 'n\ny\nn\nn\nn\nn\n' > "$T/realnoid.ans"
rc=$(run_setup_pty "$T/realnoid.out" "$T/realnoid.ans" --offline)
ok "with no Factory Lead a changed Architect file with no real id gets the normal diff and question, never the over-existing-id message" "[ $rc = 1 ] && grep -q 'diff for Architect' '$T/realnoid.out' && grep -q 'Replace changed Architect SOUL.md' '$T/realnoid.out' && ! grep -q 'over the existing id' '$T/realnoid.out' && ! grep -q 'not replacing changed Architect' '$T/realnoid.out' && grep -q 'replaced Architect:' '$T/realnoid.out'"
ok "the changed Architect file with no real id is replaced with the rendered file after the terminal yes and backed up" "grep -q '<factory-lead-bot-id>' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && ! grep -q 'default architect instructions' '$CASEHOME/.orca/bots/folder-1/SOUL.md' && grep -rqx 'default architect instructions' '$SFT/backups'"

echo "--- stray folder with no bot.json"
new_home stray; write_all_labels; write_all_bots; all_folders id-lead
mkdir -p "$CASEHOME/.orca/bots/stray-folder"
printf 'stray folder soul\n' > "$CASEHOME/.orca/bots/stray-folder/SOUL.md"
find "$CASEHOME/.orca/bots/stray-folder" | sort > "$T/stray.before"
rc=$(run_setup "$T/stray.out" --yes --offline)
ok "a stray folder with no bot.json does not make step 3 unknown and all ten roles match" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: done' '$T/stray.out' && ! grep -q '^3\\. Bot instructions: unknown' '$T/stray.out'"
ok "the stray folder is named in a short note and is not listed as remaining" "grep -q 'bot folder stray-folder: stray folder with no bot.json' '$T/stray.out' && ! grep -q -- '- bot folder stray-folder' '$T/stray.out'"
ok "the stray folder is never written and creates no backup" "grep -qx 'stray folder soul' '$CASEHOME/.orca/bots/stray-folder/SOUL.md' && find '$CASEHOME/.orca/bots/stray-folder' | sort | cmp -s - '$T/stray.before' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- bot folder that cannot be searched is unknown"
if [ "$(id -u)" != 0 ]; then
  new_home unsearchable; write_all_labels; write_all_bots; all_folders id-lead
  chmod 000 "$CASEHOME/.orca/bots/folder-3"
  rc=$(run_setup "$T/unsearchable.out" --yes --offline)
  ok "a bot folder that cannot be searched makes step 3 unknown and is named" "[ $rc = 1 ] && grep -q '^3\\. Bot instructions: unknown' '$T/unsearchable.out' && grep -q 'bot folder folder-3: unknown (bot folder cannot be read or searched; never written)' '$T/unsearchable.out' && ! grep -q 'stray folder with no bot.json' '$T/unsearchable.out' && grep -q -- '- bot folder folder-3: unknown' '$T/unsearchable.out'"
  chmod 755 "$CASEHOME/.orca/bots/folder-3"
  ok "an unsearchable bot folder is never written and creates no backup" "cmp -s '$CASEHOME/.orca/bots/folder-3/SOUL.md' '$SFT/bots-rendered/developer/SOUL.md' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"
fi

echo "--- diff cut at 40 lines"
new_home longdiff; write_all_labels; write_all_bots; all_folders id-lead
i=1; while [ $i -le 60 ]; do printf 'old custom line %s\n' "$i"; i=$((i + 1)); done > "$CASEHOME/.orca/bots/folder-3/SOUL.md"
printf 'n\nn\nn\nn\nn\n' > "$T/long.ans"
rc=$(run_setup_pty "$T/long.out" "$T/long.ans" --offline)
sed "s|<factory-lead-bot-id>|id-lead|g" "$SFT/bots-rendered/developer/SOUL.md" > "$T/dev.rendered"
total=$(diff -u "$CASEHOME/.orca/bots/folder-3/SOUL.md" "$T/dev.rendered" | wc -l | tr -d ' ')
hidden=$((total - 40))
ok "a long diff says how many lines are not shown and gives the command to see it all" "[ $rc = 1 ] && grep -qF \"(${hidden} more diff lines not shown; see all of it with: diff -u\" '$T/long.out' && grep -qF \"sed 's|<factory-lead-bot-id>|id-lead|g'\" '$T/long.out'"
ok "the long diff notice and command come before the replace question" "n1=\$(grep -n 'more diff lines not shown' '$T/long.out' | cut -d: -f1); n2=\$(grep -n 'Replace changed Developer' '$T/long.out' | cut -d: -f1); [ -n \"\$n1\" ] && [ -n \"\$n2\" ] && [ \"\$n1\" -lt \"\$n2\" ]"
ok "answering no to a long diff keeps the changed file and makes no backup" "grep -qx 'old custom line 1' '$CASEHOME/.orca/bots/folder-3/SOUL.md' && ! ls -d '$SFT'/backups/setup-* >/dev/null 2>&1"

echo "--- models step (step 4)"
new_home modelunfilled; dashboard_ready
rc=$(run_setup "$T/modelunfilled.out" --yes --offline)
ok "models with an unfilled policy shows not done, names models.<key> and asks for intake-policy.json" '[ "$rc" = 1 ] && grep -q "^4\. Models: not done" "$T/modelunfilled.out" && grep -q "fill models.factory-lead in intake-policy.json" "$T/modelunfilled.out" && grep -q "Developer: not done (models.developer is not filled in intake-policy.json)" "$T/modelunfilled.out"'
ok "models with an unfilled policy sets nothing even with --yes" 'no_bot_set_calls && [ "$(state_json ".models // \"none\"")" = none ] && policy_same && allowed_calls'

new_home modelsok; dashboard_ready; set_policy_models
rc=$(run_setup "$T/modelsok.out" --yes --offline)
ok "models --yes sets all nine non-Installer bots with exact arguments in role order" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 9 ] && [ "$(grep "^orca bot set " "$STUB_LOG" | sed -n 1p)" = "orca bot set --bot Factory Lead --agent opencode --model opencode-go/deepseek-v4.1-flash" ] && [ "$(grep "^orca bot set " "$STUB_LOG" | sed -n 4p)" = "orca bot set --bot Developer --agent opencode --model opencode-go/deepseek-v4.1-flash" ] && [ "$(grep "^orca bot set " "$STUB_LOG" | sed -n 9p)" = "orca bot set --bot Complex Escalation --agent opencode --model opencode-go/deepseek-v4.1-flash" ] && ! grep -q "^orca bot set --bot Installer " "$STUB_LOG"'
ok "models --yes lists the Installer as a manual choice and ends step 4 done" 'grep -q "Installer: manual choice: the Installer has no models entry in the policy; set its agent and model by hand, see docs/guide/bot-setup.md" "$T/modelsok.out" && grep -q "   models are now done" "$T/modelsok.out" && grep -q "   next: none" "$T/modelsok.out"'
ok "models --yes records nine entries with bot id, agent, model and UTC time in state/setup.json" '[ "$(state_json ".models | length")" = 9 ] && [ "$(state_json ".models[\"developer\"].botId")" = id-dev ] && [ "$(state_json ".models[\"developer\"].agent")" = opencode ] && [ "$(state_json ".models[\"developer\"].model")" = opencode-go/deepseek-v4.1-flash ] && printf "%s" "$(state_json ".models[\"developer\"].at")" | grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$" && [ "$(state_json ".version")" = 1 ]'
ok "models state file gets the new-file mode, leaves no temp file and keeps the policy byte-identical" '[ "$(file_mode "$SFT/state/setup.json")" = "$expected_new_mode" ] && ! find "$SFT/state" -name ".setup.json.*" | grep -q . && policy_same && allowed_calls'

new_home modelclaude; dashboard_ready; set_policy_models code-reviewer
rc=$(run_setup "$T/modelclaude.out" --yes --offline)
ok "a claude/<model> entry uses --agent claude with the prefix stripped only for that bot" 'grep -qx "orca bot set --bot Code Reviewer --agent claude --model claude-sonnet-5-6" "$STUB_LOG" && grep -qx "orca bot set --bot Developer --agent opencode --model opencode-go/deepseek-v4.1-flash" "$STUB_LOG" && [ "$(grep -c -- "--agent claude" "$STUB_LOG")" = 1 ]'
ok "the claude model record keeps the claude agent and the stripped model id" '[ "$(state_json ".models[\"code-reviewer\"].agent")" = claude ] && [ "$(state_json ".models[\"code-reviewer\"].model")" = claude-sonnet-5-6 ] && policy_same && allowed_calls'

new_home modelrerun; dashboard_ready; set_policy_models
run_setup "$T/modelrerun1.out" --yes --offline >/dev/null
cp "$SFT/state/setup.json" "$T/modelrerun.state"
: > "$STUB_LOG"
rc=$(run_setup "$T/modelrerun2.out" --offline)
ok "models rerun with the same bot id prints step 4 done, calls no bot set and leaves state byte-identical" 'grep -q "^4\. Models: done" "$T/modelrerun2.out" && [ "$(state_json ".models[\"developer\"].botId")" = id-dev ] && no_bot_set_calls && cmp -s "$T/modelrerun.state" "$SFT/state/setup.json" && policy_same && allowed_calls'

new_home modelchange; dashboard_ready; set_policy_models
run_setup "$T/modelchange1.out" --yes --offline >/dev/null
: > "$STUB_LOG"
jq '.models.developer = ["opencode-go/other-model"]' "$SFT/intake-policy.json" > "$T/modelchange.policy" && mv "$T/modelchange.policy" "$SFT/intake-policy.json"
cp "$SFT/intake-policy.json" "$T/policy.before"
rc=$(run_setup "$T/modelchange2.out" --offline)
ok "models after a policy change show step 4 not done with the stale record" '[ "$rc" = 1 ] && grep -q "^4\. Models: not done" "$T/modelchange2.out" && grep -q "Developer: not done (record has agent opencode, model opencode-go/deepseek-v4.1-flash; policy asks for agent opencode, model opencode-go/other-model)" "$T/modelchange2.out" && no_bot_set_calls'
rc=$(run_setup "$T/modelchange3.out" --yes --offline)
ok "models after a policy change with --yes set only the changed bot and end done" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 1 ] && grep -qx "orca bot set --bot Developer --agent opencode --model opencode-go/other-model" "$STUB_LOG" && grep -q "   models are now done" "$T/modelchange3.out" && [ "$(state_json ".models[\"developer\"].model")" = opencode-go/other-model ] && [ "$(state_json ".models[\"architect\"].model")" = opencode-go/deepseek-v4.1-flash ] && policy_same && allowed_calls'

new_home modelfail; dashboard_ready; set_policy_models
export STUB_BOT_SET_FAIL_BOT='Developer' STUB_BOT_SET_RC=1 STUB_BOT_SET_OUT='orca: model not found'
rc=$(run_setup "$T/modelfail.out" --yes --offline)
unset STUB_BOT_SET_FAIL_BOT STUB_BOT_SET_RC STUB_BOT_SET_OUT
ok "a failing bot set prints its output and exit code, records nothing for it and still sets the others" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 9 ] && grep -qxF "orca: model not found" "$T/modelfail.out" && grep -q "orca bot set failed for Developer: exited 1; setup continues" "$T/modelfail.out" && [ "$(state_json ".models | length")" = 8 ] && [ "$(state_json ".models[\"developer\"] // \"missing\"")" = missing ] && [ "$(state_json ".models[\"architect\"].model")" = opencode-go/deepseek-v4.1-flash ]'
ok "after a failing bot set step 4 stays not done and lists it what is left" 'grep -q "   models are now not done" "$T/modelfail.out" && grep -q -- "- 4\. Models: not done; next: fix the orca bot set failure" "$T/modelfail.out" && policy_same && allowed_calls'

new_home modelmissing; dashboard_ready; set_policy_models
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
rc=$(run_setup "$T/modelmissing.out" --yes --offline)
ok "a bot missing from orca bot list is unknown, never set and points at step 2" 'grep -q "^4\. Models: unknown" "$T/modelmissing.out" && grep -q "Developer: unknown (bot is missing or duplicated in orca bot list; fix step 2 first)" "$T/modelmissing.out" && ! grep -q "^orca bot set --bot Developer " "$STUB_LOG" && grep -q "   next: fix step 2 (Bots) so exactly one bot exists for each role, then run setup again" "$T/modelmissing.out" && [ "$(state_json ".models[\"developer\"] // \"missing\"")" = missing ] && policy_same && allowed_calls'

new_home modelnewid; dashboard_ready; set_policy_models
run_setup "$T/modelnewid1.out" --yes --offline >/dev/null
: > "$STUB_LOG"
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[0]}" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "id-dev-new|Developer" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
rc=$(run_setup "$T/modelnewid2.out" --offline)
ok "a model record for another bot id shows unknown and sets nothing without --yes" '[ "$rc" = 1 ] && grep -q "^4\. Models: unknown" "$T/modelnewid2.out" && grep -q "Developer: unknown (record is for bot id id-dev; orca bot list has bot id id-dev-new" "$T/modelnewid2.out" && no_bot_set_calls && [ "$(state_json ".models[\"developer\"].botId")" = id-dev ]'
rc=$(run_setup "$T/modelnewid3.out" --yes --offline)
ok "a changed bot id with --yes sets that bot again and records the new id" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 1 ] && grep -qx "orca bot set --bot Developer --agent opencode --model opencode-go/deepseek-v4.1-flash" "$STUB_LOG" && grep -q "   models are now done" "$T/modelnewid3.out" && [ "$(state_json ".models[\"developer\"].botId")" = id-dev-new ] && [ "$(state_json ".models[\"architect\"].botId")" = id-arch ] && policy_same && allowed_calls'

new_home modelnoid; dashboard_ready; set_policy_models
run_setup "$T/modelnoid1.out" --yes --offline >/dev/null
jq 'del(.models.developer.botId)' "$SFT/state/setup.json" > "$T/modelnoid.state" && mv "$T/modelnoid.state" "$SFT/state/setup.json"
: > "$STUB_LOG"
rc=$(run_setup "$T/modelnoid2.out" --offline)
ok "a model record without a bot id shows unknown and sets nothing without --yes" '[ "$rc" = 1 ] && grep -q "^4\. Models: unknown" "$T/modelnoid2.out" && grep -q "Developer: unknown (no record with a bot id in state/setup.json" "$T/modelnoid2.out" && no_bot_set_calls && [ "$(state_json ".models[\"developer\"].botId // \"missing\"")" = missing ]'
rc=$(run_setup "$T/modelnoid3.out" --yes --offline)
ok "a record without a bot id with --yes sets that bot again and records the id" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 1 ] && grep -qx "orca bot set --bot Developer --agent opencode --model opencode-go/deepseek-v4.1-flash" "$STUB_LOG" && grep -q "   models are now done" "$T/modelnoid3.out" && [ "$(state_json ".models[\"developer\"].botId")" = id-dev ] && policy_same && allowed_calls'

echo "--- automations step (step 5)"
new_home autosall; ready_no_models
rc=$(run_setup "$T/autosall.out" --yes --offline)
grep '^orca automations create ' "$STUB_LOG" > "$T/autosall.log" || true
ok "automations --yes creates exactly the four general sweeps and never the approval sweep" '[ "$(grep -c . "$T/autosall.log")" = 4 ] && grep -qF -- "--name Factory intake sweep --trigger */10 * * * * --bot Factory Lead --agent opencode --runs-in new --results-to chat --precheck " "$T/autosall.log" && grep -qF -- "/precheck-intake.sh --prompt " "$T/autosall.log" && grep -qF -- "--name Factory health sweep --trigger */30 * * * * --bot Factory Lead --agent opencode --runs-in new --results-to chat --precheck " "$T/autosall.log" && grep -qF -- "/precheck-health.sh --prompt " "$T/autosall.log" && grep -qF -- "--name Factory idea sweep --trigger */30 * * * * --bot Factory Lead --agent opencode --runs-in new --results-to chat --precheck " "$T/autosall.log" && grep -qF -- "/precheck-ideas.sh --prompt " "$T/autosall.log" && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG"'
ok "the score summary sweep has its weekly trigger and no precheck, and prompts come from the prompt files" 'grep -qF -- "--name Factory score summary --trigger 0 9 * * 1 --bot Factory Lead --agent opencode --runs-in new --results-to chat --prompt " "$T/autosall.log" && ! grep -F -- "--name Factory score summary" "$T/autosall.log" | grep -q -- "--precheck" && grep -qF -- "--prompt $(cat "$SFT/prompts/intake-sweep.txt")" "$T/autosall.log" && grep -qF -- "--prompt $(cat "$SFT/prompts/score-summary-sweep.txt")" "$T/autosall.log"'
ok "automations --yes records four entries, says --yes never creates the approval sweep, lists event automations as manual and leaves step 5 not done with the terminal question next" '[ "$(state_json ".automations | length")" = 4 ] && [ "$(state_json ".automations[\"Factory intake sweep\"].at | length")" -gt 0 ] && grep -q "not creating the Factory approval sweep: --yes never creates it; it runs every minute and carries out merges the owner has approved" "$T/autosall.out" && grep -q "manual: the four event automations" "$T/autosall.out" && grep -q "automations/README.md" "$T/autosall.out" && grep -q "Orca UI" "$T/autosall.out" && grep -q "   automations are now not done" "$T/autosall.out" && grep -q "next: run setup again without --yes at a terminal and answer the question to create the Factory approval sweep" "$T/autosall.out" && policy_same && allowed_calls'

new_home autospart; ready_no_models
write_automations "Factory intake sweep" "Factory health sweep"
rc=$(run_setup "$T/autospart.out" --yes --offline)
ok "automations partly present with --yes creates only the two missing general sweeps and never the approval sweep or an existing name" '[ "$(grep -c "^orca automations create " "$STUB_LOG")" = 2 ] && grep -q "^orca automations create --name Factory idea sweep " "$STUB_LOG" && grep -q "^orca automations create --name Factory score summary " "$STUB_LOG" && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG" && ! grep -q "^orca automations create --name Factory intake sweep " "$STUB_LOG" && ! grep -q "^orca automations create --name Factory health sweep " "$STUB_LOG"'
ok "partly present automations with --yes record only the two created ones and stay not done while approval is missing" 'grep -q "^5\. Automations: not done" "$T/autospart.out" && [ "$(state_json ".automations | length")" = 2 ] && [ "$(state_json ".automations[\"Factory idea sweep\"].at | length")" -gt 0 ] && policy_same && allowed_calls'

new_home autosapprove4; ready_no_models
printf 'y\nn\nn\n' > "$T/autosapprove4.ans"
rc=$(run_setup_pty "$T/autosapprove4.out" "$T/autosapprove4.ans" --offline)
ok "a terminal run with yes to the general sweeps and no to the approval sweep creates four and never the approval sweep" '[ "$(grep -c "^orca automations create " "$STUB_LOG")" = 4 ] && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG" && grep -q "Create the 4 missing scheduled sweep(s) with orca automations create?" "$T/autosapprove4.out" && grep -q "Create the Factory approval sweep? It runs every minute and carries out merges the owner has approved." "$T/autosapprove4.out" && grep -q "^5\. Automations: not done" "$T/autosapprove4.out" && grep -q "next: run setup at a terminal and answer the question to create the Factory approval sweep" "$T/autosapprove4.out" && [ "$(state_json ".automations | length")" = 4 ] && policy_same && allowed_calls'

new_home autosapprove5; ready_no_models
printf 'y\ny\nn\n' > "$T/autosapprove5.ans"
rc=$(run_setup_pty "$T/autosapprove5.out" "$T/autosapprove5.ans" --offline)
grep '^orca automations create ' "$STUB_LOG" > "$T/autosapprove5.log" || true
ok "a terminal run with yes to both questions creates all five including the approval sweep with its exact arguments" '[ "$(grep -c . "$T/autosapprove5.log")" = 5 ] && grep -qF -- "--name Factory approval sweep --trigger * * * * * --bot Factory Lead --agent opencode --runs-in new --results-to chat --precheck " "$T/autosapprove5.log" && grep -qF -- "/precheck-approvals.sh --prompt " "$T/autosapprove5.log" && grep -qF -- "--prompt $(cat "$SFT/prompts/approval-sweep.txt")" "$T/autosapprove5.log"'
ok "yes to both ends step 5 done and records five entries" '[ "$rc" = 1 ] && grep -q "   automations are now done" "$T/autosapprove5.out" && [ "$(state_json ".automations | length")" = 5 ] && [ "$(state_json ".automations[\"Factory approval sweep\"].at | length")" -gt 0 ] && policy_same && allowed_calls'

new_home autosapprovalexists; ready_no_models
write_automations "Factory approval sweep"
rc=$(run_setup "$T/autosapprovalexists.out" --yes --offline)
ok "an existing approval sweep counts as present and is never created again while --yes creates only the four general sweeps" '[ "$(grep -c "^orca automations create " "$STUB_LOG")" = 4 ] && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG" && grep -q "   automations are now done" "$T/autosapprovalexists.out" && [ "$(state_json ".automations | length")" = 4 ] && policy_same && allowed_calls'

new_home autosnotty; ready_no_models
cp "$SFT/state/setup.json" "$T/autosnotty.state"
rc=$(run_setup "$T/autosnotty.out" --offline)
ok "no terminal and no --yes creates no scheduled sweep and prints that the approval sweep needs its own terminal answer" '[ "$rc" = 1 ] && no_automations_create_calls && grep -q "not creating scheduled sweeps without a terminal or --yes" "$T/autosnotty.out" && grep -q "not creating the Factory approval sweep without a terminal: it runs every minute and carries out merges the owner has approved" "$T/autosnotty.out" && grep -q "^5\. Automations: not done" "$T/autosnotty.out" && grep -q "next: run setup at a terminal and answer the question to create the Factory approval sweep" "$T/autosnotty.out" && no_write_calls && cmp -s "$T/autosnotty.state" "$SFT/state/setup.json" && policy_same && allowed_calls'

new_home autosapprovenoyes; steps123_done; set_policy_models
write_automations "Factory intake sweep" "Factory health sweep" "Factory idea sweep" "Factory score summary"
rc=$(run_setup "$T/autosapprovenoyes.out" --yes --offline)
ok "with only the approval sweep missing, --yes says to run setup again without --yes and creates nothing" '[ "$rc" = 1 ] && grep -q "not creating the Factory approval sweep: --yes never creates it; it runs every minute and carries out merges the owner has approved, so run setup again without --yes at a terminal and answer its own question" "$T/autosapprovenoyes.out" && grep -q "   next: run setup again without --yes at a terminal and answer the question to create the Factory approval sweep" "$T/autosapprovenoyes.out" && ! grep -q "next: run setup at a terminal and answer the question to create the Factory approval sweep" "$T/autosapprovenoyes.out" && ! grep -q "approved, so run setup at a terminal" "$T/autosapprovenoyes.out" && no_automations_create_calls && allowed_calls && policy_same'

new_home autosrerun; ready_no_models; write_all_automations
cp "$SFT/state/setup.json" "$T/autosrerun.state"
rc=$(run_setup "$T/autosrerun.out" --yes --offline)
ok "automations rerun with all five present creates none, ends done and writes no state" 'no_automations_create_calls && grep -q "^5\. Automations: done" "$T/autosrerun.out" && cmp -s "$T/autosrerun.state" "$SFT/state/setup.json" && policy_same && allowed_calls'

new_home autosbad; ready_no_models; : > "$STUB_AUTOMATIONS_FAIL"
rc=$(run_setup "$T/autosbad.out" --yes --offline)
ok "an unreadable automations list shows step 5 unknown, names the reason and creates nothing" 'grep -q "^5\. Automations: unknown" "$T/autosbad.out" && grep -q "could not read automations from orca automations list --json" "$T/autosbad.out" && no_automations_create_calls && [ "$(state_json ".automations // {} | length")" = 0 ] && policy_same && allowed_calls'

new_home autosnolead; ready_no_models
make_bots_json "$STUB_BOT_JSON" "${BOT_SPECS[1]}" "${BOT_SPECS[2]}" "${BOT_SPECS[3]}" "${BOT_SPECS[4]}" "${BOT_SPECS[5]}" "${BOT_SPECS[6]}" "${BOT_SPECS[7]}" "${BOT_SPECS[8]}" "${BOT_SPECS[9]}"
rc=$(run_setup "$T/autosnolead.out" --yes --offline)
ok "automations with no Factory Lead creates nothing, prints the reason and points at step 2" 'no_automations_create_calls && grep -q "not creating scheduled sweeps: exactly one Factory Lead bot is required; fix step 2 (Bots) first" "$T/autosnolead.out" && grep -q "^5\. Automations: not done" "$T/autosnolead.out" && grep -q "next: fix step 2 (Bots) so exactly one Factory Lead bot exists, then run setup again" "$T/autosnolead.out" && [ "$(state_json ".automations // {} | length")" = 0 ] && policy_same && allowed_calls'

new_home autosbotlistfail; steps123_done; set_policy_models
: > "$STUB_BOT_FAIL"
rc=$(run_setup "$T/autosbotlistfail.out" --yes --offline)
ok "an unreadable bot list leaves the Factory Lead count unknown and creates nothing" '[ "$rc" = 1 ] && grep -q "not creating scheduled sweeps: the bot list could not be read, so the number of Factory Lead bots is unknown; fix step 2 (Bots) first" "$T/autosbotlistfail.out" && ! grep -q "exactly one Factory Lead bot is required" "$T/autosbotlistfail.out" && grep -q "   automations are now unknown" "$T/autosbotlistfail.out" && grep -q "   next: check the Orca CLI and bot list so setup can confirm one Factory Lead bot, then run setup again" "$T/autosbotlistfail.out" && no_automations_create_calls && allowed_calls && policy_same'

new_home autosprompt; ready_no_models
rm -f "$SFT/prompts/idea-sweep.txt"
rc=$(run_setup "$T/autosprompt.out" --yes --offline)
ok "automations with a missing prompt file skips only that sweep and creates the other three general sweeps" '[ "$(grep -c "^orca automations create " "$STUB_LOG")" = 3 ] && ! grep -q "^orca automations create --name Factory idea sweep " "$STUB_LOG" && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG" && grep -q "skipped Factory idea sweep: prompt file is missing or unreadable: .*/prompts/idea-sweep.txt" "$T/autosprompt.out" && grep -q "^5\. Automations: not done" "$T/autosprompt.out" && [ "$(state_json ".automations | length")" = 3 ] && policy_same && allowed_calls'

new_home autospre; ready_no_models
rm -f "$SFT/precheck-health.sh"
rc=$(run_setup "$T/autospre.out" --yes --offline)
ok "automations with a missing precheck file skips only that sweep and creates the other three general sweeps" '[ "$(grep -c "^orca automations create " "$STUB_LOG")" = 3 ] && ! grep -q "^orca automations create --name Factory health sweep " "$STUB_LOG" && ! grep -q "^orca automations create --name Factory approval sweep " "$STUB_LOG" && grep -q "skipped Factory health sweep: precheck file is missing: .*/precheck-health.sh" "$T/autospre.out" && grep -q "^5\. Automations: not done" "$T/autospre.out" && policy_same && allowed_calls'

echo "--- first dry run step (step 6)"
new_home drypass; steps123_done; write_all_automations
set_dryrun_codes 0 0 1
set_dryrun_out watchdog 'watchdog says: no stuck claims'
set_dryrun_out recover 'recover says: nothing to restart'
set_dryrun_out precheck 'precheck says: nothing to do'
rc=$(run_setup "$T/drypass.out" --yes --offline)
ok "first dry run --yes runs all three commands in order from the install folder with unchanged output" '[ "$(wc -l < "$DRYRUN_FIX/called" | tr -d " ")" = 3 ] && sed -n 1p "$DRYRUN_FIX/called" | grep -q "^watchdog --dry pwd=.*/software-factory$" && sed -n 2p "$DRYRUN_FIX/called" | grep -q "^recover --dry pwd=.*/software-factory$" && sed -n 3p "$DRYRUN_FIX/called" | grep -q "^precheck  pwd=.*/software-factory$" && grep -qxF "watchdog says: no stuck claims" "$T/drypass.out" && grep -qxF "recover says: nothing to restart" "$T/drypass.out" && grep -qxF "precheck says: nothing to do" "$T/drypass.out"'
ok "a passing first dry run prints pass lines with exit codes and ends step 6 done" 'grep -q "bin/watchdog.sh --dry: exit 0, pass" "$T/drypass.out" && grep -q "bin/recover.sh --dry: exit 0, pass" "$T/drypass.out" && grep -q "precheck-intake.sh: exit 1, pass" "$T/drypass.out" && grep -q "first dry run: pass" "$T/drypass.out" && grep -q "   the first dry run is now done" "$T/drypass.out"'
ok "a passing first dry run records result pass and the three exit codes in state/setup.json" '[ "$(state_json ".dryRun.result")" = pass ] && [ "$(state_json ".dryRun.watchdog")" = 0 ] && [ "$(state_json ".dryRun.recover")" = 0 ] && [ "$(state_json ".dryRun.precheckIntake")" = 1 ] && printf "%s" "$(state_json ".dryRun.at")" | grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$" && policy_same && allowed_calls'

new_home dryfail; steps123_done; write_all_automations
set_dryrun_codes 0 0 2
set_dryrun_out precheck 'PRECHECK ERROR (precheck-intake.sh): broken policy'
rc=$(run_setup "$T/dryfail.out" --yes --offline)
ok "a failing first dry run with precheck exit 2 prints its output, marks a fail and still runs all three" '[ "$(wc -l < "$DRYRUN_FIX/called" | tr -d " ")" = 3 ] && grep -qxF "PRECHECK ERROR (precheck-intake.sh): broken policy" "$T/dryfail.out" && grep -q "bin/watchdog.sh --dry: exit 0, pass" "$T/dryfail.out" && grep -q "bin/recover.sh --dry: exit 0, pass" "$T/dryfail.out" && grep -q "precheck-intake.sh: exit 2, fail" "$T/dryfail.out" && grep -q "first dry run: fail; next: fix the reported error, then run setup again" "$T/dryfail.out" && grep -q "^6\. First dry run: not done" "$T/dryfail.out"'
ok "a failed first dry run records nothing and creates no state file" 'no_state_file && policy_same && allowed_calls'

new_home dryother; steps123_done; write_all_automations
cp -R "$SFT" "$T/other-sf"
( cd "$T" && env HOME="$CASEHOME" "$D/setup/setup.sh" --sf "$T/other-sf" --yes --offline ) </dev/null > "$T/dryother.out" 2>&1; rc=$?
ok "first dry run with --sf pointing elsewhere is unknown, names the reason and runs none of the scripts" '[ "$rc" = 1 ] && grep -q "^6\. First dry run: unknown" "$T/dryother.out" && grep -q "skipped: --sf is .*not \$HOME/.orca/software-factory" "$T/dryother.out" && [ ! -s "$DRYRUN_FIX/called" ] && [ ! -e "$T/other-sf/state/setup.json" ] && policy_same && allowed_calls'

echo "--- scratch --sf guard for models and automations"
new_home scratchyes; steps123_done; set_policy_models
cp -R "$SFT" "$T/scratch-yes-sf"
rc=$(run_setup_sf "$T/scratchyes.out" "$T/scratch-yes-sf" --yes --offline)
ok "scratch --sf with --yes sets no real bot, creates no real sweep and runs no dry-run script" '[ "$rc" = 1 ] && no_write_calls && no_state_file && [ ! -e "$T/scratch-yes-sf/state/setup.json" ] && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls'
ok "scratch --sf with --yes shows steps 4 and 5 unknown and says why in plain words" 'grep -q "^4\. Models: unknown" "$T/scratchyes.out" && grep -q "^5\. Automations: unknown" "$T/scratchyes.out" && grep -qF "skipped: --sf is $T/scratch-yes-sf, not \$HOME/.orca/software-factory, so setup would change the real bots in Orca; nothing was set" "$T/scratchyes.out" && grep -qF "skipped: --sf is $T/scratch-yes-sf, not \$HOME/.orca/software-factory, so setup would create live sweeps in Orca; nothing was created" "$T/scratchyes.out"'

new_home scratchdry; steps123_done; set_policy_models
cp -R "$SFT" "$T/scratch-dry-sf"
rc=$(run_setup_sf "$T/scratchdry.out" "$T/scratch-dry-sf" --dry-run --offline)
ok "scratch --sf dry run makes no write call and prints no would-run model or sweep lines" '[ "$rc" = 1 ] && no_write_calls && [ ! -e "$T/scratch-dry-sf/state/setup.json" ] && ! grep -q "dry run: would run orca bot set" "$T/scratchdry.out" && ! grep -q "dry run: would run orca automations create" "$T/scratchdry.out" && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls'
ok "scratch --sf dry run shows steps 4 and 5 unknown with the reason" 'grep -q "^4\. Models: unknown" "$T/scratchdry.out" && grep -q "^5\. Automations: unknown" "$T/scratchdry.out" && grep -qF "skipped: --sf is $T/scratch-dry-sf, not \$HOME/.orca/software-factory" "$T/scratchdry.out"'

new_home scratchpty; steps123_done; set_policy_models
cp -R "$SFT" "$T/scratch-pty-sf"
printf 'y\ny\ny\ny\n' > "$T/scratchpty.ans"
rc=$(run_setup_pty_sf "$T/scratchpty.out" "$T/scratchpty.ans" "$T/scratch-pty-sf" --offline)
ok "scratch --sf on a terminal never asks the models or automations questions and makes no write call" '[ "$rc" = 1 ] && ! grep -q "Set the agent and model" "$T/scratchpty.out" && ! grep -q "Create the .* scheduled sweep" "$T/scratchpty.out" && no_write_calls && no_state_file && [ ! -e "$T/scratch-pty-sf/state/setup.json" ] && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls'
ok "scratch --sf on a terminal shows steps 4 and 5 unknown with the reason" 'grep -q "^4\. Models: unknown" "$T/scratchpty.out" && grep -q "^5\. Automations: unknown" "$T/scratchpty.out" && grep -qF "skipped: --sf is $T/scratch-pty-sf, not \$HOME/.orca/software-factory" "$T/scratchpty.out"'

new_home drymissing; steps123_done; write_all_automations
chmod -x "$SFT/bin/recover.sh"
rc=$(run_setup "$T/drymissing.out" --yes --offline)
ok "a non-executable dry-run script is reported as a fail with its path and the step stays not done" 'grep -q "bin/recover.sh --dry: fail (not executable: .*/bin/recover.sh)" "$T/drymissing.out" && grep -q "^6\. First dry run: not done" "$T/drymissing.out"'
ok "a missing dry-run script fail is not recorded as a pass" '[ "$(state_json ".dryRun // \"missing\"")" = missing ] && policy_same && allowed_calls'

echo "--- terminal prompts for the three new steps"
new_home ptyno; steps123_done; set_policy_models
printf 'n\nn\nn\nn\nn\n' > "$T/ptyno.ans"
tree_stat "$CASEHOME" > "$T/ptyno.before"
rc=$(run_setup_pty "$T/ptyno.out" "$T/ptyno.ans" --offline)
tree_stat "$CASEHOME" > "$T/ptyno.after"
ok "answering n to models, automations, approval, and first dry run asks each and writes nothing" '[ "$rc" = 1 ] && grep -q "Set the agent and model of 9 bot(s) from the policy with orca bot set?" "$T/ptyno.out" && grep -q "Create the 4 missing scheduled sweep(s) with orca automations create?" "$T/ptyno.out" && grep -q "Create the Factory approval sweep? It runs every minute and carries out merges the owner has approved." "$T/ptyno.out" && grep -q "Run the first dry run now (bin/watchdog.sh --dry, bin/recover.sh --dry, precheck-intake.sh)?" "$T/ptyno.out" && no_write_calls && no_state_file && [ ! -s "$DRYRUN_FIX/called" ] && cmp -s "$T/ptyno.before" "$T/ptyno.after" && policy_same && allowed_calls'

new_home ptyyes; steps123_done; set_policy_models
printf 'y\ny\ny\ny\nn\n' > "$T/ptyyes.ans"
rc=$(run_setup_pty "$T/ptyyes.out" "$T/ptyyes.ans" --offline)
ok "answering y to models, both automation questions and first dry run does all of it and records state" '[ "$(grep -c "^orca bot set " "$STUB_LOG")" = 9 ] && [ "$(grep -c "^orca automations create " "$STUB_LOG")" = 5 ] && [ "$(wc -l < "$DRYRUN_FIX/called" | tr -d " ")" = 3 ] && grep -q "   models are now done" "$T/ptyyes.out" && grep -q "   automations are now done" "$T/ptyyes.out" && grep -q "   the first dry run is now done" "$T/ptyyes.out" && [ "$(state_json ".models | length")" = 9 ] && [ "$(state_json ".automations | length")" = 5 ] && [ "$(state_json ".dryRun.result")" = pass ] && policy_same && allowed_calls'

new_home headingorder; steps123_done; set_policy_models
write_automations "Factory approval sweep"
rc=$(run_setup "$T/headingorder.out" --yes --offline)
ok "steps 4 to 6 print their numbered heading before their detail lines and each step has one numbered line" 'n4=$(grep -n "^4\. Models: " "$T/headingorder.out" | cut -d: -f1); d4=$(grep -n "^   Developer:" "$T/headingorder.out" | awk -F: -v h="$n4" "\$1 > h { print \$1; exit }"); n5=$(grep -n "^5\. Automations: " "$T/headingorder.out" | cut -d: -f1); d5=$(grep -n "^   Factory intake sweep:" "$T/headingorder.out" | awk -F: -v h="$n5" "\$1 > h { print \$1; exit }"); n6=$(grep -n "^6\. First dry run: " "$T/headingorder.out" | cut -d: -f1); d6=$(grep -n "^   bin/watchdog.sh --dry:" "$T/headingorder.out" | awk -F: -v h="$n6" "\$1 > h { print \$1; exit }"); [ -n "$n4" ] && [ -n "$d4" ] && [ "$n4" -lt "$d4" ] && [ -n "$n5" ] && [ -n "$d5" ] && [ "$n5" -lt "$d5" ] && [ -n "$n6" ] && [ -n "$d6" ] && [ "$n6" -lt "$d6" ] && [ "$(grep -cE "^[1-7]\. " "$T/headingorder.out")" = 7 ]'

echo "--- no terminal and no --yes for the three new steps"
new_home nottynew; steps123_done; set_policy_models
rc=$(run_setup "$T/nottynew.out" --offline)
ok "no terminal and no --yes prints one skip line for each new step and changes nothing" '[ "$rc" = 1 ] && grep -q "not setting bot models without a terminal or --yes" "$T/nottynew.out" && grep -q "not creating scheduled sweeps without a terminal or --yes" "$T/nottynew.out" && grep -q "not running the first dry run without a terminal or --yes" "$T/nottynew.out" && [ "$(grep -c "without a terminal or --yes" "$T/nottynew.out")" = 3 ] && no_write_calls && no_state_file && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls'

echo "--- dry run for the three new steps"
new_home dryrunnew; steps123_done; set_policy_models
tree_stat "$CASEHOME" > "$T/dryrunnew.before"
rc=$(run_setup "$T/dryrunnew.out" --dry-run --offline)
tree_stat "$CASEHOME" > "$T/dryrunnew.after"
ok "dry run prints seven numbered steps, the four general sweeps, the approval sweep separately as needing its own yes, and the exact commands" '[ "$rc" = 1 ] && [ "$(grep -c "^[1-7]\. " "$T/dryrunnew.out")" = 7 ] && grep -q "^4\. Models: unknown" "$T/dryrunnew.out" && grep -q "^5\. Automations: not done" "$T/dryrunnew.out" && grep -q "^6\. First dry run: not done" "$T/dryrunnew.out" && grep -q "dry run: would run orca bot set for 9 bot(s)" "$T/dryrunnew.out" && grep -q "dry run: would run: orca bot set --bot \"Factory Lead\" --agent opencode --model opencode-go/deepseek-v4.1-flash" "$T/dryrunnew.out" && grep -qx "   dry run: would run orca automations create for: Factory intake sweep, Factory health sweep, Factory idea sweep, Factory score summary" "$T/dryrunnew.out" && grep -qx "   dry run: Factory approval sweep needs its own yes at a terminal; it runs every minute and carries out merges the owner has approved; --yes never creates it" "$T/dryrunnew.out" && grep -q "dry run: would run: bash bin/watchdog.sh --dry, bash bin/recover.sh --dry, bash precheck-intake.sh" "$T/dryrunnew.out"'
ok "dry run makes no write call, runs no script, creates no state and changes nothing under HOME" 'no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && no_state_file && cmp -s "$T/dryrunnew.before" "$T/dryrunnew.after" && policy_same && allowed_calls'

echo "--- unusable state file guard"
new_home stateinvalid; steps123_done; set_policy_models
mkdir -p "$SFT/state"
printf '%s\n' 'not json at all' > "$SFT/state/setup.json"
cp "$SFT/state/setup.json" "$T/stateinvalid.before"
rc=$(run_setup "$T/stateinvalid.out" --yes --offline)
ok "an invalid state file stays byte for byte, names its path and next step, and shows steps 4 to 6 unknown" '[ "$rc" = 1 ] && cmp -s "$T/stateinvalid.before" "$SFT/state/setup.json" && grep -qF "cannot use state file $SFT/state/setup.json" "$T/stateinvalid.out" && grep -qF "it is not valid JSON" "$T/stateinvalid.out" && grep -qF "next: make $SFT/state/setup.json a readable JSON object" "$T/stateinvalid.out" && grep -q "^4\. Models: unknown" "$T/stateinvalid.out" && grep -q "^5\. Automations: unknown" "$T/stateinvalid.out" && grep -q "^6\. First dry run: unknown" "$T/stateinvalid.out"'
ok "an invalid state file runs no bot set, no sweep create and no dry-run script" 'no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls && ! find "$SFT/state" -name ".setup.json.*" | grep -q . && [ "$(find "$SFT/state" -type f | wc -l | tr -d " ")" = 1 ]'

new_home statetrunc; steps123_done; set_policy_models
mkdir -p "$SFT/state"
printf '%s\n' '{"version":1,"models":{"architect":{"agent":"opencode","model":"old-model","at":"2026-01-01T00:00:00Z"}},"automations":{"Factory intake sweep":{"at":"2026-01-01T00:00:00Z"}},"dryRun":{"at":"2026-01-01T00:00:00Z","result":"pass","watchdog":0,"recover":0,"precheckIntake":1}' > "$SFT/state/setup.json"
cp "$SFT/state/setup.json" "$T/statetrunc.before"
rc=$(run_setup "$T/statetrunc.out" --yes --offline)
ok "a truncated state file stays byte for byte, names its path and next step, and shows steps 4 to 6 unknown" '[ "$rc" = 1 ] && cmp -s "$T/statetrunc.before" "$SFT/state/setup.json" && grep -qF "cannot use state file $SFT/state/setup.json" "$T/statetrunc.out" && grep -qF "it is not valid JSON" "$T/statetrunc.out" && grep -qF "next: make $SFT/state/setup.json a readable JSON object" "$T/statetrunc.out" && grep -q "^4\. Models: unknown" "$T/statetrunc.out" && grep -q "^5\. Automations: unknown" "$T/statetrunc.out" && grep -q "^6\. First dry run: unknown" "$T/statetrunc.out"'
ok "a truncated state file runs no bot set, no sweep create and no dry-run script" 'no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls && ! find "$SFT/state" -name ".setup.json.*" | grep -q . && [ "$(find "$SFT/state" -type f | wc -l | tr -d " ")" = 1 ]'

if [ "$(id -u)" != 0 ]; then
  new_home stateunreadable; steps123_done; set_policy_models
  mkdir -p "$SFT/state"
  printf '%s\n' '{"version":1,"dryRun":{"at":"2026-01-01T00:00:00Z","result":"pass","watchdog":0,"recover":0,"precheckIntake":1}}' > "$SFT/state/setup.json"
  cp "$SFT/state/setup.json" "$T/stateunreadable.before"
  chmod 000 "$SFT/state/setup.json"
  rc=$(run_setup "$T/stateunreadable.out" --yes --offline)
  chmod 644 "$SFT/state/setup.json"
  ok "an unreadable state file stays byte for byte, names its path and next step, and shows steps 4 to 6 unknown" '[ "$rc" = 1 ] && cmp -s "$T/stateunreadable.before" "$SFT/state/setup.json" && grep -qF "cannot use state file $SFT/state/setup.json" "$T/stateunreadable.out" && grep -qF "it is not a readable regular file" "$T/stateunreadable.out" && grep -qF "next: make $SFT/state/setup.json a readable JSON object" "$T/stateunreadable.out" && grep -q "^4\. Models: unknown" "$T/stateunreadable.out" && grep -q "^5\. Automations: unknown" "$T/stateunreadable.out" && grep -q "^6\. First dry run: unknown" "$T/stateunreadable.out"'
  ok "an unreadable state file runs no bot set, no sweep create and no dry-run script" 'no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && policy_same && allowed_calls && ! find "$SFT/state" -name ".setup.json.*" | grep -q . && [ "$(find "$SFT/state" -type f | wc -l | tr -d " ")" = 1 ]'
fi

new_home statesymlink; steps123_done; set_policy_models
rm -rf "$SFT/state"
mkdir -p "$T/outside-state-dir"
ln -s "$T/outside-state-dir" "$SFT/state"
rc=$(run_setup "$T/statesymlink.out" --yes --offline)
ok "a symlinked state folder is unusable before any action in steps 4 to 6" '[ "$rc" = 1 ] && grep -qF "its folder $SFT/state is a symlink, so setup will not read or write through it" "$T/statesymlink.out" && grep -qF "next: make $SFT/state a real directory that setup can read and write" "$T/statesymlink.out" && grep -q "^4\. Models: unknown" "$T/statesymlink.out" && grep -q "^5\. Automations: unknown" "$T/statesymlink.out" && grep -q "^6\. First dry run: unknown" "$T/statesymlink.out" && no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && [ -L "$SFT/state" ] && [ -z "$(ls -A "$T/outside-state-dir")" ] && allowed_calls && policy_same'

if [ "$(id -u)" != 0 ]; then
  new_home statefoldernoperm; steps123_done; set_policy_models
  mkdir -p "$SFT/state"
  printf '%s\n' '{"version":1,"dryRun":{"at":"2026-01-01T00:00:00Z","result":"pass","watchdog":0,"recover":0,"precheckIntake":1}}' > "$SFT/state/setup.json"
  chmod 000 "$SFT/state"
  rc=$(run_setup "$T/statefoldernoperm.out" --yes --offline)
  chmod 700 "$SFT/state"
  ok "a state folder without access is unusable before any action and names the folder" '[ "$rc" = 1 ] && grep -qF "setup cannot read or write inside its folder $SFT/state" "$T/statefoldernoperm.out" && grep -qF "next: make $SFT/state a real directory that setup can read and write" "$T/statefoldernoperm.out" && grep -q "^4\. Models: unknown" "$T/statefoldernoperm.out" && grep -q "^5\. Automations: unknown" "$T/statefoldernoperm.out" && grep -q "^6\. First dry run: unknown" "$T/statefoldernoperm.out" && no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && allowed_calls && policy_same'
fi

new_home statepathfile; steps123_done; set_policy_models
rm -rf "$SFT/state"
printf 'not a directory\n' > "$SFT/state"
cp "$SFT/state" "$T/statepathfile.before"
rc=$(run_setup "$T/statepathfile.out" --yes --offline)
ok "a state path that is a regular file is unusable before any action in steps 4 to 6" '[ "$rc" = 1 ] && grep -qF "cannot use state file $SFT/state/setup.json" "$T/statepathfile.out" && grep -qF "its folder $SFT/state is not a directory" "$T/statepathfile.out" && grep -qF "next: make $SFT/state a real directory that setup can read and write" "$T/statepathfile.out" && grep -q "^4\. Models: unknown" "$T/statepathfile.out" && grep -q "^5\. Automations: unknown" "$T/statepathfile.out" && grep -q "^6\. First dry run: unknown" "$T/statepathfile.out" && no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && [ -f "$SFT/state" ] && [ ! -d "$SFT/state" ] && cmp -s "$T/statepathfile.before" "$SFT/state" && allowed_calls && policy_same'

for field in models automations dryRun; do
  new_home "statebadtype-$field"; steps123_done; set_policy_models
  mkdir -p "$SFT/state"
  printf '{"version":1,"%s":[]}\n' "$field" > "$SFT/state/setup.json"
  cp "$SFT/state/setup.json" "$T/statebadtype-$field.before"
  rc=$(run_setup "$T/statebadtype-$field.out" --yes --offline)
  ok "a state file whose $field field is not a JSON object is unusable and names the field" '[ "$rc" = 1 ] && cmp -s "$T/statebadtype-$field.before" "$SFT/state/setup.json" && grep -qF "its $field field is not a JSON object" "$T/statebadtype-$field.out" && grep -qF "next: make the models, automations and dryRun fields in $SFT/state/setup.json JSON objects" "$T/statebadtype-$field.out" && grep -q "^4\. Models: unknown" "$T/statebadtype-$field.out" && grep -q "^5\. Automations: unknown" "$T/statebadtype-$field.out" && grep -q "^6\. First dry run: unknown" "$T/statebadtype-$field.out" && no_write_calls && [ ! -s "$DRYRUN_FIX/called" ] && ! find "$SFT/state" -name ".setup.json.*" | grep -q . && allowed_calls && policy_same'
done

new_home dryrundonealready; dashboard_ready
rc=$(run_setup "$T/dryrundonealready.out" --dry-run --offline)
ok "a dry run with step 6 done lists no first dry run commands" '[ "$rc" = 1 ] && grep -q "^6\. First dry run: done" "$T/dryrundonealready.out" && ! grep -q "dry run: would run: bash bin/watchdog.sh --dry" "$T/dryrundonealready.out" && [ ! -s "$DRYRUN_FIX/called" ] && allowed_calls && policy_same'

new_home dryfulldone; dashboard_ready; set_policy_models
run_setup "$T/dryfulldone-seed.out" --yes --offline >/dev/null
: > "$STUB_LOG"
tree_stat "$CASEHOME" > "$T/dryfulldone.before"
rc=$(run_setup "$T/dryfulldone.out" --dry-run --offline)
tree_stat "$CASEHOME" > "$T/dryfulldone.after"
ok "a fully done dry run exits 0 with all six steps done and still runs no doctor" '[ "$rc" = 0 ] && [ "$(grep -c "^[1-6]\. " "$T/dryfulldone.out")" = 6 ] && grep -q "^1\. Labels: done" "$T/dryfulldone.out" && grep -q "^2\. Bots: done" "$T/dryfulldone.out" && grep -q "^3\. Bot instructions: done" "$T/dryfulldone.out" && grep -q "^4\. Models: done" "$T/dryfulldone.out" && grep -q "^5\. Automations: done" "$T/dryfulldone.out" && grep -q "^6\. First dry run: done" "$T/dryfulldone.out" && ! grep -qE "^[1-6]\. .*: (not done|unknown)" "$T/dryfulldone.out" && ! grep -q "== setup/doctor.sh" "$T/dryfulldone.out" && ! grep -q "RESULT: " "$T/dryfulldone.out" && ! grep -q "\[y/N\]" "$T/dryfulldone.out"'
ok "a fully done dry run prompts nothing, writes nothing, makes no write call and changes nothing under HOME" 'no_write_calls && cmp -s "$T/dryfulldone.before" "$T/dryfulldone.after" && policy_same && allowed_calls'

echo "--- full run fully done with a passing stub doctor"
mkdir -p "$T/fake-setup"
cp "$D/setup/setup.sh" "$T/fake-setup/setup.sh"
cat > "$T/fake-setup/doctor.sh" <<'EOF'
#!/bin/bash
echo "PASS  stub doctor"
exit 0
EOF
chmod +x "$T/fake-setup/doctor.sh"
new_home fullrun; dashboard_ready; set_policy_models
run_setup "$T/fullrun-seed.out" --yes --offline >/dev/null
( cd "$T" && env HOME="$CASEHOME" bash "$T/fake-setup/setup.sh" --sf "$SFT" --offline ) </dev/null > "$T/fullrun.out" 2>&1; rc=$?
ok "a full run with steps 1 to 6 done and a passing doctor exits 0 with What is left nothing" '[ "$rc" = 0 ] && grep -q "^4\. Models: done" "$T/fullrun.out" && grep -q "^5\. Automations: done" "$T/fullrun.out" && grep -q "^6\. First dry run: done" "$T/fullrun.out" && grep -A1 "^What is left:$" "$T/fullrun.out" | grep -qx "  nothing" && ! grep -q -- "- [1-6]\." "$T/fullrun.out"'

echo "--- guards for the three new steps"
new_home guardnew; dashboard_ready; set_policy_models
rc=$(run_setup "$T/guardnew.out" --yes --offline)
ok "new steps use only allow-listed orca calls, never bot create or automations remove or edit, and keep the policy byte-identical" 'allowed_calls && ! grep -q "^orca bot create" "$STUB_LOG" && ! grep -q "^orca automations remove" "$STUB_LOG" && ! grep -q "^orca automations edit" "$STUB_LOG" && ! grep -q -- "--approve" "$STUB_LOG" && policy_same && [ "$(jq -r .enabled "$SFT/intake-policy.json")" = false ] && [ "$(jq -r .merge.allowBotMerge "$SFT/intake-policy.json")" = false ]'
ok "state records contain no secret, token, webhook URL or path outside the install" '! grep -qE "(token|secret|webhook|https?://|/Users/|$T)" "$SFT/state/setup.json"'

new_home guardlink; dashboard_ready; set_policy_models
rm -f "$SFT/state/setup.json"
printf 'outside state\n' > "$T/outside-state.json"
ln -s "$T/outside-state.json" "$SFT/state/setup.json"
rc=$(run_setup "$T/guardlink.out" --yes --offline)
ok "setup never writes state through a symlink and leaves the outside target unchanged" 'grep -qx "outside state" "$T/outside-state.json" && [ -L "$SFT/state/setup.json" ] && policy_same && allowed_calls'

echo "--- ten role names and fourteen label names match setup/doctor.sh"
doc_labels=$(grep -m1 'for l in ' "$D/setup/doctor.sh" | sed -E 's/.*for l in ([^;]*); do.*/\1/')
setup_labels=$(grep -m1 'for l in ' "$D/setup/setup.sh" | sed -E 's/.*for l in ([^;]*); do.*/\1/')
doc_bots=$(grep -m1 'for b in ' "$D/setup/doctor.sh" | sed -E 's/.*for b in ([^;]*); do.*/\1/')
setup_bots=$(grep -m1 'for b in ' "$D/setup/setup.sh" | sed -E 's/.*for b in ([^;]*); do.*/\1/')
ok "setup.sh and doctor.sh check the same fourteen label names" "[ -n '$doc_labels' ] && [ '$doc_labels' = '$setup_labels' ]"
ok "setup.sh and doctor.sh check the same ten bot names" "[ -n '$doc_bots' ] && [ '$doc_bots' = '$setup_bots' ]"

echo "--- sweep names and model keys match their sources"
setup_sweep_names=$(sed -n "/^AUTOMATION_ROWS='/,/txt'\$/p" "$D/setup/setup.sh" | sed "s/^AUTOMATION_ROWS='//; s/'\$//" | cut -d'|' -f1 | LC_ALL=C sort)
# shellcheck disable=SC2034 # used inside the single-quoted ok expression below
create_sweep_names=$(grep -oE -- '--name "Factory [^"]+"' "$D/automations/create-automations.sh" | sed -E 's/^--name "//; s/"$//' | grep -v 'Factory event' | LC_ALL=C sort)
status_sweep_names=$(grep -oE 'match: "factory [^"]+"' "$D/bin/status.sh" | sed -E 's/^match: "//; s/"$//' | LC_ALL=C sort)
# shellcheck disable=SC2034 # used inside the single-quoted ok expression below
setup_lower=$(printf '%s\n' "$setup_sweep_names" | tr '[:upper:]' '[:lower:]')
# shellcheck disable=SC2034 # used inside the single-quoted ok expression below
status_lower=$(printf '%s\n' "$status_sweep_names" | tr '[:upper:]' '[:lower:]')
ok "the five scheduled sweep names in setup.sh match automations/create-automations.sh and bin/status.sh" '[ "$(printf "%s\n" "$setup_sweep_names" | wc -l | tr -d " ")" = 5 ] && [ "$setup_sweep_names" = "$create_sweep_names" ] && [ "$setup_lower" = "$status_lower" ]'
# shellcheck disable=SC2034 # used inside the single-quoted ok expression below
setup_model_keys=$(awk '/^policy_key_for_role\(\)/{f=1;next} f&&/^}/{exit} f&&/printf/{print $NF}' "$D/setup/setup.sh" | sed 's/;;$//' | LC_ALL=C sort)
# shellcheck disable=SC2034 # used inside the single-quoted ok expression below
example_model_keys=$(jq -r '.models | keys[]' "$D/policy/intake-policy.example.json" | LC_ALL=C sort)
ok "the nine models.<role> policy keys in setup.sh match policy/intake-policy.example.json and exclude installer" '[ "$(printf "%s\n" "$setup_model_keys" | wc -l | tr -d " ")" = 9 ] && [ "$setup_model_keys" = "$example_model_keys" ] && ! printf "%s\n" "$setup_model_keys" | grep -qx installer'

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
