# Guide: scoring

## Scoring (phase 1, advisory)

`bin/score-pr.sh <PR>` scores one factory PR against the rubrics in `ofs/scorers/` (install them at `~/.orca/software-factory/scorers/`).
Scores are advisory, judged by a different model family than the builder, and not yet benchmarked.
A judge must be from a different known family than the builder and never from a provider in `forbiddenProviders`.
The allowed judges come from `scoring.judgeModels` when that list is present; when it is absent, the values in `scoring.judgeFor` are allowed, or the script's built-in defaults when neither `scoring.families` nor `scoring.judgeFor` is set.
The built-in families recognise `claude-agent/`, `claude/` and bare `claude-` model ids as the `claude` family, and `opencode-go/deepseek*` and `deepseek*` ids as the `deepseek` family.
The Developer, QA Validator and Architect models are read from the ticket's claim record first (`devModel`, `qaModel`, `architectModel`) and from `logs/factory.jsonl` second, so a rewritten log no longer loses a score.
An unknown model is still reported as a failure and no family is ever guessed.
A judge is never required to be listed in `models.spec-validator`.
The script only reads GitHub and Linear and writes `logs/scores.jsonl`.
Scoring is no longer manual only: when `scoring.enabled` is true and the repository's policy key is in `scoring.repositories`, `bin/finish.sh` starts the scorer in the background after the ticket is Done.
`scoring.combineSessions` is off by default, and only a JSON `true` turns it on; absent or any other value means separate sessions.
When it is on, `bin/score-pr.sh` sends `scope-adherence` and `test-and-migration-quality` to one judge session with one copy of the evidence, while each score is still stored on its own line with its own label and evidence.
`review-quality` and every other rubric keep their own session, and every score still passes the different-family check before any session starts.
The two scores are combined only when both need a score, both pass their checks, and their builder model and judge model are identical.
A missing, invalid or cut-off score is repeated once in its own session in the same run, and only that score is repeated.
If the repeat also fails, the failure is recorded exactly as a single-score failure is today.
The scorer lock is refreshed before every judge session.
Rollback is setting `scoring.combineSessions` back to `false`, which restores separate sessions.
Every score line names the repository in a `repo` field.
A per-repository, per-PR lock and a per-rubric check of `scores.jsonl` keep a repeated finish from scoring the same rubric twice on a PR, while a later run can still fill in a missing rubric.
If one scorer has no usable judge, that scorer is recorded as failed with its reason in `logs/factory.jsonl` and writes no score line, while the other scorers still run.
A failing or stopped scorer is logged to `logs/factory.jsonl` (and its output goes to `logs/score-pr.log`) and changes no merge result, ticket, label or pull request.
SIGTERM always stops the scorer.
SIGINT stops the scorer only when the parent did not start it with SIGINT ignored.
The health sweep runs `bin/score-failures.sh` and reports every merged pull request whose scoring failed, with the reason, once per pull request; the health precheck wakes for a new failure and stays quiet for one already reported.
There is still no scheduled scorer sweep, and old pull requests are not scored automatically.

Scoring a missed pull request by hand: run `bin/score-pr.sh <PR>` on the merged pull request.
Add `--only <scorer-slug>` to score a single rubric, and `--builder-model <model-id>` when the factory log has no builder model on record (for example a pull request the factory did not build).
`--dry` prints the plan and starts no judge.
A manual run appends to `logs/scores.jsonl` exactly like a background run and does not change the pull request, ticket or merge result.

## Trial mode and the manual comparison

`bin/score-pr.sh <PR> --trial combined` or `--trial separate` overrides the switch for one run and scores only `scope-adherence` and `test-and-migration-quality`.
Trial mode writes to and checks duplicates against `logs/score-trial-<mode>.jsonl`, never reads or writes `logs/scores.jsonl`, and logs failures and stops as `score_trial_failed` so `bin/score-failures.sh` and the health sweep ignore them.
`log_worker` still runs, so `bin/usage.sh` counts the cost.
`--trial` works with `--dry` and `--builder-model`, and a missing or invalid mode prints usage and exits 1 before any forge or Orca call.
The ten pull request comparison is a manual step outside the code change, and the switch stays off until the owner has seen the differences.
1. Agree the ten merged pull requests and a dollar cap with the owner first; the owner asked for a small cap but gave no amount.
2. For the separate side, reuse lines in `logs/scores.jsonl` when the builder and judge models match, and run `--trial separate` only where they do not.
3. Run `--trial combined` one pull request at a time, and check `bin/usage.sh` between runs and stop at the cap.
4. Show the owner, per pull request and score, both labels, both evidence strings, the label difference and the cost of each side.
5. Turn the switch on only after the owner agrees, and note that repeated judge runs can differ even with the same method, so one changed label is not proof of a problem.

Read-only example that joins the trial files and `logs/scores.jsonl` on `repo`, `pr` and `scorer` and shows the cost of each side:

```sh
jq -n \
  --slurpfile c logs/score-trial-combined.jsonl \
  --slurpfile s <(cat logs/score-trial-separate.jsonl 2>/dev/null) \
  --slurpfile l <(cat logs/scores.jsonl 2>/dev/null) \
  --slurpfile f <(cat logs/factory.jsonl 2>/dev/null) '
  def cost_of($f; $d): ([$f[] | select(.dispatch == $d and (.cost | type) == "number") | .cost] | last) // null;
  def sum_cost($f; $ds):
    [$ds[] | cost_of($f; .)] as $cs
    | [$cs[] | select(. != null)] as $known
    | if ($known | length) == 0 then null else ($known | add) end;
  def pick($a; $s; $l):
    ([$s[] | select(.repo == $a.repo and .pr == $a.pr and .scorer == $a.scorer
                    and .label != "invalid")] | last)
    // ([$l[] | select(.repo == $a.repo and .pr == $a.pr and .scorer == $a.scorer
                     and .label != "invalid"
                     and .builder_model == $a.builder_model and .judge_model == $a.judge_model)] | last);
  ([$c[].dispatch, $s[].dispatch, $l[].dispatch] | map(select(. != null))) as $stored_dispatches
  | [$c[] | . as $a
      | ([$c[] | select(.repo == $a.repo and .pr == $a.pr) | .dispatch] | map(select(. != null))) as $own
      | (($own + [$f[] | select(.event == "worker_start" and .stage == "score"
                                  and .issue == $a.ticket
                                  and ((.dispatch // "") as $d | ($stored_dispatches | index($d)) == null))
                         | .dispatch]) | map(select(. != null)) | unique) as $cd
      | ([$c[] | select(.repo == $a.repo and .pr == $a.pr) | pick(.; $s; $l) | .dispatch]
         | map(select(. != null)) | unique) as $sd
      | pick($a; $s; $l) as $b
      | select($b != null)
      | {repo: $a.repo, pr: $a.pr, scorer: $a.scorer,
         combined_label: $a.label, separate_label: $b.label, label_changed: ($a.label != $b.label),
         combined_evidence: $a.evidence, separate_evidence: $b.evidence,
         combined_cost: sum_cost($f; $cd), separate_cost: sum_cost($f; $sd)}]
'
```

The example uses the separate trial line when one exists and otherwise reuses a `logs/scores.jsonl` line whose builder and judge models match the combined line, as in step 2.
Cost comes from the `worker_start` lines in `logs/factory.jsonl` matched by dispatch and is null when the log has no cost for that dispatch; `bin/usage.sh` is the fuller cost report.
`combined_cost` and `separate_cost` are totals for the whole pull request side, so they repeat on both score rows and must not be added again for the second row.
When both scores of a combined session are repeated, that first combined session has no stored row of its own, so `combined_cost` also includes score `worker_start` lines for the pull request ticket whose dispatch is on no stored score row.

There is a weekly score summary: `bin/score-summary.sh` reads `logs/scores.jsonl` without writing anything and reports trends per judge and per developer model plus the most common reasons for low scores, and the `score-summary-sweep` automation has the Factory Lead summarize it in chat on a placeholder weekly cadence.

## Merge speed report

`bin/merge-metrics.sh [--project KEY] [--days N] [--limit N] [--json]` reports six merge-speed numbers for one repository over a period (default 7 days, up to 100 merged pull requests), in plain text or JSON.
It reads only the forge through the read-only `cr_*` calls and, for the two approval counts, `logs/factory.jsonl`; it writes nothing to GitHub, GitLab, Linear or the factory, and it makes no `orca` call.
`--project` picks a repository from the policy (optional when the policy has one).
Every metric carries `value`, `n`, `missing` and `reason` in JSON; a metric with no data prints `no data (<reason>)` in text and has a null `value` with the reason in JSON, never a false zero.

- Updates from main per merged pull request: pull request commits with two or more parents, as mean, total and max.
- CI runs per merged pull request: workflow runs for the head branch created between the pull request's creation and merge, as mean and total; a merged pull request with no CI runs counts as zero.
- Wait for a free test machine: per CI job, the job's `started_at` minus its `created_at` in seconds (the runner queue wait; GitHub's run-level times are recorded before a runner is assigned; skipped jobs are left out because they never wait for a runner, and so are jobs whose `started_at` is earlier than `created_at`, which a GitHub re-run produces when it rewrites `created_at` but keeps the earlier attempt time), as mean, median and slowest tenth.
- Approvals kept and cancelled: `approval kept: only base moved`, `approval voided: PR diff changed` and `approval cleared: PR diff changed` lines in `logs/factory.jsonl` for the project, counted in the window; a repeated kept approval for the same ticket is counted once until a cancelled line resets it (so a merge retry does not count it twice), and lines that do not parse as JSON objects are skipped and counted in the report.
- Opening to merge: `mergedAt` minus `createdAt` in seconds, as median and slowest tenth.
- Last approval to merge: `mergedAt` minus the newest approval signal before the merge (the approval label event or an exact approval-command comment from the factory account, whichever is newer), as median and slowest tenth.

Median and slowest tenth are p50 and p90 by nearest rank.
On GitLab, updates from main have no equivalent (GitLab rebases instead of merging the base in) and the runner queue wait has no equivalent (merge request pipelines do not report a runner start time); both report no data rather than zero.
Only GitLab's 403 on `/pipelines` (CI switched off) is treated as a refused read: the CI runs and wait metrics then report no data and say how many merged pull requests the refusal left out.
Any other failed read exits 1 with the reason on stderr and no numbers on stdout; a bad argument exits 2.
A full page of `--limit` fetched pull requests is reported as possibly truncated, because the list is ordered by creation date rather than merge date (so an older pull request merged inside the window can be missing); on GitLab a `--limit` above 100 is read across pages of 100 rather than cut off at one page.
An absent or unreadable `logs/factory.jsonl`, or one with no parseable JSON lines, makes the approval counts unknown; unparseable lines in an otherwise readable log (for example pretty-printed multi-line entries) are skipped and counted in the report.
There is no sweep or automation for this report yet; run it by hand.
