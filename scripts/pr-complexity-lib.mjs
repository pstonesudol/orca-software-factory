// Scoring for the `complexity:` pull request labels.
//
// The score answers one question: how much of a reviewer's attention does this
// diff deserve? It weights the three signals a reviewer actually feels - how
// many files the change touches, how many lines it rewrites, and whether any
// test changed with it - and applies a small, capped discount for authors who
// have landed a lot of pull requests here before.
//
// The discount is deliberately capped below the cost of size: a first-time
// contributor's large change still earns the label it deserves, and an
// experienced contributor cannot turn a 900-line rewrite into "low".

export const COMPLEXITY_LABELS = [
  { name: "complexity: low", color: "0e8a16", description: "Low-complexity PR" },
  { name: "complexity: medium", color: "fbca04", description: "Medium-complexity PR" },
  { name: "complexity: high", color: "e4691a", description: "High-complexity PR" },
  { name: "complexity: critical", color: "b60205", description: "Critical-complexity PR" },
];

export const thresholds = { low: 20, medium: 45, high: 75 };

// Breadth: two points per touched file, capped at 40 files.
const FILE_WEIGHT = 2;
const FILE_CAP = 40;

// Depth: two points per started 40-line bucket, capped at 25 buckets.
const LINE_BUCKET = 40;
const LINE_WEIGHT = 2;
const LINE_CAP = 25;

// Calibration: at most 20 points off for experience, and 10 off for changing a
// test alongside the code.
const EXPERIENCE_DISCOUNT_CAP = 20;
const TEST_COVERAGE_BONUS = 10;

export function scorePullRequest({ files, mergedPullRequestCount = 0 }) {
  const fileCount = files.length;
  const linesChanged = files.reduce((sum, file) => sum + (file.changes ?? 0), 0);

  const fileScore = Math.min(fileCount, FILE_CAP) * FILE_WEIGHT;
  const lineScore = Math.min(Math.ceil(linesChanged / LINE_BUCKET), LINE_CAP) * LINE_WEIGHT;
  const experienceDiscount = Math.min(Math.max(mergedPullRequestCount, 0), EXPERIENCE_DISCOUNT_CAP);
  const testBonus = files.some((file) => isTestFile(file.filename)) ? TEST_COVERAGE_BONUS : 0;

  return {
    score: fileScore + lineScore - experienceDiscount - testBonus,
    fileCount,
    linesChanged,
    fileScore,
    lineScore,
    experienceDiscount,
    testBonus,
  };
}

export function labelForScore(score) {
  if (score < thresholds.low) return COMPLEXITY_LABELS[0];
  if (score < thresholds.medium) return COMPLEXITY_LABELS[1];
  if (score < thresholds.high) return COMPLEXITY_LABELS[2];
  return COMPLEXITY_LABELS[3];
}

export function isTestFile(filename) {
  return (
    /(^|\/)(tests?|__tests__|spec)\//.test(filename) ||
    /\.(test|spec)\.[cm]?[jt]sx?$/.test(filename) ||
    /(^|\/)conftest\.py$/.test(filename) ||
    /(^|\/)test_[^/]*\.py$/.test(filename) ||
    /_test\.py$/.test(filename)
  );
}
