// Applies the `complexity:` label to a pull request.
//
// Runs for same-repository, non-Dependabot pull requests only, where the token
// can write. A failed label write therefore fails the run instead of leaving the
// pull request unlabeled while the summary claims it was applied.

import { appendFileSync } from "node:fs";
import { COMPLEXITY_LABELS, labelForScore, scorePullRequest } from "./pr-complexity-lib.mjs";

const OWNER = requireEnv("OWNER");
const REPO = requireEnv("REPO");
const PR_NUMBER = Number(requireEnv("PR_NUMBER"));
const PR_AUTHOR = requireEnv("PR_AUTHOR");
const GITHUB_TOKEN = requireEnv("GITHUB_TOKEN");

const API = "https://api.github.com";
const REPO_API = `${API}/repos/${OWNER}/${REPO}`;

if (!Number.isInteger(PR_NUMBER) || PR_NUMBER < 1) {
  throw new Error("PR_NUMBER must be a positive integer");
}

const files = await listPullFiles();
const mergedPullRequestCount = await countAuthorMergedPullRequests();
const result = scorePullRequest({ files, mergedPullRequestCount });
const label = labelForScore(result.score);

await ensureComplexityLabels();
await replaceComplexityLabel(label.name);

const summary = [
  `Applied \`${label.name}\` to #${PR_NUMBER} (score ${result.score}).`,
  "",
  `- files: ${result.fileCount} (+${result.fileScore})`,
  `- lines: ${result.linesChanged} (+${result.lineScore})`,
  `- author's merged PRs here: ${mergedPullRequestCount} (-${result.experienceDiscount})`,
  `- tests changed: ${result.testBonus ? `yes (-${result.testBonus})` : "no"}`,
];

console.log(summary.join("\n"));
if (process.env.GITHUB_STEP_SUMMARY) {
  appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${summary.join("\n")}\n`);
}

async function listPullFiles() {
  const collected = [];
  for (let page = 1; ; page += 1) {
    const batch = await api(`/pulls/${PR_NUMBER}/files?per_page=100&page=${page}`);
    collected.push(...batch);
    if (batch.length < 100) return collected;
  }
}

async function countAuthorMergedPullRequests() {
  const query = encodeURIComponent(`repo:${OWNER}/${REPO} is:pr is:merged author:${PR_AUTHOR}`);
  const { total_count: total } = await api(`/search/issues?q=${query}&per_page=1`, { absolute: true });
  return total;
}

async function ensureComplexityLabels() {
  for (const label of COMPLEXITY_LABELS) {
    try {
      const existing = await api(`/labels/${encodeURIComponent(label.name)}`);
      if (existing.color !== label.color || existing.description !== label.description) {
        await api(`/labels/${encodeURIComponent(label.name)}`, {
          method: "PATCH",
          body: JSON.stringify({ color: label.color, description: label.description }),
        });
      }
    } catch (error) {
      if (error.status !== 404) throw error;
      try {
        await api("/labels", {
          method: "POST",
          body: JSON.stringify(label),
        });
      } catch (createError) {
        // 422 also covers validation failures, so accept it only when the label
        // is really there now: then another run created it between this run's
        // lookup and its create, which is all this run wanted.
        if (createError.status !== 422) throw createError;
        const created = await api(`/labels/${encodeURIComponent(label.name)}`).catch(() => null);
        if (!created) throw createError;
      }
    }
  }
}

async function replaceComplexityLabel(nextLabel) {
  const { labels } = await api(`/issues/${PR_NUMBER}`);
  const names = labels
    .map((label) => (typeof label === "string" ? label : label.name))
    .filter(Boolean);
  const owned = COMPLEXITY_LABELS.map((label) => label.name);

  // Only labels this workflow owns: a hand-managed `complexity:` label is not
  // ours to remove.
  for (const stale of names.filter((name) => owned.includes(name) && name !== nextLabel)) {
    await deleteLabel(stale);
  }

  if (!names.includes(nextLabel)) {
    await api(`/issues/${PR_NUMBER}/labels`, {
      method: "POST",
      body: JSON.stringify({ labels: [nextLabel] }),
    });
  }
}

// A stale label another run already removed is not an error. Everything else is:
// the summary reports the label as applied, so a refused write must fail here.
async function deleteLabel(name) {
  try {
    await api(`/issues/${PR_NUMBER}/labels/${encodeURIComponent(name)}`, { method: "DELETE" });
  } catch (error) {
    if (error.status !== 404) throw error;
  }
}

async function api(path, { absolute = false, ...init } = {}) {
  const url = absolute ? `${API}${path}` : `${REPO_API}${path}`;
  const response = await fetch(url, {
    ...init,
    headers: {
      accept: "application/vnd.github+json",
      authorization: `Bearer ${GITHUB_TOKEN}`,
      "x-github-api-version": "2022-11-28",
      ...(init.body ? { "content-type": "application/json" } : {}),
      ...init.headers,
    },
  });

  if (!response.ok) {
    const detail = (await response.text()).slice(0, 300);
    const error = new Error(`${init.method ?? "GET"} ${path} failed (${response.status}): ${detail}`);
    error.status = response.status;
    throw error;
  }

  return response.status === 204 ? null : response.json();
}

function requireEnv(name) {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is required`);
  return value;
}
