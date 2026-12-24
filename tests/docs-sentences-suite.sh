#!/bin/bash
# tests/docs-sentences-suite.sh [REPO_DIR]
# Checks that docs/PLAYBOOK.md, docs/GUIDE.md, docs/playbook/*.md and docs/guide/*.md hold
# one sentence per prose line and no prose line over 1500 characters, that the checker reports
# the file and line, that protected shapes are left alone, and that --write is idempotent.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-docs-sentences.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

SCRIPT="$D/scripts/one-sentence-per-line.sh"

echo "--- real docs"
rc=0
out="$(bash "$SCRIPT" --check "$D"/docs/PLAYBOOK.md "$D"/docs/GUIDE.md "$D"/docs/playbook/*.md "$D"/docs/guide/*.md 2>&1)" || rc=$?
ok "the playbook and guide keep one sentence per line under 1500 characters" "[ $rc = 0 ] && [ -z \"\$out\" ]"
[ -z "$out" ] || printf '%s\n' "$out"

echo "--- synthetic fixtures"
mkdir -p "$T/two" "$T/long" "$T/good" "$T/protected" "$T/idem"
printf 'First sentence. Second sentence.\n' > "$T/two/bad.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/two/bad.md" 2>&1)" || rc=$?
ok "a two-sentence prose line is reported with its file and line" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'bad.md:1:'"

awk 'BEGIN { for (i = 0; i < 1500; i++) printf "a"; print "." }' > "$T/long/long.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/long/long.md" 2>&1)" || rc=$?
ok "a prose line over 1500 characters is reported with its file, line and length" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'long.md:1:' && printf '%s\n' \"\$out\" | grep -q '1501'"

printf 'One sentence.\nAnother sentence.\n' > "$T/good/good.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/good/good.md" 2>&1)" || rc=$?
ok "a correct file passes" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- sentence shapes"
mkdir -p "$T/shapes"
printf 'See docs/guide/cost.md. It is short.\n' > "$T/shapes/slash.md"
printf '**Aliases drift.** Provider aliases point at the newest model.\n' > "$T/shapes/bold.md"
printf 'Worktrees share ports. e2e suites run under the lock.\n' > "$T/shapes/lower.md"
printf 'It exits 2. Exit 0 is fine.\n' > "$T/shapes/number.md"
printf 'Run the stages. 3 spec-validator checks the plan.\n' > "$T/shapes/step.md"
printf '(Note.) Next one.\n' > "$T/shapes/paren.md"
printf '<KEY> is the ticket. Second sentence.\n' > "$T/shapes/html.md"
printf 'First sentence.  Second sentence.\n' > "$T/shapes/multispace.md"
for name in slash bold lower number step paren html multispace; do
  rc=0
  out="$(bash "$SCRIPT" --check "$T/shapes/$name.md" 2>&1)" || rc=$?
  ok "a two-sentence line with the $name shape is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q '$name.md:1:'"
done
for name in slash bold lower number step paren html multispace; do
  bash "$SCRIPT" --write "$T/shapes/$name.md"
done
rc=0
out="$(bash "$SCRIPT" --check "$T"/shapes/*.md 2>&1)" || rc=$?
ok "the rewritten shape fixtures pass check" "[ $rc = 0 ] && [ -z \"\$out\" ]"
ok "a bold lead-in keeps its closing mark on the first line" "grep -qx '\*\*Aliases drift\.\*\*' '$T/shapes/bold.md'"
ok "a lowercase next sentence starts on its own line" "grep -qx 'e2e suites run under the lock.' '$T/shapes/lower.md'"
ok "a step-number sentence starts on its own line" "grep -qx '3 spec-validator checks the plan.' '$T/shapes/step.md'"
ok "a sentence ending inside parentheses keeps its closing mark on the first line" "grep -qx '(Note\.)' '$T/shapes/paren.md'"
ok "a line starting with a placeholder is checked as prose" "grep -qx '<KEY> is the ticket\.' '$T/shapes/html.md'"
ok "a later sentence after multiple spaces starts on its own line" "grep -qx 'Second sentence\.' '$T/shapes/multispace.md'"

cat > "$T/protected/protected.md" <<'EOF'
# Heading. Another sentence.

Abbreviation, e.g. This stays on one line.

Run `bin/run.sh <ISSUE> fix` and `echo one. Two` now.
Use ``printf "First. Second."`` here.

| a. B | c. D |
[ref]: https://example.com/a. B

```text
Two sentences. Right here.
```

> ```
> Two sentences. Right here.
> ```

~~~
Two sentences. Right here.
~~~

    Two sentences. Right here.

- First item.
  Indented continuation sentence.

- ```js
  const message = "First. Second.";
  ```
EOF
cp "$T/protected/protected.md" "$T/protected/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/protected/protected.md" 2>&1)" || rc=$?
bash "$SCRIPT" --write "$T/protected/protected.md"
ok "protected shapes pass check and write unchanged" "[ $rc = 0 ] && [ -z \"\$out\" ] && cmp -s '$T/protected/before.md' '$T/protected/protected.md'"

echo "--- nested lists and continuations"
mkdir -p "$T/nested" "$T/more" "$T/markers"
printf -- '- Parent.\n  - Child.\n    - Grandchild one. Grandchild two.\n' > "$T/nested/deep.md"
printf '10. Item.\n    Later one. Later two.\n' > "$T/nested/ten.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/nested/deep.md" 2>&1)" || rc=$?
ok "a nested list item line with two sentences is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'deep.md:3:'"
rc=0
out="$(bash "$SCRIPT" --check "$T/nested/ten.md" 2>&1)" || rc=$?
ok "a four-space continuation of a numbered item is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'ten.md:2:'"
bash "$SCRIPT" --write "$T/nested/deep.md" "$T/nested/ten.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/nested/deep.md" "$T/nested/ten.md" 2>&1)" || rc=$?
ok "the rewritten nested lists and continuations pass check" "[ $rc = 0 ] && [ -z \"\$out\" ]"
ok "a nested list continuation keeps the grandchild indentation" "grep -qx '      Grandchild two\.' '$T/nested/deep.md'"
ok "a four-space continuation of a numbered item stays in the item" "grep -qx '    Later two\.' '$T/nested/ten.md'"

echo "--- blockquote and list fences"
printf '> First sentence. Second sentence.\n' > "$T/more/quote.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/more/quote.md" 2>&1)" || rc=$?
ok "a blockquote prose line with two sentences is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'quote.md:1:'"
bash "$SCRIPT" --write "$T/more/quote.md"
ok "both blockquote sentences keep the quote prefix" "grep -qx '> First sentence\.' '$T/more/quote.md' && grep -qx '> Second sentence\.' '$T/more/quote.md'"

printf -- '- ```js\n  const message = "First. Second.";\n  ```\n- Later prose. More prose.\n' > "$T/more/listfence.md"
sed -n '1,3p' "$T/more/listfence.md" > "$T/more/before-fence.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/more/listfence.md" 2>&1)" || rc=$?
ok "a fence opened after a list marker is skipped and the prose after it is checked" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'listfence.md:4:'"
bash "$SCRIPT" --write "$T/more/listfence.md"
sed -n '1,3p' "$T/more/listfence.md" > "$T/more/after-fence.md"
ok "a fenced block opened after a list marker is left unchanged" "cmp -s '$T/more/before-fence.md' '$T/more/after-fence.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/more/listfence.md" 2>&1)" || rc=$?
ok "the prose after a list fence passes check after rewrite" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- marker-leading sentences"
printf 'Run the stages. 3. Then check. Also this. - not a list. Heading next. # tag.\n' > "$T/markers/markers.md"
bash "$SCRIPT" --write "$T/markers/markers.md"
ok "--write does not start a line with a list or heading marker" "! grep -qE '^([-*+]|[0-9]+[.)])[[:space:]]|^#' '$T/markers/markers.md'"
ok "--write does not start a line with a blockquote or table marker" "! grep -qE '^[>|]' '$T/markers/markers.md'"

cat > "$T/idem/idem.md" <<'EOF'
# Title

First sentence. Second sentence.
- Bullet one. Bullet two.
1. Numbered one. Numbered two.
EOF
before=$(tr -s '[:space:]' ' ' < "$T/idem/idem.md")
bash "$SCRIPT" --write "$T/idem/idem.md"
after=$(tr -s '[:space:]' ' ' < "$T/idem/idem.md")
same_words=0
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
[ "$before" = "$after" ] && same_words=1
ok "the rewriter changes only whitespace and list indentation" "[ \$same_words = 1 ]"
ok "a later bullet sentence keeps the item indentation" "grep -qx '  Bullet two.' '$T/idem/idem.md'"
ok "a later numbered sentence keeps the item indentation" "grep -qx '   Numbered two.' '$T/idem/idem.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/idem/idem.md" 2>&1)" || rc=$?
ok "the rewritten fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"
cp "$T/idem/idem.md" "$T/idem/once.md"
bash "$SCRIPT" --write "$T/idem/idem.md"
ok "--write is idempotent" "cmp -s '$T/idem/once.md' '$T/idem/idem.md'"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
