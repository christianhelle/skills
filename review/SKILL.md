---
name: review
description: >
  Read-only, evidence-driven review of the current branch's committed changes
  against the latest origin/main, written to review-results.md and ending in
  MERGE WORTHY: YES or NO. Use when the user says "review", "review this
  branch", "is this merge worthy", "branch review", or types "/review", and when
  the orchestrate skill runs its review phase.
---

# Review

Review the committed branch range against the latest `origin/main`. Write the
verdict to `review-results.md`. Change nothing else.

## Rules

- Read-only. Do not edit source files, create commits, or change Git state.
  The preflight `git fetch` is the one exception.
- Only allowed writes: `review-results.md` at the repo root and the normal
  artifacts that existing build or test checks generate.
- Review committed changes only. Report staged, modified and untracked work as
  outside the scope. Leave it out of the verdict.
- Never claim a check ran unless you saw its result.

## Allowed commands

Use dedicated read and search tools freely. Shell commands must be single,
read-only inspections or existing project checks:

- Inspection: `echo`, `cat`, `ls`, `pwd`, `head`, `tail`, `wc`, `grep`, `rg`,
  `find`, `sort`, `uniq`, `file`, `stat`
- Git (read-only): `git status`, `git diff`, `git log`, `git show`,
  `git ls-files`, `git branch`, `git rev-parse`, `git rev-list`,
  `git symbolic-ref` (read only, as in the preflight), `git merge-base`,
  `git ls-remote`, `git tag`, `git remote`
- Checks: the project's own build, test and lint commands (e.g. `zig build`,
  `zig test`, `cargo test`, `npm test`, `dotnet build`). Run formatters only in
  check mode (`zig fmt --check`, `dotnet format --verify-no-changes`,
  `prettier --check`).

Never use:

- redirection (`>`) or `tee`
- chaining or substitution: `;`, `&&`, `||`, `|`, backticks, `$(`
- `git apply`, `patch`, or any `install`
- inline interpreters: `python -c`, `python3 -c`, `node -e`, `ruby -e`,
  `perl -e`, `php -r`, `sh -c`, `bash -c`
- branch or tag deletion: `git branch -d|-D|--delete`, `git tag -d|-D|--delete`
- any other command that mutates files or Git state

## Preflight

1. Run `git rev-parse --show-toplevel`. If it fails, stop with "Review requires a Git
   repository."
2. Run `git symbolic-ref --quiet --short HEAD`. If it fails, stop with "Review requires a
   named branch; detached HEAD is not supported."
3. If the branch is `main`, stop with "Review cannot run on main."

When a step fails, write no report. The outcome is `operational_failure`.

## Scope

Run each command on its own from the repo root. Substitute the SHAs that earlier
commands printed:

```text
git fetch --quiet origin +refs/heads/main:refs/remotes/origin/main
git rev-parse --verify refs/remotes/origin/main      -> <base>
git rev-parse --verify HEAD                          -> <head>
git merge-base <base> <head>                         -> <mb>
git rev-list --count <mb>..<head>
git diff --name-status --find-renames <mb>..<head>
git diff --stat <mb>..<head>
git status --porcelain=v1 --untracked-files=all      (drop the review-results.md line)
```

The immutable review range is `<mb>..<head>`.

- If any of these fail, write the [fallback report](#fallback-reports) with the error as
  the reason. The outcome is `operational_failure`.
- If the changed-file list is empty, write the no-changes report. The outcome is `rejected`.

## Review

- Read the repo instructions (`AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`, the README).
- Inspect every changed file and the code around each change.
- Assess:
  - correctness and regressions
  - compatibility and security
  - performance and error handling
  - tests and documentation
  - maintainability, and whether the change degrades code quality
- Start with the smallest relevant existing checks. Run more only when the
  results justify it.
- Disclose any way the dirty worktree could make those checks unreliable,
  since they run in the current worktree.

Each finding gives:

- **Severity**
- **Confidence**
- **Location**
- **Evidence**
- **Impact**
- **Recommended fix**, which must be concrete

## Verdict

`MERGE WORTHY: YES` requires all of:

- the branch is safe to merge with high confidence
- the evidence is complete

The verdict is NO when any of these hold:

- a relevant check fails
- the evidence is incomplete, e.g. a check could not run or a file was not reviewed
- a material finding is unresolved
- there are no committed changes

## review-results.md

Write the report to `<repo root>/review-results.md`, overwriting any earlier one. Use
exactly this layout:

````markdown
# Review Results

## Review Scope

- **Branch:** `<branch>`
- **Base ref:** `origin/main`
- **Base SHA:** `<base>`
- **Merge base:** `<mb>`
- **HEAD SHA:** `<head>`
- **Commits reviewed:** <count>
- **Changed files:**

```text
<git diff --name-status output>
```

- **Diff stat:**

```text
<git diff --stat output>
```

- **Worktree outside review scope:**

```text
<porcelain status without review-results.md, or "Clean (excluding the generated review report).">
```

## Change Summary

## Quality and Regression Assessment

## Validation Performed

## Findings

## Conclusion

<final rationale, no heading or verdict marker>

**MERGE WORTHY: YES|NO**
````

- The four analysis sections appear in this order.
- The verdict line is the last line of the file and appears only once.
- Nowhere else in the report may a "merge worthy yes/no" phrase appear, in any
  casing or punctuation, because orchestrate parses the last line.

### Fallback reports

**No changes:**

| Section | Text |
|---|---|
| Change Summary | The branch has no committed file changes relative to `origin/main`. |
| Quality and Regression Assessment | The branch introduces no assessable code-quality change or regression. |
| Validation Performed | Git fetch, branch resolution, merge-base calculation, and committed diff inspection completed. |
| Findings | There is nothing to merge. |
| Conclusion | The branch is not merge worthy because it contains no committed changes. |

Verdict: NO.

**Review could not complete** (scope failure, or the review itself could not finish):

- Write `unavailable` for any scope field you could not get.

| Section | Text |
|---|---|
| Change Summary | The review could not complete, so the committed changes were not fully assessed. |
| Quality and Regression Assessment | Code-quality degradation and regressions could not be ruled out. |
| Validation Performed | `Operational failure: <reason>` |
| Findings | Incomplete review evidence is a blocking finding. |
| Conclusion | The branch is not merge worthy because the review did not complete. |

Verdict: NO.

## Output

Reply with:

- a concise result
- the absolute report path
- a final line `Outcome: merge_worthy`, `Outcome: rejected` or
  `Outcome: operational_failure`
