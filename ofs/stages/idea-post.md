Assemble for a non-engineer: tmp/<KEY>-spec.md = Problem, Options and recommendation, Risks, Acceptance criteria, Gaps and open questions (apply the split check). tmp/<KEY>-split.md = the checklist lines only.

Run bin/idea-post.sh <KEY> tmp/<KEY>-spec.md tmp/<KEY>-split.md. It posts the spec comment and the split checklist comment, swaps idea for spec-ready and releases the claim. Stop there: no child tickets yet. The gate approve_split waits for the owner to add the Linear label approve-split.
