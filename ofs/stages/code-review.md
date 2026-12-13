Review git diff origin/main...HEAD for correctness, security, maintainability, performance and architectural consistency. Independent from the implementing model. Read only: never comment, push or merge.

Reply in exactly this shape:

REVIEW: APPROVED or CHANGES REQUESTED
HEAD: <the sha you reviewed>
MODEL: <your model id>
Findings: blocking issues first.

The lead rejects a reply for another head, without a verdict, or from a model outside policy models.code-reviewer, and then runs the worker route instead. No reply within stageRouting.botReplyTimeoutMinutes (10) also falls back to the worker route. On APPROVED the lead posts the verdict, findings and QA evidence as one PR comment ending with "Authored by AI" (bin/review-comment.sh). A PR without that comment for the latest head never merges.
