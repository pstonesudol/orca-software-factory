#!/bin/bash
# tests/pr-shots-suite.sh [REPO_DIR]
# Stub tests for bin/pr-shots.sh and the bin/pr.sh screenshot hook: publishing, pinned links, body insertion,
# skipped dark, theme rule, failures falling back to one line, the off switch and a clean issue worktree.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-pr-shots-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co/docs/assets" "$T/log" "$T/shots"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export GIT_AUTHOR_NAME="Software Factory" GIT_AUTHOR_EMAIL="factory@example.com"
export GIT_COMMITTER_NAME="Software Factory" GIT_COMMITTER_EMAIL="factory@example.com"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
export STUB_LOG="$T/log/calls"

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in "auth status") echo "Logged in"; exit 0;; esac
if [ "$1" = pr ] && [ "$2" = list ]; then
  echo '[]'
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = create ]; then
  prev=""
  for a in "$@"; do
    [ "$prev" = --body-file ] && [ -n "${STUB_PR_BODY:-}" ] && cp "$a" "$STUB_PR_BODY"
    prev=$a
  done
  echo "https://github.com/acme/test-app/pull/1"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = edit ]; then
  prev=""
  for a in "$@"; do
    [ "$prev" = --body-file ] && [ -n "${STUB_PR_BODY:-}" ] && cp "$a" "$STUB_PR_BODY"
    prev=$a
  done
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = ready ]; then exit 0; fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case "$*" in
    *"--json isDraft"*) echo '{"isDraft":false}'; exit 0;;
    *"--json headRefOid"*) printf '{"headSha":"%s"}\n' "${STUB_PR_HEAD:-}"; exit 0;;
  esac
fi
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1" in
  linear)
    case "$*" in
      *"--relations --json"*)
        echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
    esac; exit 0;;
  tab)
    case "$2" in
      create)
        n=0; [ -f "$STUB_PAGE_COUNTER" ] && n=$(cat "$STUB_PAGE_COUNTER")
        n=$((n+1)); echo "$n" > "$STUB_PAGE_COUNTER"
        printf '{"ok":true,"result":{"browserPageId":"page-%s"}}\n' "$n";;
      close) echo '{"ok":true,"result":{"closed":true}}';;
    esac; exit 0;;
  viewport|eval|reload|wait) echo '{"ok":true}'; exit 0;;
  full-screenshot)
    if [ "${STUB_ORCA_FAIL:-0}" = 1 ]; then
      case "${STUB_ORCA_FAIL_MODE:-stderr}" in
        json) echo '{"ok":false,"error":{"code":"page_not_found","message":"no page open"}}';;
        custom) printf '%s\n' "${STUB_ORCA_FAIL_TEXT:-stub browser failed}" >&2;;
        *) echo "stub browser failed" >&2;;
      esac
      exit 1
    fi
    if [ "${STUB_ORCA_NO_FILE:-0}" = 1 ]; then
      echo '{"ok":true,"result":{}}'
      exit 0
    fi
    if [ -n "${STUB_ORCA_FAIL_ONCE:-}" ] && [ -f "$STUB_ORCA_FAIL_ONCE" ]; then
      rm -f "$STUB_ORCA_FAIL_ONCE"
      echo "stub transient browser error" >&2
      exit 1
    fi
    p=$(mktemp "$STUB_SHOTS/shot.XXXXXX") || exit 1
    printf 'PNG\n' > "$p"
    printf '{"ok":true,"result":{"format":"png","path":"%s"}}\n' "$p"; exit 0;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_PAGE_COUNTER="$T/log/page-counter" STUB_SHOTS="$T/shots"

git init -q --bare "$T/origin.git"
git init -q -b main "$T/co"
printf '<svg>hero light</svg>\n' > "$T/co/docs/assets/hero.light.svg"
printf '<svg>hero dark</svg>\n' > "$T/co/docs/assets/hero.dark.svg"
printf '<svg>solo light</svg>\n' > "$T/co/docs/assets/solo.light.svg"
printf '<html>page</html>\n' > "$T/co/docs/assets/page.html"
git -C "$T/co" add . && git -C "$T/co" commit -q -m init
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q -u origin main
git -C "$T/co" branch factory/ENG-1
W="$HOME/orca/workspaces/test-app/eng-1-test"
mkdir -p "$(dirname "$W")"
git -C "$T/co" worktree add -q "$W" factory/ENG-1

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
"$B/claimctl.sh" claim ENG-1

cat > "$T/stub/git" <<'EOF'
#!/bin/bash
echo "git $*" >> "$STUB_LOG"
case "$*" in
  *factory-pr-assets*)
    if printf '%s\n' "$*" | grep -q ' push ' && [ -n "${STUB_FAIL_PUSH_FILE:-}" ] && [ -f "$STUB_FAIL_PUSH_FILE" ]; then
      n=$(cat "$STUB_FAIL_PUSH_FILE")
      if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
        echo $((n - 1)) > "$STUB_FAIL_PUSH_FILE"
        echo "simulated non-fast-forward push failure" >&2
        exit 1
      fi
    fi
    if printf '%s\n' "$*" | grep -q ' fetch ' && [ -n "${STUB_FAIL_FETCH_FILE:-}" ] && [ -f "$STUB_FAIL_FETCH_FILE" ]; then
      n=$(cat "$STUB_FAIL_FETCH_FILE")
      if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
        echo $((n - 1)) > "$STUB_FAIL_FETCH_FILE"
        echo "simulated assets fetch failure" >&2
        exit 1
      fi
    fi;;
esac
exec /usr/bin/git "$@"
EOF
chmod +x "$T/stub/git"

asset_commit() { git --git-dir="$T/origin.git" rev-parse refs/heads/factory-pr-assets 2>/dev/null; }
asset_files() { git --git-dir="$T/origin.git" ls-tree -r --name-only refs/heads/factory-pr-assets 2>/dev/null; }
HEAD7=$(git -C "$W" rev-parse --short=7 HEAD)
new_head() { git -C "$W" commit -q --allow-empty -m "next head" && HEAD7=$(git -C "$W" rev-parse --short=7 HEAD); }
MANIFEST="$SFT/tmp/ENG-1-shots.json"
export STUB_PR_BODY="$T/log/pr-body"

echo "--- manifest captures light, dark and phone and publishes pinned links"
update "$P" '.prScreenshots="always"'
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"hero","target":"docs/assets/hero.light.svg","variant":"light"},
  {"name":"hero","target":"docs/assets/hero.light.svg","variant":"dark"},
  {"name":"hero","target":"docs/assets/hero.light.svg","variant":"phone"}
]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body"
cp "$T/body" "$T/body.orig"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: hero (ENG-1)" "$T/body" > "$T/log/pr1.out" 2>&1 || rc=$?
C=$(asset_commit)
ok "pr.sh succeeds with screenshots on" "[ $rc = 0 ]"
ok "the manifest publishes three PNGs at the expected paths" "[ -n '$C' ] && asset_files | grep -qx 'ENG-1/$HEAD7/hero-light.png' && asset_files | grep -qx 'ENG-1/$HEAD7/hero-dark.png' && asset_files | grep -qx 'ENG-1/$HEAD7/hero-phone.png'"
ok "the image links are pinned to the assets commit" "grep -qF 'https://github.com/acme/test-app/blob/$C/ENG-1/$HEAD7/hero-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C/ENG-1/$HEAD7/hero-dark.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C/ENG-1/$HEAD7/hero-phone.png?raw=true' \"\$STUB_PR_BODY\""
ok "the Screenshots section lands above Authored by AI" "awk 'BEGIN{s=0;a=0} /^## Screenshots\$/{s=NR} /^Authored by AI\$/{a=NR} END{exit !(s>0 && a>0 && s<a)}' \"\$STUB_PR_BODY\""
ok "the original body file is unchanged" "cmp -s '$T/body' '$T/body.orig' && ! grep -q 'Screenshots' '$T/body'"
ok "the issue worktree is clean after the run" "[ -z \"\$(git -C '$W' status --porcelain)\" ] && [ -z \"\$(find '$W' -name '*.png' -print)\" ]"
ok "the dark sibling file was opened for the dark shot" "grep -q 'orca tab create .*hero.dark.svg' '$STUB_LOG'"
ok "the phone shot used the mobile viewport" "grep -q 'orca viewport --mobile --width 390 --height 844' '$STUB_LOG'"
ok "each shot waits for the page load before screenshotting" "[ \$(grep -c 'orca wait --load load' '$STUB_LOG') = 3 ]"
ok "the headless tab was closed after each shot" "[ \$(grep -c 'orca tab close' '$STUB_LOG') = 3 ]"

echo "--- no dark sibling and no theme skips dark and says so"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"dark"},
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"phone"}
]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body2"
cp "$T/body2" "$T/body2.orig"
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: solo (ENG-1)" "$T/body2" > "$T/log/pr2.out" 2>&1 || rc=$?
ok "pr.sh succeeds when dark is skipped" "[ $rc = 0 ]"
ok "the PR body says dark was skipped" "grep -q 'Dark screenshot skipped for solo' \"\$STUB_PR_BODY\""
ok "only light and phone are published for the skipped dark target" "asset_files | grep -qx 'ENG-1/$HEAD7/solo-light.png' && asset_files | grep -qx 'ENG-1/$HEAD7/solo-phone.png' && ! asset_files | grep -q 'solo-dark.png'"
ok "the original body file is unchanged when dark is skipped" "cmp -s '$T/body2' '$T/body2.orig' && ! grep -q 'Dark screenshot' '$T/body2'"

echo "--- dark uses the manifest theme rule when there is no sibling"
cat > "$MANIFEST" <<'EOF'
{"theme":"document.documentElement.classList.add('dark')","targets":[
  {"name":"page","target":"docs/assets/page.html","variant":"dark"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: page dark (ENG-1)" "$T/body2" > "$T/log/pr3.out" 2>&1 || rc=$?
C3=$(asset_commit)
ok "the theme rule produces a dark screenshot" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/page-dark.png'"
ok "the theme rule is applied with eval then reload" "grep -q \"orca eval --expression document.documentElement.classList.add('dark')\" '$STUB_LOG' && grep -q 'orca reload' '$STUB_LOG'"
ok "the theme rule is re-applied after reload so DOM-only changes survive" "[ \$(grep -c \"orca eval --expression document.documentElement.classList.add('dark')\" '$STUB_LOG') = 2 ] && awk '/orca reload/{r=NR} /orca eval --expression/{e=NR} END{exit !(r>0 && e>r)}' '$STUB_LOG'"
ok "the theme dark link is pinned to the new assets commit" "grep -qF 'https://github.com/acme/test-app/blob/$C3/ENG-1/$HEAD7/page-dark.png?raw=true' \"\$STUB_PR_BODY\""

echo "--- a persistent theme rule is not run a second time after reload"
cat > "$MANIFEST" <<'EOF'
{"theme":"localStorage.setItem('theme','dark')","themePersists":true,"targets":[
  {"name":"persisted","target":"docs/assets/page.html","variant":"dark"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: persisted theme dark (ENG-1)" "$T/body2" > "$T/log/pr3b.out" 2>&1 || rc=$?
C3B=$(asset_commit)
ok "a persistent theme rule still produces a dark screenshot" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/persisted-dark.png'"
ok "a persistent theme rule is applied only once, before the reload" "[ \$(grep -c \"orca eval --expression localStorage.setItem('theme','dark')\" '$STUB_LOG') = 1 ] && awk '/orca eval --expression/{e=NR} /orca reload/{r=NR} END{exit !(e>0 && r>0 && e<r)}' '$STUB_LOG'"
ok "the persistent theme dark link is pinned to the new assets commit" "grep -qF 'https://github.com/acme/test-app/blob/$C3B/ENG-1/$HEAD7/persisted-dark.png?raw=true' \"\$STUB_PR_BODY\""

echo "--- switch off keeps the PR body byte-identical"
update "$P" '.prScreenshots="off"'
printf 'Summary\n\nAuthored by AI\n' > "$T/body-off"
cp "$T/body-off" "$T/body-off.orig"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: off (ENG-1)" "$T/body-off" > "$T/log/pr4.out" 2>&1 || rc=$?
ok "with prScreenshots off, pr.sh succeeds" "[ $rc = 0 ]"
ok "switch off passes the body through byte-identical" "cmp -s '$STUB_PR_BODY' '$T/body-off'"
ok "switch off makes no browser or screenshot call" "! grep -q 'orca tab\\|orca full-screenshot\\|orca viewport' '$STUB_LOG'"
ok "switch off leaves the original body file unchanged" "cmp -s '$T/body-off' '$T/body-off.orig'"

echo "--- invoking pr-shots.sh directly with the policy off captures and publishes nothing"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"dark"},
  {"name":"solo","target":"docs/assets/solo.light.svg","variant":"phone"}
]}
EOF
C_OFF_BEFORE=$(asset_commit)
: > "$STUB_LOG"
rc=0; "$B/pr-shots.sh" ENG-1 "$MANIFEST" > "$T/log/off-direct.out" 2>"$T/log/off-direct.err" || rc=$?
ok "direct invocation with prScreenshots off exits 0 and prints a short message" "[ $rc = 0 ] && grep -q 'prScreenshots policy is off' '$T/log/off-direct.out'"
ok "direct invocation with prScreenshots off makes no browser or screenshot call" "! grep -q 'orca tab\\|orca full-screenshot\\|orca viewport\\|orca eval\\|orca reload' '$STUB_LOG'"
ok "direct invocation with prScreenshots off does not publish to factory-pr-assets" "! grep -q 'factory-pr-assets' '$STUB_LOG' && [ \"\$(asset_commit)\" = '$C_OFF_BEFORE' ]"
ok "direct invocation with prScreenshots off prints no Markdown image or skip lines" "! grep -q '^!\\[' '$T/log/off-direct.out' && ! grep -q '^Screenshot skipped\\|^Dark screenshot skipped' '$T/log/off-direct.out'"

echo "--- ui-only runs only when the manifest lists targets"
update "$P" '.prScreenshots="ui-only"'
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: ui-only (ENG-1)" "$T/body-off" > "$T/log/pr5.out" 2>&1 || rc=$?
ok "ui-only with a target adds the Screenshots section" "[ $rc = 0 ] && grep -q '^## Screenshots\$' \"\$STUB_PR_BODY\""
cat > "$MANIFEST" <<'EOF'
{"targets":[]}
EOF
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: ui-only empty (ENG-1)" "$T/body-off" > "$T/log/pr6.out" 2>&1 || rc=$?
ok "ui-only with an empty target list adds no Screenshots section" "[ $rc = 0 ] && cmp -s '$STUB_PR_BODY' '$T/body-off'"

echo "--- one failed push is retried and succeeds"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"retry","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body-retry"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
export STUB_FAIL_PUSH_FILE="$T/log/fail-push"
echo 1 > "$STUB_FAIL_PUSH_FILE"
rc=0; "$B/pr.sh" ENG-1 "feat: retry (ENG-1)" "$T/body-retry" > "$T/log/pr-retry.out" 2>&1 || rc=$?
C_RETRY=$(asset_commit)
ok "a failed assets push is retried once and succeeds" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/retry-light.png' && grep -q '^## Screenshots\$' \"\$STUB_PR_BODY\""
ok "the retried link is pinned to the pushed assets commit" "grep -qF 'https://github.com/acme/test-app/blob/$C_RETRY/ENG-1/$HEAD7/retry-light.png?raw=true' \"\$STUB_PR_BODY\""
ok "the retry made two push attempts" "[ \$(grep -c 'git .* push .*factory-pr-assets' '$STUB_LOG') = 2 ]"
rm -f "$STUB_FAIL_PUSH_FILE"

echo "--- skip line and screenshots section both land above Authored by AI"
STATE="$SFT/state/claims/test-app/ENG-1/state.json"
jq '.skipped=["triage"]' "$STATE" > "$T/state" && mv "$T/state" "$STATE"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"
rc=0; "$B/pr.sh" ENG-1 "feat: combined (ENG-1)" "$T/body-off" > "$T/log/pr-combined.out" 2>&1 || rc=$?
ok "skip line and Screenshots section both land above Authored by AI" "[ $rc = 0 ] && awk 'BEGIN{s=0;k=0;a=0} /^## Screenshots\$/{s=NR} /^Skipped stages: triage \\(the policy asked for it\\)\\.\$/{k=NR} /^Authored by AI\$/{a=NR} END{exit !(s>0 && k>0 && a>0 && s<a && k<a)}' \"\$STUB_PR_BODY\""
jq 'del(.skipped)' "$STATE" > "$T/state" && mv "$T/state" "$STATE"

echo "--- a transient screenshot error is retried once"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"transient","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
export STUB_ORCA_FAIL_ONCE="$T/log/fail-once"
touch "$STUB_ORCA_FAIL_ONCE"
rc=0; PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: transient (ENG-1)" "$T/body-off" > "$T/log/pr-transient.out" 2>&1 || rc=$?
ok "a transient screenshot error is retried and succeeds" "[ $rc = 0 ] && grep -q '^## Screenshots\$' \"\$STUB_PR_BODY\" && [ \$(grep -c 'orca full-screenshot' '$STUB_LOG') = 2 ]"
ok "the retried screenshot is published" "asset_files | grep -qx 'ENG-1/$HEAD7/transient-light.png'"
rm -f "$STUB_ORCA_FAIL_ONCE"

echo "--- browser failure falls back to one line and still opens the PR"
update "$P" '.prScreenshots="always"'
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body-fail"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 "$B/pr.sh" ENG-1 "feat: browser fail (ENG-1)" "$T/body-fail" > "$T/log/pr7.out" 2>&1 || rc=$?
ok "browser failure still opens the PR and exits 0" "[ $rc = 0 ] && grep -q '^gh pr create' '$STUB_LOG'"
ok "browser failure inserts the one-line fallback with the capture reason" "grep -q '^Screenshots could not be made (pr-shots: screenshot failed for solo-light: stub browser failed)\\.\$' \"\$STUB_PR_BODY\""
ok "the fallback line lands above Authored by AI" "awk 'BEGIN{s=0;a=0} /^Screenshots could not be made/{s=NR} /^Authored by AI\$/{a=NR} END{exit !(s>0 && a>0 && s<a)}' \"\$STUB_PR_BODY\""
ok "the failed screenshot tab is closed" "grep -q 'orca tab close' '$STUB_LOG'"
ok "the original body is unchanged after the fallback" "! grep -q 'Screenshots could not' '$T/body-fail'"
ok "the worktree stays clean after the browser failure" "[ -z \"\$(git -C '$W' status --porcelain)\" ]"

echo "--- push fails twice: fallback line, PR opens, exit 0"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"solo","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_LOG"
export STUB_FAIL_PUSH_FILE="$T/log/fail-push"
echo 2 > "$STUB_FAIL_PUSH_FILE"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: push fail (ENG-1)" "$T/body-fail" > "$T/log/pr8.out" 2>&1 || rc=$?
ok "two failed asset pushes still open the PR and exit 0" "[ $rc = 0 ] && grep -q '^gh pr create' '$STUB_LOG'"
ok "push failure inserts the one-line fallback" "grep -q '^Screenshots could not be made (pr-shots: push failed twice)\\.\$' \"\$STUB_PR_BODY\""
ok "the assets push was attempted twice before giving up" "[ \$(grep -c 'git .* push .*factory-pr-assets' '$STUB_LOG') = 2 ]"
ok "the worktree stays clean after a failed publish" "[ -z \"\$(git -C '$W' status --porcelain)\" ] && [ -z \"\$(git -C '$W' worktree list | grep 'pr-shots-pub')\" ]"
rm -f "$STUB_FAIL_PUSH_FILE"

echo "--- a traversal target is rejected for that shot and the manifest continues"
update "$P" '.prScreenshots="always"'
printf 'top secret\n' > "$HOME/outside-secret.txt"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"secret","target":"../../../../outside-secret.txt","variant":"light"},
  {"name":"safe","target":"docs/assets/solo.light.svg","variant":"light"}
]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body-traversal"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: traversal (ENG-1)" "$T/body-traversal" > "$T/log/pr-traversal.out" 2>&1 || rc=$?
ok "a traversal target does not block the manifest or the PR" "[ $rc = 0 ] && grep -q '^gh pr create' '$STUB_LOG' && asset_files | grep -qx 'ENG-1/$HEAD7/safe-light.png'"
ok "a traversal target is skipped and the PR body says why" "grep -q '^Screenshot skipped for secret: target resolves outside the worktree\\.\$' \"\$STUB_PR_BODY\""
ok "a traversal target is never opened or published" "! grep -q 'outside-secret' '$STUB_LOG' && ! asset_files | grep -q 'secret-light.png'"
ok "the worktree stays clean after rejecting a traversal target" "[ -z \"\$(git -C '$W' status --porcelain)\" ]"

echo "--- file:// and symlink targets outside the worktree are rejected too"
ln -s "$HOME/outside-secret.txt" "$W/docs/assets/escape.light.svg"
cat > "$MANIFEST" <<EOF
{"targets":[
  {"name":"outside","target":"file://$HOME/outside-secret.txt","variant":"light"},
  {"name":"escape","target":"docs/assets/escape.light.svg","variant":"light"},
  {"name":"safe2","target":"docs/assets/solo.light.svg","variant":"light"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: file escape (ENG-1)" "$T/body-traversal" > "$T/log/pr-escape.out" 2>&1 || rc=$?
rm -f "$W/docs/assets/escape.light.svg"
ok "file:// and symlink escapes are skipped while the valid target still publishes" "[ $rc = 0 ] && grep -q '^Screenshot skipped for outside: target resolves outside the worktree\\.\$' \"\$STUB_PR_BODY\" && grep -q '^Screenshot skipped for escape: target resolves outside the worktree\\.\$' \"\$STUB_PR_BODY\" && asset_files | grep -qx 'ENG-1/$HEAD7/safe2-light.png'"
ok "file:// and symlink escapes are never opened or published" "! grep -q 'outside-secret\\|escape.light.svg' '$STUB_LOG' && ! asset_files | grep -q 'outside-light.png\\|escape-light.png'"
ok "the worktree stays clean after removing the test symlink" "[ -z \"\$(git -C '$W' status --porcelain)\" ]"

echo "--- only localhost and 127.0.0.1 URLs are allowed"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"external","target":"https://example.com/page.html","variant":"light"},
  {"name":"metadata","target":"http://169.254.169.254/latest/meta-data/","variant":"light"},
  {"name":"private","target":"http://10.0.0.5/internal","variant":"light"},
  {"name":"local","target":"http://localhost:8000/page.html","variant":"light"},
  {"name":"loop","target":"https://127.0.0.1:8443/page.html","variant":"light"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: local urls (ENG-1)" "$T/body-traversal" > "$T/log/pr-url.out" 2>&1 || rc=$?
ok "a non-local http(s) target is skipped and the PR still opens" "[ $rc = 0 ] && grep -q '^Screenshot skipped for external: only localhost or 127.0.0.1 URLs are allowed\\.\$' \"\$STUB_PR_BODY\" && ! grep -q 'example.com' '$STUB_LOG'"
ok "cloud metadata and private-network URLs are skipped" "grep -q '^Screenshot skipped for metadata: only localhost or 127.0.0.1 URLs are allowed\\.\$' \"\$STUB_PR_BODY\" && grep -q '^Screenshot skipped for private: only localhost or 127.0.0.1 URLs are allowed\\.\$' \"\$STUB_PR_BODY\" && ! grep -q '169.254.169.254\\|10.0.0.5' '$STUB_LOG'"
ok "localhost and 127.0.0.1 URLs are still captured and published" "asset_files | grep -qx 'ENG-1/$HEAD7/local-light.png' && asset_files | grep -qx 'ENG-1/$HEAD7/loop-light.png' && grep -q 'orca tab create .*http://localhost:8000/page.html' '$STUB_LOG' && grep -q 'orca tab create .*https://127.0.0.1:8443/page.html' '$STUB_LOG'"

echo "--- the fallback line sanitizes absolute paths from stderr"
new_head
SECRET_PATH="$T/private-fallback-secret.html"
cat > "$MANIFEST" <<EOF
{"targets":[{"name":"missing","target":"$SECRET_PATH","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: sanitized reason (ENG-1)" "$T/body-fail" > "$T/log/pr-sanitize.out" 2>&1 || rc=$?
ok "the fallback line strips absolute paths from stderr" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: target file not found: a local path)\\.\$' \"\$STUB_PR_BODY\" && ! grep -qF 'private-fallback-secret' \"\$STUB_PR_BODY\""

echo "--- an explicit dark asset target is captured directly without another .dark suffix"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"directdark","target":"docs/assets/hero.dark.svg","variant":"dark"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: direct dark (ENG-1)" "$T/body-off" > "$T/log/pr-direct-dark.out" 2>&1 || rc=$?
C_DARK=$(asset_commit)
ok "an explicit dark asset is captured and published directly" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/directdark-dark.png' && grep -qF 'https://github.com/acme/test-app/blob/$C_DARK/ENG-1/$HEAD7/directdark-dark.png?raw=true' \"\$STUB_PR_BODY\""
ok "the explicit dark target is opened as-is, not with a doubled .dark suffix" "grep -q 'orca tab create .*docs/assets/hero.dark.svg' '$STUB_LOG' && ! grep -q 'hero.dark.dark.svg' '$STUB_LOG'"
ok "the explicit dark target does not produce a skip message" "! grep -q 'Dark screenshot skipped for directdark' \"\$STUB_PR_BODY\""

echo "--- a literal percent-encoded filename stays confined to the worktree"
mkdir -p "$W/safe/%2e%2e/%2e%2e"
printf '<html>literal inside</html>\n' > "$W/safe/%2e%2e/%2e%2e/outside.html"
printf 'outside sentinel\n' > "$(dirname "$W")/outside.html"
W_REAL=$(realpath "$W")
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"pct","target":"safe/%2e%2e/%2e%2e/outside.html","variant":"light"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: literal percent path (ENG-1)" "$T/body-off" > "$T/log/pr-percent.out" 2>&1 || rc=$?
ok "a literal percent-encoded path is captured and published" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/pct-light.png'"
ok "the file URL percent-encodes the literal percent signs so the browser cannot normalize them" "grep -q 'orca tab create .*file://$W_REAL/safe/%252e%252e/%252e%252e/outside.html' '$STUB_LOG' && ! grep -q 'file://.*safe/%2e%2e' '$STUB_LOG'"
rm -rf "$W/safe" "$(dirname "$W")/outside.html"
ok "the worktree stays clean after the percent-encoded path test" "[ -z \"\$(git -C '$W' status --porcelain)\" ]"

echo "--- draft open skips the screenshot block and finalize applies it"
update "$P" '.repositories["Test App"].draftDuringQa=true | .prScreenshots="always"'
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"hero","target":"docs/assets/hero.light.svg","variant":"light"}]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body-draft"
HEAD_FULL=$(git -C "$W" rev-parse HEAD)
"$B/pr-shots.sh" ENG-1 "$MANIFEST" > "$T/log/pr-hero-direct.out" 2>"$T/log/pr-hero-direct.err"
C_DRAFT_BEFORE=$(asset_commit)
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: draft open (ENG-1)" "$T/body-draft" --draft > "$T/log/pr-draft.out" 2>&1 || rc=$?
ok "draft open exits 0 and creates a draft" "[ $rc = 0 ] && grep -q '^gh pr create .* --draft$' '$STUB_LOG'"
ok "draft open skips the screenshots block" "! grep -q '^## Screenshots' '$STUB_PR_BODY' && ! grep -q '^orca tab create' '$STUB_LOG' && [ \"\$(asset_commit)\" = '$C_DRAFT_BEFORE' ]"
ok "draft open leaves the body ending in Authored by AI" "[ \"\$(tail -1 '$STUB_PR_BODY')\" = 'Authored by AI' ]"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$HEAD_FULL" "$B/pr.sh" ENG-1 "feat: final (ENG-1)" "$T/body-draft" --ready > "$T/log/pr-ready.out" 2>&1 || rc=$?
ok "finalize exits 0 and marks the draft ready" "[ $rc = 0 ] && grep -q '^gh pr ready 1 -R acme/test-app$' '$STUB_LOG'"
ok "finalize reuses the published hero screenshot in the final body" "grep -q '^## Screenshots$' '$STUB_PR_BODY' && grep -qF 'https://github.com/acme/test-app/blob/$C_DRAFT_BEFORE/ENG-1/$HEAD7/hero-light.png?raw=true' \"\$STUB_PR_BODY\" && ! grep -q '^orca tab create' '$STUB_LOG' && [ \"\$(asset_commit)\" = '$C_DRAFT_BEFORE' ]"
ok "finalize keeps the body ending in Authored by AI" "[ \"\$(tail -1 '$STUB_PR_BODY')\" = 'Authored by AI' ]"

echo "--- reuse: all published links them without capture or push"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"phone"}
]}
EOF
rc=0; "$B/pr-shots.sh" ENG-1 "$MANIFEST" > "$T/log/reuse-direct.out" 2>"$T/log/reuse-direct.err" || rc=$?
C_REUSE=$(asset_commit)
ok "the direct reuse setup run publishes both pictures" "[ $rc = 0 ] && asset_files | grep -qx 'ENG-1/$HEAD7/reuse-light.png' && asset_files | grep -qx 'ENG-1/$HEAD7/reuse-phone.png'"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: reuse (ENG-1)" "$T/body" > "$T/log/pr-reuse.out" 2>&1 || rc=$?
ok "all published: pr.sh exits 0" "[ $rc = 0 ]"
ok "all published: the links are pinned to the published commit" "grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-phone.png?raw=true' \"\$STUB_PR_BODY\""
ok "all published: no browser call is made" "! grep -q 'orca tab\\|orca full-screenshot\\|orca viewport' '$STUB_LOG'"
ok "all published: nothing is pushed to factory-pr-assets" "! grep -q 'git .* push .*factory-pr-assets' '$STUB_LOG' && [ \"\$(asset_commit)\" = '$C_REUSE' ]"
ok "all published: the body does not say screenshots could not be made" "! grep -q 'could not be made' \"\$STUB_PR_BODY\""

echo "--- reuse: a published target missing from the worktree is still linked"
rm -f "$W/docs/assets/solo.light.svg"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: reuse gone (ENG-1)" "$T/body" > "$T/log/pr-reuse-gone.out" 2>&1 || rc=$?
git -C "$W" checkout -- docs/assets/solo.light.svg
ok "published target gone from worktree: still linked without capture" "[ $rc = 0 ] && grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-phone.png?raw=true' \"\$STUB_PR_BODY\" && ! grep -q 'orca tab\\|orca full-screenshot' '$STUB_LOG'"
ok "published target gone from worktree: the worktree stays clean" "[ -z \"\$(git -C '$W' status --porcelain)\" ]"

echo "--- reuse: part published is linked and the missing picture is captured"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"part","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"phone"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: part (ENG-1)" "$T/body" > "$T/log/pr-part.out" 2>&1 || rc=$?
C_PART=$(asset_commit)
ok "part published: the PR succeeds" "[ $rc = 0 ] && grep -q '^## Screenshots$' \"\$STUB_PR_BODY\""
ok "part published: old and new links appear in manifest order" "awk 'BEGIN{a=0;b=0;c=0} /reuse-light.png\\?raw=true/{a=NR} /part-light.png\\?raw=true/{b=NR} /reuse-phone.png\\?raw=true/{c=NR} END{exit !(a>0 && b>0 && c>0 && a<b && b<c)}' \"\$STUB_PR_BODY\""
ok "part published: the reused links stay pinned to the published commit and the new one to the new commit" "grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/part-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_REUSE/ENG-1/$HEAD7/reuse-phone.png?raw=true' \"\$STUB_PR_BODY\""
ok "part published: only the missing picture was captured" "[ \$(grep -c 'orca full-screenshot' '$STUB_LOG') = 1 ]"

echo "--- reuse: part published and capture fails links published pictures and notes the rest"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"failed","target":"docs/assets/solo.light.svg","variant":"light"}
]}
EOF
printf 'Summary\n\nAuthored by AI\n' > "$T/body-fail2"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: part fail (ENG-1)" "$T/body-fail2" > "$T/log/pr-part-fail.out" 2>&1 || rc=$?
ok "part published with failed capture: PR opens and exits 0" "[ $rc = 0 ] && grep -q '^gh pr create' '$STUB_LOG'"
ok "part published with failed capture: links published pictures" "grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/part-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/reuse-phone.png?raw=true' \"\$STUB_PR_BODY\""
ok "part published with failed capture: the note names the capture reason" "grep -q '^Some screenshots could not be made (pr-shots: screenshot failed for failed-light: stub browser failed)\\.\$' \"\$STUB_PR_BODY\""
ok "part published with failed capture: the body has no whole-failure line" "! grep -q '^Screenshots could not be made' \"\$STUB_PR_BODY\""
ok "part published with failed capture: the reason is in the factory log" "grep -q 'screenshots failed: pr-shots: screenshot failed for failed-light: stub browser failed' '$SFT/logs/factory.jsonl'"

echo "--- reuse: part published with a skip note and failed capture keeps the skip note"
cat > "$MANIFEST" <<EOF
{"targets":[
  {"name":"reuse","target":"docs/assets/solo.light.svg","variant":"light"},
  {"name":"escaped","target":"file://$HOME/outside-secret.txt","variant":"light"},
  {"name":"failed2","target":"docs/assets/solo.light.svg","variant":"light"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: skip and fail (ENG-1)" "$T/body-fail2" > "$T/log/pr-skip-fail.out" 2>&1 || rc=$?
ok "skip note survives a later capture failure" "[ $rc = 0 ] && grep -q '^Screenshot skipped for escaped: target resolves outside the worktree\\.\$' \"\$STUB_PR_BODY\" && grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -q '^Some screenshots could not be made (pr-shots: screenshot failed for failed2-light: stub browser failed)\\.\$' \"\$STUB_PR_BODY\""

echo "--- reuse: a renamed manifest target with failed capture still links published pictures"
cat > "$MANIFEST" <<'EOF'
{"targets":[
  {"name":"renamed","target":"docs/assets/solo.light.svg","variant":"light"}
]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: renamed (ENG-1)" "$T/body-fail2" > "$T/log/pr-renamed.out" 2>&1 || rc=$?
ok "renamed target with failed capture: PR opens and exits 0" "[ $rc = 0 ] && grep -q '^gh pr create' '$STUB_LOG'"
ok "renamed target with failed capture: published pictures are linked and the note is added" "grep -qF 'https://github.com/acme/test-app/blob/$C_PART/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && grep -q '^Some screenshots could not be made (pr-shots: screenshot failed for renamed-light: stub browser failed)\\.\$' \"\$STUB_PR_BODY\""

echo "--- reuse: pictures from the old head are not linked on a new head"
OLD_HEAD7=$HEAD7
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"reuse","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: new head (ENG-1)" "$T/body" > "$T/log/pr-new-head.out" 2>&1 || rc=$?
C_NEW=$(asset_commit)
ok "new head: the picture is captured again" "[ $rc = 0 ] && [ \$(grep -c 'orca full-screenshot' '$STUB_LOG') = 1 ]"
ok "new head: the link points at the new head and commit, never the old folder" "grep -qF 'https://github.com/acme/test-app/blob/$C_NEW/ENG-1/$HEAD7/reuse-light.png?raw=true' \"\$STUB_PR_BODY\" && ! grep -qF 'ENG-1/$OLD_HEAD7/' \"\$STUB_PR_BODY\""

echo "--- reuse: another ticket's pictures at the same head are not linked"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"shared","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
git -C "$T/co" branch factory/ENG-2 "$(git -C "$W" rev-parse HEAD)"
W2="$HOME/orca/workspaces/test-app/eng-2-test"
mkdir -p "$(dirname "$W2")"
git -C "$T/co" worktree add -q "$W2" factory/ENG-2
"$B/pr-shots.sh" ENG-2 "$MANIFEST" > "$T/log/eng2-shots.out" 2>"$T/log/eng2-shots.err"
ok "the other ticket publishes its picture at the same head" "asset_files | grep -qx 'ENG-2/$HEAD7/shared-light.png'"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; "$B/pr.sh" ENG-1 "feat: other ticket (ENG-1)" "$T/body" > "$T/log/pr-other-ticket.out" 2>&1 || rc=$?
C_SHARED=$(asset_commit)
ok "another ticket's picture is not linked and ENG-1 captures its own" "[ $rc = 0 ] && grep -qF 'https://github.com/acme/test-app/blob/$C_SHARED/ENG-1/$HEAD7/shared-light.png?raw=true' \"\$STUB_PR_BODY\" && ! grep -qF 'ENG-2/' \"\$STUB_PR_BODY\" && [ \$(grep -c 'orca full-screenshot' '$STUB_LOG') = 1 ]"

echo "--- reuse: a failed published screenshot lookup is named when capture then fails"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"fetchfail","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
export STUB_FAIL_FETCH_FILE="$T/log/fail-fetch"
echo 1 > "$STUB_FAIL_FETCH_FILE"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: lookup fail (ENG-1)" "$T/body-fail2" > "$T/log/pr-lookup-fail.out" 2>&1 || rc=$?
ok "lookup failure is named in the capture failure reason" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: screenshot failed for fetchfail-light: stub browser failed (published screenshot lookup failed))\\.\$' \"\$STUB_PR_BODY\""
rm -f "$STUB_FAIL_FETCH_FILE"

echo "--- reuse: none published, JSON error on stdout is reported"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"jfail","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
rc=0; STUB_ORCA_FAIL=1 STUB_ORCA_FAIL_MODE=json PR_SHOTS_RETRY_DELAY=0 "$B/pr-shots.sh" ENG-1 "$MANIFEST" --reuse > "$T/log/json-direct.out" 2>"$T/log/json-direct.err" || rc=$?
ok "JSON error: direct run exits 1" "[ $rc = 1 ]"
ok "JSON error: the first stderr line carries code and message" "head -n 1 '$T/log/json-direct.err' | grep -q 'page_not_found: no page open'"
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 STUB_ORCA_FAIL_MODE=json PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: json fail (ENG-1)" "$T/body-fail2" > "$T/log/pr-json-fail.out" 2>&1 || rc=$?
ok "JSON error: the PR body shows the reason and no branch link" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: screenshot failed for jfail-light: page_not_found: no page open)\\.\$' \"\$STUB_PR_BODY\" && ! grep -q 'branch link' \"\$STUB_PR_BODY\""

echo "--- reuse: stderr errors and a success without a picture file are reported"
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"serr","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
rc=0; STUB_ORCA_FAIL=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr-shots.sh" ENG-1 "$MANIFEST" --reuse > "$T/log/serr-direct.out" 2>"$T/log/serr-direct.err" || rc=$?
ok "stderr error: direct run exits 1 and reports stderr text" "[ $rc = 1 ] && head -n 1 '$T/log/serr-direct.err' | grep -q 'screenshot failed for serr-light: stub browser failed'"
rc=0; STUB_ORCA_NO_FILE=1 PR_SHOTS_RETRY_DELAY=0 "$B/pr-shots.sh" ENG-1 "$MANIFEST" --reuse > "$T/log/nofile-direct.out" 2>"$T/log/nofile-direct.err" || rc=$?
ok "exit 0 without a file: direct run exits 1 and says no picture file" "[ $rc = 1 ] && head -n 1 '$T/log/nofile-direct.err' | grep -q 'screenshot failed for serr-light: orca returned no picture file'"

echo "--- reuse: a direct run without --reuse captures again"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"fresh","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
"$B/pr-shots.sh" ENG-1 "$MANIFEST" > "$T/log/fresh-direct.out" 2>"$T/log/fresh-direct.err"
C_FRESH=$(asset_commit)
ok "the fresh setup run publishes its picture" "asset_files | grep -qx 'ENG-1/$HEAD7/fresh-light.png'"
: > "$STUB_LOG"
rc=0; "$B/pr-shots.sh" ENG-1 "$MANIFEST" > "$T/log/fresh-again.out" 2>"$T/log/fresh-again.err" || rc=$?
ok "a direct run without --reuse captures again despite published pictures" "[ $rc = 0 ] && [ \$(grep -c 'orca full-screenshot' '$STUB_LOG') = 1 ] && grep -qF 'https://github.com/acme/test-app/blob/$C_FRESH/ENG-1/$HEAD7/fresh-light.png?raw=true' '$T/log/fresh-again.out'"

echo "--- usage: an unknown third argument exits 2"
rc=0; "$B/pr-shots.sh" ENG-1 "$MANIFEST" --bogus > "$T/log/bad-arg.out" 2>"$T/log/bad-arg.err" || rc=$?
ok "an unknown third argument exits 2 with a usage line" "[ $rc = 2 ] && grep -qF 'usage: pr-shots.sh ISSUE MANIFEST [--reuse]' '$T/log/bad-arg.err'"

echo "--- reuse: the PR body cleans path, @name and backquote from the reason"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"clean","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 STUB_ORCA_FAIL_MODE=custom STUB_ORCA_FAIL_TEXT='failed on /private/secret/page.html for @alice with `tag`' PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: clean reason (ENG-1)" "$T/body-fail2" > "$T/log/pr-clean-reason.out" 2>&1 || rc=$?
ok "the body cleans path, @name and backquote from the reason" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: screenshot failed for clean-light: failed on a local path for alice with tag)\\.\$' \"\$STUB_PR_BODY\""
ok "the cleaned reason leaks no private path, @name or backquote" "! grep -qF '/private/secret' \"\$STUB_PR_BODY\" && ! grep -qF '@alice' \"\$STUB_PR_BODY\" && ! grep -qF '\`' \"\$STUB_PR_BODY\""

echo "--- reuse: the PR body cleans a backquoted path and bracket or comma path boundaries"
new_head
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"quoted","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 STUB_ORCA_FAIL_MODE=custom STUB_ORCA_FAIL_TEXT='cannot write `/private/secret/shot.png`' PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: quoted path (ENG-1)" "$T/body-fail2" > "$T/log/pr-quoted-path.out" 2>&1 || rc=$?
ok "the body cleans a backquoted path" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: screenshot failed for quoted-light: cannot write a local path)\\.\$' \"\$STUB_PR_BODY\" && ! grep -qF '/private/secret' \"\$STUB_PR_BODY\" && ! grep -qF '\`' \"\$STUB_PR_BODY\""
cat > "$MANIFEST" <<'EOF'
{"targets":[{"name":"bounds","target":"docs/assets/solo.light.svg","variant":"light"}]}
EOF
: > "$STUB_PR_BODY"; : > "$STUB_LOG"
rc=0; STUB_ORCA_FAIL=1 STUB_ORCA_FAIL_MODE=custom STUB_ORCA_FAIL_TEXT='[/private/secret/a.png] </private/secret/b.png> ,/private/secret/c.png' PR_SHOTS_RETRY_DELAY=0 "$B/pr.sh" ENG-1 "feat: path bounds (ENG-1)" "$T/body-fail2" > "$T/log/pr-path-bounds.out" 2>&1 || rc=$?
ok "the body cleans paths bounded by brackets, angle brackets and a comma" "[ $rc = 0 ] && grep -q '^Screenshots could not be made (pr-shots: screenshot failed for bounds-light: a local path a local path ,a local path)\\.\$' \"\$STUB_PR_BODY\" && ! grep -qF '/private/secret' \"\$STUB_PR_BODY\""

echo "--- policy validation and doctor"
V="$D/setup/validate-policy.sh"
jq '.prScreenshots="ui-only"' "$P" > "$T/valid-shots.json"
"$V" "$T/valid-shots.json" > "$T/log/v-shots" 2>&1; rc=$?
ok "validate-policy accepts prScreenshots ui-only" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/v-shots'"
jq '.prScreenshots="sometimes"' "$P" > "$T/bad-shots.json"
"$V" "$T/bad-shots.json" > "$T/log/v-bad-shots" 2>&1; rc=$?
ok "validate-policy rejects an unknown prScreenshots value" "[ $rc = 1 ] && grep -q 'FAIL  prScreenshots' '$T/log/v-bad-shots'"
jq '.repositories["Test App"].prScreenshots="weird"' "$P" > "$T/bad-repo-shots.json"
"$V" "$T/bad-repo-shots.json" > "$T/log/v-bad-repo-shots" 2>&1; rc=$?
ok "validate-policy rejects an unknown per-repository prScreenshots value" "[ $rc = 1 ] && grep -q 'FAIL  .*Test App.*: optional prScreenshots' '$T/log/v-bad-repo-shots'"
jq '.prScreenshots="always"' "$P" > "$T/doc-pol.json" && cp "$T/doc-pol.json" "$P"
"$D/setup/doctor.sh" --offline > "$T/log/doc" 2>&1 || true
ok "doctor shows the effective prScreenshots value" "grep -q '^      prScreenshots: always\$' '$T/log/doc'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
