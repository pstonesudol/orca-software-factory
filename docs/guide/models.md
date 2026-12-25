# Guide: models

## Model roster

`models.<role>` in the policy is an ordered list per role: first choice, then the failover used on failure, rate limit or timeout.
Only ids from providers you allow in the policy are used; check every OpenCode id against `opencode models` after any change, and check a `claude/<model>` entry against the Claude Code models Orca offers, since it runs in Claude Code rather than OpenCode.
`ideas.models.design` follows the Architect list and `ideas.models.criteria` the Spec Validator list.
A trial model can be marked in `modelNotes` with how it will be judged.
The bots' own model settings (Orca UI) are separate from this list and should match it.

A policy entry written as `claude/<model>` starts that stage worker in Claude Code itself with `--agent claude --model <model>` (the `claude/` prefix is stripped); every other model id starts through OpenCode with `--agent opencode --model <id>`.
The OpenCode Claude plugin does not offer the Claude 5.6 models, which is why code review can run `claude/claude-sonnet-5-6` first and `claude/claude-opus-5-6` second this way.
When the model asked for is the first entry of `models.<role>` and fails to start with a clear error, `bin/run.sh` tries the remaining entries in order and logs one line per failed model with its reason; any other explicit model is tried once.
An unknown or timed out start result is logged and no other model is started.
`ideas.models` and `bin/score-pr.sh` stay on OpenCode and do not accept the `claude/` form.
Allowing standalone Claude Code for a role means removing or narrowing that provider's entry in `forbiddenProviders`; no script enforces `forbiddenProviders`, it is documentation only.
