Before opening the PR, verify the worker claims yourself: git diff --stat origin/main...HEAD and git status. Compare against origin/main, never the stale local main.

Write the PR body to a file from the repo's .github/pull_request_template.md (every section filled, none left as TODO; last line "Authored by AI"). Open it with bin/pr.sh <KEY> "<type>: <summary> (<KEY>)" <bodyfile>. The repo enforces Conventional Commits on the title: never start it with the ticket key.

The factory pushes as the owner and cannot approve its own PR, so the review record is a PR comment posted by bin/review-comment.sh in the next stage.
