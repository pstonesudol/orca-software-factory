#!/bin/bash
# tests/docs-sentences-suite.sh [REPO_DIR]
# Checks that docs/PLAYBOOK.md, docs/GUIDE.md, docs/playbook/*.md and docs/guide/*.md hold
# one sentence per prose line and no prose line over 1500 characters, that the checker reports
# the file and line, that protected shapes are left alone, and that --write is idempotent.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
D=$(cd "$D" && pwd)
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

echo "--- tables without outer pipes"
mkdir -p "$T/tables"
printf 'Head one. Two | Head two. More\n--- | ---\nRow one. Two | Row two. More\n\nAfter table one. After table two.\n' > "$T/tables/nopipe.md"
sed -n '1,3p' "$T/tables/nopipe.md" > "$T/tables/before-table.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/tables/nopipe.md" 2>&1)" || rc=$?
ok "a table without leading pipes is left out of check and prose after it is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'nopipe.md:5:' && ! printf '%s\n' \"\$out\" | grep -q 'nopipe.md:3:'"
bash "$SCRIPT" --write "$T/tables/nopipe.md"
sed -n '1,3p' "$T/tables/nopipe.md" > "$T/tables/after-table.md"
ok "a table without leading pipes is unchanged by write" "cmp -s '$T/tables/before-table.md' '$T/tables/after-table.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/tables/nopipe.md" 2>&1)" || rc=$?
ok "the rewritten table fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- quoted tables without outer pipes"
mkdir -p "$T/quotetable"
printf '> Name | Description\n> --- | ---\n> One | First sentence. Second sentence.\n\nAfter one. After two.\n' > "$T/quotetable/table.md"
sed -n '1,3p' "$T/quotetable/table.md" > "$T/quotetable/before-table.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotetable/table.md" 2>&1)" || rc=$?
ok "a blockquoted table without outer pipes protects its body rows and later prose is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'table.md:5:' && ! printf '%s\n' \"\$out\" | grep -q 'table.md:3:'"
bash "$SCRIPT" --write "$T/quotetable/table.md"
sed -n '1,3p' "$T/quotetable/table.md" > "$T/quotetable/after-table.md"
ok "a blockquoted table without outer pipes is unchanged by write" "cmp -s '$T/quotetable/before-table.md' '$T/quotetable/after-table.md' && grep -qx 'After two\.' '$T/quotetable/table.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotetable/table.md" 2>&1)" || rc=$?
ok "the rewritten quoted table fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- heading levels"
mkdir -p "$T/headings"
printf 'Alpha. ## two\nAlpha. ### three\nAlpha. #### four\nAlpha. ##### five\nAlpha. ###### six\n' > "$T/headings/levels.md"
cp "$T/headings/levels.md" "$T/headings/before.md"
bash "$SCRIPT" --write "$T/headings/levels.md"
ok "a sentence split does not create a level 2 to 6 heading" "cmp -s '$T/headings/before.md' '$T/headings/levels.md' && ! grep -qE '^#{2,6}[[:space:]]' '$T/headings/levels.md'"

echo "--- indented code in list items"
mkdir -p "$T/listcode"
printf -- '- item\n\n      x = "a. B";\n' > "$T/listcode/code.md"
cp "$T/listcode/code.md" "$T/listcode/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listcode/code.md" 2>&1)" || rc=$?
bash "$SCRIPT" --write "$T/listcode/code.md"
ok "an indented code block inside a list item passes check and write unchanged" "[ $rc = 0 ] && [ -z \"\$out\" ] && cmp -s '$T/listcode/before.md' '$T/listcode/code.md'"
printf -- '- item\n\n  First continuation. Second continuation.\n' > "$T/listcode/prose.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listcode/prose.md" 2>&1)" || rc=$?
ok "a prose continuation inside a list item is still reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'prose.md:3:'"
bash "$SCRIPT" --write "$T/listcode/prose.md"
ok "a prose continuation inside a list item is split with its indentation" "grep -qx '  First continuation\.' '$T/listcode/prose.md' && grep -qx '  Second continuation\.' '$T/listcode/prose.md'"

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

echo "--- fenced code inside a blockquote"
mkdir -p "$T/quotefence"
printf '> ```sh\n> echo hello\n\nAfter one. After two.\n' > "$T/quotefence/quote.md"
sed -n '1,3p' "$T/quotefence/quote.md" > "$T/quotefence/before-quote.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotefence/quote.md" 2>&1)" || rc=$?
ok "a blockquote fence ends with its blockquote and prose after it is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'quote.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'quote.md:2:'"
bash "$SCRIPT" --write "$T/quotefence/quote.md"
sed -n '1,3p' "$T/quotefence/quote.md" > "$T/quotefence/after-quote.md"
ok "a blockquote fence closed by its blockquote is unchanged by write" "cmp -s '$T/quotefence/before-quote.md' '$T/quotefence/after-quote.md' && grep -qx 'After two\.' '$T/quotefence/quote.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotefence/quote.md" 2>&1)" || rc=$?
ok "the rewritten blockquote fence fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- list fences relative to their container"
mkdir -p "$T/listfence" "$T/htmlpre"
printf '10. ```sh\n    echo hi. More.\n    ```\nAfter one. After two.\n' > "$T/listfence/ten.md"
sed -n '1,3p' "$T/listfence/ten.md" > "$T/listfence/before-ten.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/ten.md" 2>&1)" || rc=$?
ok "a 10. list fence closes on its four-space fence and prose after it is checked" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'ten.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'ten.md:2:'"
bash "$SCRIPT" --write "$T/listfence/ten.md"
sed -n '1,3p' "$T/listfence/ten.md" > "$T/listfence/after-ten.md"
ok "the four-space closing fence stays inside the numbered item" "cmp -s '$T/listfence/before-ten.md' '$T/listfence/after-ten.md' && grep -qx 'After two\.' '$T/listfence/ten.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/ten.md" 2>&1)" || rc=$?
ok "the rewritten 10. list fence fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf -- '- Parent.\n  - Child.\n    ```js\n    const message = "First. Second.";\n    ```\nAfter one. After two.\n' > "$T/listfence/nested.md"
sed -n '1,5p' "$T/listfence/nested.md" > "$T/listfence/before-nested.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/nested.md" 2>&1)" || rc=$?
ok "a nested-list fence on a four-space continuation line closes and prose after it is checked" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'nested.md:6:' && ! printf '%s\n' \"\$out\" | grep -q 'nested.md:4:'"
bash "$SCRIPT" --write "$T/listfence/nested.md"
sed -n '1,5p' "$T/listfence/nested.md" > "$T/listfence/after-nested.md"
ok "the nested-list fence on a four-space continuation line is left unchanged" "cmp -s '$T/listfence/before-nested.md' '$T/listfence/after-nested.md' && grep -qx 'After two\.' '$T/listfence/nested.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/nested.md" 2>&1)" || rc=$?
ok "the rewritten nested-list fence fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- unclosed fences inside a list item"
printf -- '- ```sh\n  echo hi\n\nAfter one. After two.\n' > "$T/listfence/unclosed.md"
sed -n '1,3p' "$T/listfence/unclosed.md" > "$T/listfence/before-unclosed.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/unclosed.md" 2>&1)" || rc=$?
ok "a list fence ended by leaving its list stops at the unindented prose" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'unclosed.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'unclosed.md:2:'"
bash "$SCRIPT" --write "$T/listfence/unclosed.md"
sed -n '1,3p' "$T/listfence/unclosed.md" > "$T/listfence/after-unclosed.md"
ok "an unclosed list fence is unchanged by write and the prose after it is split" "cmp -s '$T/listfence/before-unclosed.md' '$T/listfence/after-unclosed.md' && grep -qx 'After one\.' '$T/listfence/unclosed.md' && grep -qx 'After two\.' '$T/listfence/unclosed.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfence/unclosed.md" 2>&1)" || rc=$?
ok "the rewritten unclosed list fence fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- literal fences inside a top-level fence"
mkdir -p "$T/topfence"
printf '```markdown\n- ```\n  const message = "First. Second.";\n```\nAfter one. After two.\n' > "$T/topfence/literal.md"
sed -n '1,4p' "$T/topfence/literal.md" > "$T/topfence/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/topfence/literal.md" 2>&1)" || rc=$?
ok "a literal list fence inside a top-level fence does not close it and prose after it is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'literal.md:5:' && ! printf '%s\n' \"\$out\" | grep -q 'literal.md:3:'"
bash "$SCRIPT" --write "$T/topfence/literal.md"
sed -n '1,4p' "$T/topfence/literal.md" > "$T/topfence/after.md"
ok "the literal fence and JavaScript string in the top-level fence are unchanged by write" "cmp -s '$T/topfence/before.md' '$T/topfence/after.md' && grep -qx 'After two\.' '$T/topfence/literal.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/topfence/literal.md" 2>&1)" || rc=$?
ok "the rewritten top-level fence fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- raw HTML code blocks"
printf '<pre>\nFirst. Second.\n</pre>\nAfter one. After two.\n' > "$T/htmlpre/pre.md"
sed -n '1,3p' "$T/htmlpre/pre.md" > "$T/htmlpre/before-pre.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/htmlpre/pre.md" 2>&1)" || rc=$?
ok "a multi-line pre block keeps its contents out of check and prose after it is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'pre.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'pre.md:2:'"
bash "$SCRIPT" --write "$T/htmlpre/pre.md"
sed -n '1,3p' "$T/htmlpre/pre.md" > "$T/htmlpre/after-pre.md"
ok "a multi-line pre block is unchanged by write" "cmp -s '$T/htmlpre/before-pre.md' '$T/htmlpre/after-pre.md' && grep -qx 'After two\.' '$T/htmlpre/pre.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/htmlpre/pre.md" 2>&1)" || rc=$?
ok "the rewritten pre block fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- multiline HTML comments"
mkdir -p "$T/comment"
printf '<!--\n```sh\n-->\nAfter one. After two.\n' > "$T/comment/comment.md"
sed -n '1,3p' "$T/comment/comment.md" > "$T/comment/before-comment.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/comment/comment.md" 2>&1)" || rc=$?
ok "a fence inside a multiline HTML comment does not exempt later prose" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'comment.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'comment.md:2:'"
bash "$SCRIPT" --write "$T/comment/comment.md"
sed -n '1,3p' "$T/comment/comment.md" > "$T/comment/after-comment.md"
ok "a multiline HTML comment is unchanged by write" "cmp -s '$T/comment/before-comment.md' '$T/comment/after-comment.md' && grep -qx 'After two\.' '$T/comment/comment.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/comment/comment.md" 2>&1)" || rc=$?
ok "the rewritten multiline HTML comment fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- HTML comment openers outside code"
mkdir -p "$T/commentcode"
printf 'Use `<!--` to begin an HTML comment.\n\nLater one. Later two.\n' > "$T/commentcode/inline.md"
head -n 1 "$T/commentcode/inline.md" > "$T/commentcode/first-inline.txt"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/inline.md" 2>&1)" || rc=$?
ok "a comment opener inside a code span does not start comment state" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'inline.md:3:' && ! printf '%s\n' \"\$out\" | grep -q 'inline.md:1:'"
bash "$SCRIPT" --write "$T/commentcode/inline.md"
ok "a code span comment opener is unchanged by write and later prose is split" "head -n 1 '$T/commentcode/inline.md' | cmp -s - '$T/commentcode/first-inline.txt' && grep -qx 'Later one\.' '$T/commentcode/inline.md' && grep -qx 'Later two\.' '$T/commentcode/inline.md'"

printf '    echo "<!--"\n\nLater one. Later two.\n' > "$T/commentcode/code.md"
head -n 1 "$T/commentcode/code.md" > "$T/commentcode/first-code.txt"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/code.md" 2>&1)" || rc=$?
ok "a comment opener inside an indented code block does not start comment state" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'code.md:3:' && ! printf '%s\n' \"\$out\" | grep -q 'code.md:1:'"
bash "$SCRIPT" --write "$T/commentcode/code.md"
ok "an indented code comment opener is unchanged by write and later prose is split" "head -n 1 '$T/commentcode/code.md' | cmp -s - '$T/commentcode/first-code.txt' && grep -qx 'Later one\.' '$T/commentcode/code.md' && grep -qx 'Later two\.' '$T/commentcode/code.md'"

printf '<!-- note --> After one. After two.\n' > "$T/commentcode/single.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/single.md" 2>&1)" || rc=$?
ok "a single-line HTML comment does not exempt text after its closing marker" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'single.md:1:'"
bash "$SCRIPT" --write "$T/commentcode/single.md"
ok "text after a single-line HTML comment is split onto its own line" "grep -qx '<!-- note --> After one\.' '$T/commentcode/single.md' && grep -qx 'After two\.' '$T/commentcode/single.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/single.md" 2>&1)" || rc=$?
ok "the rewritten single-line HTML comment fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf '<!-- note -->\n' > "$T/commentcode/alone.md"
cp "$T/commentcode/alone.md" "$T/commentcode/before-alone.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/alone.md" 2>&1)" || rc=$?
bash "$SCRIPT" --write "$T/commentcode/alone.md"
ok "a single-line HTML comment alone passes check and write unchanged" "[ $rc = 0 ] && [ -z \"\$out\" ] && cmp -s '$T/commentcode/before-alone.md' '$T/commentcode/alone.md'"

printf '<!-- note\nmore --> After one. After two.\n' > "$T/commentcode/closing.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/closing.md" 2>&1)" || rc=$?
ok "text after the line that closes a multiline HTML comment is checked as prose" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'closing.md:2:'"
bash "$SCRIPT" --write "$T/commentcode/closing.md"
ok "text after a multiline HTML comment closing marker is split onto its own line" "grep -qx 'more --> After one\.' '$T/commentcode/closing.md' && grep -qx 'After two\.' '$T/commentcode/closing.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/closing.md" 2>&1)" || rc=$?
ok "the rewritten multiline closing comment fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf 'Text <!-- note\nmore --> After one. After two.\n' > "$T/commentcode/notopener.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/commentcode/notopener.md" 2>&1)" || rc=$?
ok "a comment opener after text does not start comment state and the closing line is checked" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'notopener.md:2:'"

echo "--- quoted list context"
mkdir -p "$T/quotelist"
printf -- '> - quoted item\n\n    printf "First. Second."\n' > "$T/quotelist/code.md"
cp "$T/quotelist/code.md" "$T/quotelist/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotelist/code.md" 2>&1)" || rc=$?
bash "$SCRIPT" --write "$T/quotelist/code.md"
ok "a top-level indented code block after a quoted list passes check and write unchanged" "[ $rc = 0 ] && [ -z \"\$out\" ] && cmp -s '$T/quotelist/before.md' '$T/quotelist/code.md'"

echo "--- tab-indented literal fence line"
mkdir -p "$T/tabfence"
printf '```\ncode\n\t```\nStill inside. Two sentences.\n```\nAfter one. After two.\n' > "$T/tabfence/fence.md"
sed -n '1,5p' "$T/tabfence/fence.md" > "$T/tabfence/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/tabfence/fence.md" 2>&1)" || rc=$?
ok "a tab-indented fence line is literal code and not a closing fence" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'fence.md:6:' && ! printf '%s\n' \"\$out\" | grep -q 'fence.md:4:'"
bash "$SCRIPT" --write "$T/tabfence/fence.md"
sed -n '1,5p' "$T/tabfence/fence.md" > "$T/tabfence/after.md"
ok "a tab-indented fence line stays inside the fence after write" "cmp -s '$T/tabfence/before.md' '$T/tabfence/after.md' && grep -qx 'After two\.' '$T/tabfence/fence.md'"

echo "--- relative filenames with equals signs"
mkdir -p "$T/filename"
printf 'First sentence. Second sentence.\n' > "$T/filename/draft=notes.md"
rc=0
out="$(cd "$T/filename" && bash "$SCRIPT" --check "draft=notes.md" 2>&1)" || rc=$?
ok "a relative filename with an equals sign is checked as a file" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'draft=notes\.md:1:'"
(cd "$T/filename" && bash "$SCRIPT" --write "draft=notes.md")
rc=0
out="$(cd "$T/filename" && bash "$SCRIPT" --check "draft=notes.md" 2>&1)" || rc=$?
ok "a relative filename with an equals sign is rewritten by write" "[ $rc = 0 ] && [ -z \"\$out\" ] && grep -qx 'Second sentence\.' '$T/filename/draft=notes.md'"

echo "--- blockquote after a table"
mkdir -p "$T/tablequote"
printf 'A | b\n--- | ---\n> Quote one. Quote | two.\n' > "$T/tablequote/quote.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/tablequote/quote.md" 2>&1)" || rc=$?
ok "a blockquote after a table is checked as prose, not more table rows" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'quote.md:3:' && ! printf '%s\n' \"\$out\" | grep -q 'quote.md:1:'"
bash "$SCRIPT" --write "$T/tablequote/quote.md"
ok "the blockquote sentences after a table are split with quote prefixes" "grep -qx '> Quote one\.' '$T/tablequote/quote.md' && grep -qx '> Quote | two\.' '$T/tablequote/quote.md'"

echo "--- lazy indented paragraph continuation"
mkdir -p "$T/lazy"
printf 'Para one.\n    lazy one. Lazy two.\n' > "$T/lazy/lazy.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/lazy/lazy.md" 2>&1)" || rc=$?
ok "a four-space paragraph continuation outside a list is checked as prose" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'lazy.md:2:'"
bash "$SCRIPT" --write "$T/lazy/lazy.md"
ok "a four-space paragraph continuation keeps its indentation when split" "grep -qx '    lazy one\.' '$T/lazy/lazy.md' && grep -qx '    Lazy two\.' '$T/lazy/lazy.md'"

echo "--- pre block opened on a list marker line"
mkdir -p "$T/listpre"
printf -- '- <pre>\nFirst. Second.\n</pre>\nAfter one. After two.\n' > "$T/listpre/pre.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listpre/pre.md" 2>&1)" || rc=$?
ok "a pre element opened on a list marker line protects its contents" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'pre.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'pre.md:2:'"
bash "$SCRIPT" --write "$T/listpre/pre.md"
ok "a pre element on a list marker line is unchanged by write" "grep -qx -- '- <pre>' '$T/listpre/pre.md' && grep -qx 'First\. Second\.' '$T/listpre/pre.md' && grep -qx 'After two\.' '$T/listpre/pre.md'"

echo "--- fence inside a blockquote in a list item"
mkdir -p "$T/listquote"
printf -- '- > ```\n  > code. More code.\n  > ```\n\nOne here. Two here.\n' > "$T/listquote/fence.md"
sed -n '1,3p' "$T/listquote/fence.md" > "$T/listquote/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listquote/fence.md" 2>&1)" || rc=$?
ok "a fence opened after a list marker and blockquote protects its code and prose after it is checked" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'fence.md:5:' && ! printf '%s\n' \"\$out\" | grep -q 'fence.md:2:'"
bash "$SCRIPT" --write "$T/listquote/fence.md"
sed -n '1,3p' "$T/listquote/fence.md" > "$T/listquote/after.md"
ok "a list blockquote fence is unchanged by write and later prose is split" "cmp -s '$T/listquote/before.md' '$T/listquote/after.md' && grep -qx 'One here\.' '$T/listquote/fence.md' && grep -qx 'Two here\.' '$T/listquote/fence.md'"

echo "--- quoted code line inside a list item fence"
mkdir -p "$T/listfencequote"
printf -- '- item\n\n  ```md\n  > quoted. Second.\n  const a = "One. Two.";\n  ```\n\nAfter one. After two.\n' > "$T/listfencequote/code.md"
sed -n '1,6p' "$T/listfencequote/code.md" > "$T/listfencequote/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/listfencequote/code.md" 2>&1)" || rc=$?
ok "a quoted code line inside a list item fence does not end the fence" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'code.md:8:' && ! printf '%s\n' \"\$out\" | grep -q 'code.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'code.md:5:'"
bash "$SCRIPT" --write "$T/listfencequote/code.md"
sed -n '1,6p' "$T/listfencequote/code.md" > "$T/listfencequote/after.md"
ok "a list item fence with a quoted code line is unchanged by write" "cmp -s '$T/listfencequote/before.md' '$T/listfencequote/after.md' && grep -qx 'After two\.' '$T/listfencequote/code.md'"

echo "--- inline code spans wrapped across lines"
mkdir -p "$T/spans"
printf 'See `foo\nbar` now. Second one. Third `x`.\n' > "$T/spans/span.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/span.md" 2>&1)" || rc=$?
ok "a code span wrapped across lines protects the first line and checks the second" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'span.md:2:' && ! printf '%s\n' \"\$out\" | grep -q 'span.md:1:'"
bash "$SCRIPT" --write "$T/spans/span.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/span.md" 2>&1)" || rc=$?
ok "the wrapped code span fixture passes check after write" "[ $rc = 0 ] && [ -z \"\$out\" ] && grep -qx 'bar\` now\.' '$T/spans/span.md' && grep -qx 'Second one\.' '$T/spans/span.md' && grep -qx 'Third \`x\`\.' '$T/spans/span.md'"
printf 'See `foo\nbar <!-- baz` now. Second here.\n' > "$T/spans/comment.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/comment.md" 2>&1)" || rc=$?
ok "a comment marker on a continuation line inside a wrapped code span is still code" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'comment.md:2:'"

printf 'See `foo\n#12 bar` now. Second one.\n' > "$T/spans/hashspan.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/hashspan.md" 2>&1)" || rc=$?
ok "a hash-starting continuation line inside a wrapped code span is not a heading" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'hashspan.md:2:' && ! printf '%s\n' \"\$out\" | grep -q 'hashspan.md:1:'"
bash "$SCRIPT" --write "$T/spans/hashspan.md"
ok "a hash-starting continuation line is split after its closing backtick" "grep -qx '#12 bar\` now\.' '$T/spans/hashspan.md' && grep -qx 'Second one\.' '$T/spans/hashspan.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/hashspan.md" 2>&1)" || rc=$?
ok "the rewritten hash-starting wrapped span fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf 'See `foo\n| bar` now. Second one.\n' > "$T/spans/pipespan.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/pipespan.md" 2>&1)" || rc=$?
ok "a pipe-starting continuation line inside a wrapped code span is not a table row" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'pipespan.md:2:' && ! printf '%s\n' \"\$out\" | grep -q 'pipespan.md:1:'"
bash "$SCRIPT" --write "$T/spans/pipespan.md"
ok "a pipe-starting continuation line is split after its closing backtick" "grep -qx '| bar\` now\.' '$T/spans/pipespan.md' && grep -qx 'Second one\.' '$T/spans/pipespan.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/pipespan.md" 2>&1)" || rc=$?
ok "the rewritten pipe-starting wrapped span fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf 'A literal ` character. Next sentence.\nStill prose. Another sentence.\n' > "$T/spans/unmatched.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/unmatched.md" 2>&1)" || rc=$?
ok "an unmatched backtick does not suppress sentence breaks on its line or the next" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'unmatched.md:1:' && printf '%s\n' \"\$out\" | grep -q 'unmatched.md:2:'"
bash "$SCRIPT" --write "$T/spans/unmatched.md"
ok "lines after an unmatched backtick are split onto their own lines" "grep -qx 'A literal \` character\.' '$T/spans/unmatched.md' && grep -qx 'Next sentence\.' '$T/spans/unmatched.md' && grep -qx 'Still prose\.' '$T/spans/unmatched.md' && grep -qx 'Another sentence\.' '$T/spans/unmatched.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/unmatched.md" 2>&1)" || rc=$?
ok "the rewritten unmatched backtick fixture passes check" "[ $rc = 0 ] && [ -z \"\$out\" ]"

echo "--- escaped backticks and paragraph boundaries"
printf 'Use \\` for a literal backtick. Next sentence.\n' > "$T/spans/escaped.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/escaped.md" 2>&1)" || rc=$?
ok "an escaped backtick does not open a code span" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'escaped.md:1:'"
bash "$SCRIPT" --write "$T/spans/escaped.md"
ok "an escaped backtick line is split at the sentence break" "grep -Fxq 'Use \\\` for a literal backtick.' '$T/spans/escaped.md' && grep -qx 'Next sentence\\.' '$T/spans/escaped.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/escaped.md" 2>&1)" || rc=$?
ok "the escaped backtick fixture passes check after write" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf 'First one\\. Second one.\nWow\\! Next one.\nReally\\? Last one.\n' > "$T/spans/escapedpunct.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/escapedpunct.md" 2>&1)" || rc=$?
ok "escaped sentence-ending punctuation still marks a sentence boundary" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'escapedpunct.md:1:' && printf '%s\n' \"\$out\" | grep -q 'escapedpunct.md:2:' && printf '%s\n' \"\$out\" | grep -q 'escapedpunct.md:3:'"
bash "$SCRIPT" --write "$T/spans/escapedpunct.md"
ok "escaped sentence-ending punctuation stays on the sentence line when split" "grep -Fxq 'First one\\.' '$T/spans/escapedpunct.md' && grep -Fxq 'Wow\\!' '$T/spans/escapedpunct.md' && grep -Fxq 'Really\\?' '$T/spans/escapedpunct.md'"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/escapedpunct.md" 2>&1)" || rc=$?
ok "the escaped punctuation fixture passes check after write" "[ $rc = 0 ] && [ -z \"\$out\" ]"

printf 'A stray ` tick here\n```sh\n\necho "One. Two."\n```\nAfter one. After two.\n' > "$T/spans/strayfence.md"
sed -n '1,5p' "$T/spans/strayfence.md" > "$T/spans/before-strayfence.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/strayfence.md" 2>&1)" || rc=$?
ok "a stray backtick does not disable fence detection and prose after the fence is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'strayfence.md:6:' && ! printf '%s\n' \"\$out\" | grep -q 'strayfence.md:4:'"
bash "$SCRIPT" --write "$T/spans/strayfence.md"
sed -n '1,5p' "$T/spans/strayfence.md" > "$T/spans/after-strayfence.md"
ok "the stray backtick fence fixture stays unchanged inside the fence" "cmp -s '$T/spans/before-strayfence.md' '$T/spans/after-strayfence.md' && grep -qx 'After two\.' '$T/spans/strayfence.md'"

printf 'A stray ` tick here\n# Head\nOne. Two.\n' > "$T/spans/strayheading.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/strayheading.md" 2>&1)" || rc=$?
ok "a stray backtick does not disable heading detection and the next prose line is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'strayheading.md:3:' && ! printf '%s\n' \"\$out\" | grep -q 'strayheading.md:1:'"

printf 'A stray ` tick here\n<!-- note\n-->\nOne. Two.\n' > "$T/spans/straycomment.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/spans/straycomment.md" 2>&1)" || rc=$?
ok "a stray backtick does not disable comment detection and prose after the comment is reported" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'straycomment.md:4:' && ! printf '%s\n' \"\$out\" | grep -q 'straycomment.md:2:'"

echo "--- blockquote list fence indentation"
mkdir -p "$T/quotelistfence"
printf '> - ```sh\n>   printf "First. Second."\n>   ```\n\nAfter one. After two.\n' > "$T/quotelistfence/fence.md"
sed -n '1,3p' "$T/quotelistfence/fence.md" > "$T/quotelistfence/before.md"
rc=0
out="$(bash "$SCRIPT" --check "$T/quotelistfence/fence.md" 2>&1)" || rc=$?
ok "a quoted list fence keeps its quoted code line inside the fence" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'fence.md:5:' && ! printf '%s\n' \"\$out\" | grep -q 'fence.md:2:'"
bash "$SCRIPT" --write "$T/quotelistfence/fence.md"
sed -n '1,3p' "$T/quotelistfence/fence.md" > "$T/quotelistfence/after.md"
ok "a quoted list fence is unchanged by write and later prose is split" "cmp -s '$T/quotelistfence/before.md' '$T/quotelistfence/after.md' && grep -qx 'After two\.' '$T/quotelistfence/fence.md'"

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
