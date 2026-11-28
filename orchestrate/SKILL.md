---
name: orchestrate
description: >
  Autonomous implement → review → fix loop on the current branch. Implements a
  task with nano commits, reviews the committed branch in a fresh-context
  subagent using the review skill, fixes findings and re-reviews until MERGE
  WORTHY: YES or the iteration limit. Use when the user says "orchestrate",
  "implement and review until merge worthy", "review/fix loop", or types
  "/orchestrate [--plan] [--iterations N] <task>".
---

# Orchestrate

Run `implement → (review → fix)*` until the branch is merge worthy or the
iteration budget is spent. Each phase hands off through artifacts:

- the task (or plan) goes into implement
- commits go into review
- `review-results.md` comes back into fix

## Arguments

```
/orchestrate [--plan] [--iterations <n>] <task>
```

- Flags count only while they lead the text. The first token that isn't a flag
  starts the task, so the task itself may mention `--anything`.
- `--iterations <n>`, alias `--max-iterations`: the maximum number of reviews.
  Default 5. Must be a positive integer.
- `--plan`: interview the user and write a PRD before the loop. Needs a task.
- If the arguments are invalid, print an error and the usage line, then stop:
  - an unknown flag
  - `--iterations` with a missing or non-positive value
  - `--plan` without a task
- With no task, use a plan already written earlier in this conversation. If
  there is none, stop with "no task given and no saved plan".

## Preflight

All of these must hold, or stop with status `operational_failure`:

- the directory is inside a Git repo
- HEAD is on a named branch, not detached
- the branch is not `main`
- the worktree and index are clean (`git status --porcelain=v1
  --untracked-files=all` shows nothing except `review-results.md`), so the
  backstop sweep only ever commits work this run made

Don't fetch here. Each review fetches.

## --plan: PRD interview

This interview is the only time you ask the user anything. It runs before the
loop. Don't write or change files in the repo while it runs.

- Act as software architect and team lead. Interview the user relentlessly until
  you share an understanding of the task.
- Walk each branch of the decision tree, resolving dependencies one by one.
- Ask one question at a time. Each question gives:
  - options, with pros and cons
  - your recommended answer, with a rationale
- Wait for each answer before asking the next question.
- Look up facts you can discover (code, files, tools) yourself instead of asking.
  Decisions are the user's.
- Write a structured PRD in markdown, with mermaid diagrams where they help.
  - Save it outside the repo, e.g. in a temp or scratch dir. Never commit it.
  - Tell the user its absolute path.
- Once the PRD is saved, start the loop with the PRD as the task.

## The loop

```
implement(task)
for i in 1..N:
    review           → YES: stop, merge_worthy
                     → operational failure: stop, operational_failure
                     → NO and i == N: stop, rejected
    fix(review-results.md)
```

- A fix runs only between reviews. There is never one after the last review.
- Never ask the user anything during the loop. Finish each phase without
  proposing plans or asking clarifying questions.
- Announce each phase, e.g. `Orchestrate: review (iteration 2/5)`.

### Implement and fix phases

Build phases follow the commit discipline below. The review sees only commits,
so anything left uncommitted is invisible to it.

- **Implement:** do the whole task.
- **Fix:** read `review-results.md`, resolve every finding it lists, and confirm
  the existing tests still pass. Never edit `review-results.md`. Change source
  files only, and commit as you go.
- Before committing, run the smallest relevant existing checks. Never claim a
  check ran unless you saw its result.

Commit discipline:

- Slice the work into the smallest independently testable logical groups.
  Commit each one as you finish it.
- One logical change per commit. Things that must change together (a new
  parameter and its call sites) share a commit.
- Commit generated, scaffolded or machine-formatted content as one block.
- Stage explicit paths. Never `git add -A` or `-u`.
- Messages:
  - one line, plain-English imperative, under 72 chars, no trailing period
  - no Conventional Commits prefixes
  - no `Co-authored-by` or other trailers, and no AI attribution
- Never push. Never amend.
- Never stage or commit `review-results.md`.

**Backstop sweep** (after each build phase):

1. Run `git status --porcelain=v1 --untracked-files=all` and drop the
   `review-results.md` line.
2. If anything is left, stage those paths explicitly.
3. Always run `git reset -q HEAD -- review-results.md`, even when nothing else
   was staged.
4. If `git diff --cached --quiet` reports staged changes, commit with one of:
   - `Commit remaining implement work` (after implement)
   - `Commit remaining fixes from review round <i>` (after fix)

If a build phase can't finish, stop with status `operational_failure` and the
reason. Examples:

- a tool or provider failure
- work left partial
- a Git error during the sweep

Never commit partial work.

### Review phase

First delete `<repo root>/review-results.md` if it exists, so a report left by an
earlier review can't pass as this one.

Run the review in a **subagent with a fresh context**, so it doesn't inherit the
implementer's assumptions.

- Instruct it to follow the review skill: `review` by name, or this skill's
  sibling `../review/SKILL.md` by path.
- Give it no commit instructions and no implementation context. It is read-only.
- It returns an `Outcome:` line and writes `<repo root>/review-results.md`.

Then check the result yourself. Don't trust the subagent's summary.

1. Read `review-results.md`.
2. It is valid only if all of these hold:
   - the file exists
   - its last line is `**MERGE WORTHY: YES**` or `**MERGE WORTHY: NO**`
   - its `HEAD SHA` equals the current `git rev-parse HEAD`
3. If it is missing, stale or malformed, treat it as `operational_failure`.
   Do the same when the subagent's reply has no `Outcome:` line, or one that
   isn't `merge_worthy`, `rejected` or `operational_failure`.
4. Classify:
   - **YES**: `merge_worthy`
   - **NO** with outcome `operational_failure` (preflight, fetch, or the review
     couldn't finish): `operational_failure`
   - **NO** otherwise, including no changes: `rejected`. Continue to fix.

## Statuses

| Status | Meaning |
|---|---|
| `merge_worthy` | A review returned `MERGE WORTHY: YES` |
| `rejected` | Still NO after N reviews |
| `operational_failure` | Preflight, a build phase, or a review could not complete |
| `aborted` | The user interrupted. Keep the commits, and don't reset, stash or clean the worktree |

## Final report

Report:

- the status
- the final verdict line (`MERGE WORTHY: YES|NO`), or "no verdict"
- reviews used out of N
- the absolute path to `review-results.md`
- for `operational_failure`, the reason
- for `aborted`: "Work committed so far is kept; anything still in the worktree is left for you, check git status."

`review-results.md` stays uncommitted in the worktree.
