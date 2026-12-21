Review git diff origin/main...HEAD for correctness, security, maintainability, performance and architectural consistency. Independent from the implementing model. Read only: never comment, push or merge.

Reply in exactly this shape:

REVIEW: APPROVED or CHANGES REQUESTED
HEAD: <the sha you reviewed>
MODEL: <your model id>
Findings: blocking issues first.

The lead rejects a reply for another head, without a verdict, or from a model outside policy models.code-reviewer, and then runs the worker route instead. No reply within stageRouting.botReplyTimeoutMinutes (3 to 30, default 10) also falls back to the worker route. A late reply for the current head that arrives while the fallback worker reviewer is still live is accepted, the worker is stopped and the verdict is posted as usual; a late reply is ignored once the worker review has been posted for the current head or when no review worker is live. On APPROVED the lead posts the verdict, findings and QA evidence as one PR comment ending with "Authored by AI" (bin/review-comment.sh). A PR without that comment for the latest head never merges.
