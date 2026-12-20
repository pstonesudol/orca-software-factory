Run bin/finish.sh <KEY> <PR>: set Linear Done, comment the PR link, set the claim stage to done, back up uncommitted workspace files, remove the worktree and the local and remote branch factory/<KEY>, release locks. A failed backup or removal logs REMOVAL FAILED and labels the ticket needs-human; the ticket stays Done.

Verify the final state (PR merged, ticket Done) before reporting. Every comment ends with "Authored by AI" and has no em dashes.
