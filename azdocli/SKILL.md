---
name: azdocli
description: Interact with Azure DevOps via azdocli for repository browsing, PRs and linked work items, pipelines and runs, classic releases, Azure Artifacts feeds and Universal Packages, work items, area and iteration paths, sprints and backlogs, saved queries, projects, teams, processes, and experimental project migration. Use when managing repositories, listing my pull requests, queueing or inspecting pipeline runs, releasing a specific build, downloading or publishing Universal Packages, creating or updating work items and their tags, links, attachments, acceptance criteria or history, planning a sprint, sizing or estimating work, reordering a backlog, running a saved query, managing sprints/iterations or area paths, discovering teams or process templates, creating pull requests, migrating projects, or checking for and installing a newer azdocli. Falls back to a bundled pure PowerShell module on managed machines where azdocli cannot be installed.
---

# azdocli

CLI tool for Azure DevOps: <https://github.com/christianhelle/azdocli>

## Choosing a backend

This skill has an application backend and a bundled PowerShell fallback:

1. **azdocli** (preferred). Use it whenever it runs: `azdocli --version` succeeds.
2. **PowerShell** (partial fallback). A pure PowerShell module that ships with this skill in `scripts/AzDo`. It is meant for enterprise-managed machines where installing or running azdocli is not allowed. It needs Windows PowerShell 5.1 or PowerShell 7+, plus existing Git for cloning or migration. It supports the documented domains and experimental migration with the limitations in [POWERSHELL.md](POWERSHELL.md). Universal Package publishing remains unavailable, and live service interoperability has not been verified.

Pick the backend once, at the start of the task:

- If `azdocli --version` works, use azdocli and follow the rest of this file.
- If azdocli is missing, ask once whether the user may install it, *unless* any of these hold:
  - the machine is managed
  - the user said they can't install software
  - a previous install attempt was blocked
  - running azdocli is blocked by policy, for example Application Control or AppLocker ("This program is blocked by group policy")

  In any of those cases, switch to the PowerShell backend without trying to install anything.
- If the user asks for the PowerShell backend, use it.
- **Never switch backends because of an authentication, permission or Azure DevOps service error.** Both backends would fail the same way. Report the error instead.
- Select the backend before making changes. Never automatically replay a write whose outcome is uncertain, even after switching backends. Inspect the resource first.
- Never try to work around policy: don't change the execution policy, don't download binaries, don't disable TLS validation, don't elevate.

Keep the same conversation either way. For implemented workflows, translate each `azdocli ...` command into its PowerShell function using [POWERSHELL.md](POWERSHELL.md), then present the results the same way. For an unavailable operation, explain the gap rather than calling a nonexistent function or claiming success. Full parity is not yet available.

## Quick start

### Installation

If `azdocli` is not installed and installing it is allowed (see [Choosing a backend](#choosing-a-backend)), use the platform-appropriate one-liner:

| Platform | Command |
|----------|---------|
| Linux/macOS | `curl -fsSL https://christianhelle.com/azdocli/install \| bash` |
| Windows (PowerShell) | `iwr -useb https://christianhelle.com/azdocli/install.ps1 \| iex` |
| Cargo (any) | `cargo install azdocli` |
| Linux (Snap) | `snap install azdocli` |

Verify installation with `azdocli --version`.

Add `-o json|yaml|markdown` to supported commands (e.g. `repos list`, `repos pr list`, `boards query`) for pipe-friendly output.

### Keeping azdocli up to date

azdocli checks GitHub for a newer release once a day, after any other command, and says so on stderr:

```
azdocli 0.9.0 is available (you have 0.8.0). Run `azdocli update` to install it.
```

**When you see that notice, act on it rather than ignoring it** — it means the binary is older than the release this skill documents, so the flag you want may not exist yet:

1. Run `azdocli update`. It downloads your platform's archive, verifies it against GitHub's SHA-256 digest, and swaps the binary in place.
2. If it refuses because a package manager installed azdocli, run the command it names instead: `cargo install azdocli`, `snap refresh azdocli`, `brew upgrade azdocli`, `choco upgrade azdocli`, or `winget upgrade ChristianHelle.AzureDevOpsCLI`.
3. Confirm with `azdocli --version`, then carry on with the original task.

Update before starting the work, not midway through it: `azdocli update` replaces the running binary, so the next invocation is the new version and its output may differ from what earlier commands in the same sequence produced. Ask the user first if they are in the middle of a long job.

Check on demand with `azdocli check-update` (it prints the version, or that you are current). Turn the daily notice off with `--no-update-check` or `AZDOCLI_NO_UPDATE_CHECK=1`.

The notice only appears when stderr is a terminal and `--output` is `text`, so it never shows up in a piped or `-o json` run — a script that needs a version gate should compare `azdocli --version` itself.

### Login & config

```bash
# Login (interactive — prompts for org + PAT; the PAT is stored encrypted and machine-bound)
azdocli login

# Set a default project so --project is optional on all commands
azdocli project "MyProject"
```

All `--project` flags default to the configured project.

## Core scenario: creating a pull request

From your feature branch:

```bash
# Derive repo name from git remote
REPO=$(git remote get-url origin | sed 's/.*\/\(.*\)\.git/\1/')
BRANCH=$(git branch --show-current)

# Create PR targeting main
azdocli repos pr create \
  --repo "$REPO" \
  --source "$BRANCH" \
  --title "feat: add dark mode" \
  --description "Implements dark mode toggle"
```

| Flag | Default | Notes |
|------|---------|-------|
| `--target` | `main` | Target branch (auto-prefixed with `refs/heads/`) |
| `--title` | `Pull Request` | |
| `--description` | *(none)* | Optional |
| `--draft` | `false` | Open as a draft |
| `--reviewer` | *(none)* | Repeatable; email, identity ID, or `@me` |
| `--work-item` | *(none)* | Repeatable; link a work item ID |
| `--label` | *(none)* | Repeatable |
| `--auto-complete` | `false` | Merge automatically once policies pass |
| `--delete-source-branch` | `false` | Delete source branch on completion |

### PR lifecycle (view & update)

```bash
# List PRs in a repo, or across the whole project when --repo is omitted
azdocli repos pr list --repo "$REPO"
azdocli repos pr list

# My PRs (created by me + assigned to me for review), like the web "Mine" tab
azdocli repos pr list --mine
azdocli repos pr list --mine --status completed

# Show PR details
azdocli repos pr show --repo "$REPO" --id 123

# Show commits in a PR
azdocli repos pr commits --repo "$REPO" --id 123

# Update PR title / description
azdocli repos pr update --repo "$REPO" --id 123 --title "New title"
azdocli repos pr update --repo "$REPO" --id 123 --description-file ./description.md
```

### PR review, discussion & merge

```bash
# Manage reviewers (email, identity ID, or @me)
azdocli repos pr reviewers add --repo "$REPO" --id 123 --reviewer alice@example.com
azdocli repos pr reviewers vote --repo "$REPO" --id 123 --vote approve

# Read and write comments
azdocli repos pr threads --repo "$REPO" --id 123
azdocli repos pr comment add --repo "$REPO" --id 123 --message "Looks good to me"
azdocli repos pr comment reply --repo "$REPO" --id 123 --thread 7 --message "Fixed"
azdocli repos pr comment resolve --repo "$REPO" --id 123 --thread 7

# Read, link, or unlink work items on an existing PR
azdocli repos pr work-item list --repo "$REPO" --id 123
azdocli repos pr work-item add --repo "$REPO" --id 123 --work-item 42 --work-item 43
azdocli repos pr work-item remove --repo "$REPO" --id 123 --work-item 42

# Complete, abandon or reactivate
azdocli repos pr complete --repo "$REPO" --id 123 --merge-strategy squash --delete-source-branch
azdocli repos pr abandon --repo "$REPO" --id 123 --yes
azdocli repos pr reactivate --repo "$REPO" --id 123
```

> azdocli can create, update, review, discuss, and merge PRs — most edits no longer require the Azure DevOps web UI.

## Work items

Create a work item of any type — short aliases (`bug`, `task`, `user-story`, `feature`, `epic`, `pbi`, `issue`, `impediment`, `requirement`, `test-case`) or any name from `boards work-item types`:

```bash
azdocli boards work-item create pbi --title "Sign up with email" \
  --description "Short summary" --acceptance-criteria-file criteria.md \
  --tag backend --tag auth --priority 2 --attachment spec.md

# A backlog item with its tasks, in one go; the tasks share its sprint and area
azdocli boards work-item create pbi --title "Sign up" --iteration "@current" --task "Write tests" --task "Implement"

# Set any field by reference name
azdocli boards work-item create pbi --title "Sign up" --field Microsoft.VSTS.Common.BusinessValue=50
```

Update keeps existing tags, so `--remove-tag` swaps one for another. `--id` takes several IDs to make the same change on each:

```bash
azdocli boards work-item update --id 123 --tag ready --remove-tag needs-review
azdocli boards work-item update --id 123,124,125 --iteration "@current" --tag sprint-12
azdocli boards work-item update --id 123 --parent 456     # move to another feature
```

Sprint planning flags on create and update: `--assigned-to <user|@me>`, `--iteration "@current"` (plus `--team` to say whose sprint that is), `--effort` for Effort / Story Points / Size, and `--original-estimate`, `--remaining-work`, `--completed-work` in hours.

Iteration and area paths work on create and update alike: `--iteration` sets `System.IterationPath`, `--area` sets `System.AreaPath`.

Other work item commands:

```bash
azdocli boards work-item states pbi                 # the states a type moves through
azdocli boards work-item history --id 123 --field State --top 5
azdocli boards work-item attachment list --id 123
azdocli boards work-item attachment download --id 123 --dir ./specs
azdocli boards work-item link list --id 123
azdocli boards work-item link add --id 123 --type predecessor --target 124,125
```

## Sprints & backlog

```bash
# How the current sprint is going: work items by state, with effort and remaining work
azdocli boards sprint show
azdocli boards sprint show --team "Web Team" -o json

# Capacity left per member for the rest of the sprint
azdocli boards sprint capacity

# Plan capacity: hours a day, days off
azdocli boards sprint set-capacity --member "@me" --per-day 6 --activity Development --day-off 2026-11-24
azdocli boards sprint set-days-off --day-off 2026-12-24..2026-12-26

# The product backlog in backlog order, then reorder it like dragging in the UI
azdocli boards backlog list --top 10
azdocli boards work-item move --id 42 --top
azdocli boards work-item move --id 42 --before 17
```

`--day-off` takes a date (`2026-11-24`) or a run (`2026-11-24..2026-11-26`) and is repeatable; both setters replace what was set before.

## Saved queries

```bash
azdocli boards queries                          # the project's saved queries, as a tree
azdocli boards query --saved "Shared Queries/Active Bugs"
azdocli boards query --saved 7b09e90a-11fd-443b-9526-6e15a73ff4f7 --limit 20
```

`--wiql` and `--saved` are mutually exclusive. Only flat saved queries can be run; folders and tree or one-hop queries are refused.

## Area & iteration paths

Manage the paths themselves, and which ones a team uses, with `boards area` and `boards iteration`:

```bash
# Project-level trees
azdocli boards iteration project list --depth 2
azdocli boards iteration project create --name "Sprint 1" --start-date 2026-06-01 --finish-date 2026-06-14
azdocli boards area project create --name "Backend" --path "MyProject\Team A"

# Team-level assignments
azdocli boards iteration team list --team "Team A" --timeframe current
azdocli boards iteration team add --team "Team A" --path "MyProject\Sprint 1"
azdocli boards iteration team list-work-items --team "Team A" --path "MyProject\Sprint 1"
azdocli boards area team add --team "Team A" --path "MyProject\Team A" --include-sub-areas
```

`--path` accepts `\MyProject\Area\Team A`, `MyProject\Team A`, or a path relative to the project root.

## Pipelines (az pipelines–compatible)

`pipelines` commands use the same names and arguments as `az pipelines`. Run-level commands live under `pipelines runs`:

```bash
azdocli pipelines list --name "web*"
azdocli pipelines show --name web-ci
azdocli pipelines run --name web-ci --branch develop --variables env=staging --parameters image=ubuntu-latest
azdocli pipelines runs list --pipeline-ids 42 --result failed --top 10
azdocli pipelines runs show --id 123
azdocli pipelines runs logs --run-id 123 --log-id 7
azdocli pipelines runs artifact list --run-id 123
```

> Older forms (`pipelines runs --id`, `pipelines show --build-id`, `pipelines logs`, `pipelines artifacts`, `--variable a=1`) no longer work — see the mapping table in [REFERENCE.md](REFERENCE.md#pipelines).

## Releases & Artifacts

```bash
# Create a classic release of a specific build
azdocli releases definitions --name web
azdocli releases create --definition-id 5 --build-id 1234
azdocli releases show --id 87

# Azure Artifacts: feeds, packages, Universal Packages
azdocli artifacts feeds list
azdocli artifacts packages versions --feed tools --name cli
azdocli artifacts universal download --feed tools --name cli --version 1.2.3 --path ./cli
azdocli artifacts universal publish --feed tools --name cli --version 1.2.4 --path ./dist
```

Feeds are organization-scoped by default; pass `--project` (or `--scope project`) for a project feed.

## Other commands (quick reference)

| Group | What you'll commonly run |
|-------|--------------------------|
| **repos** | `azdocli repos list` — list repos; `repos show --id <name>` — repo details; `repos clone [--parallel]` — clone all repos; browse without cloning with `repos branches`, `repos commits`, `repos files`, and `repos file` |
| **pipelines** | `pipelines list/show/run` by ID or name; `pipelines runs list/show/logs`, `runs artifact list`, `runs tag list`; `folder list`; `variable list`; inspect `variable-group` and `service-connection` resources |
| **releases** | `releases definitions`, `list`, `show`, and `create --definition-id <id> --build-id <id>` for classic release pipelines |
| **artifacts** | `artifacts feeds list`; `packages list/versions`; `universal download/publish` |
| **boards work-item** | `list` (mine by default; `--assigned-to <who>` or `--all`), `show`, `create <type>`, `update` (several IDs at once), `delete`, `types`, `states`, `comment`, `attachment list/download`, `link list/add/remove`, `history`, `move` |
| **boards sprint / backlog** | `boards sprint show/capacity/set-capacity/set-days-off`; `boards backlog list` for the product backlog in order |
| **boards query** | `boards query --wiql <query>` or `--saved <path-or-id>`; `boards queries` lists the saved ones |
| **boards area / iteration** | `boards area project ...`/`boards area team ...` and `boards iteration project ...`/`boards iteration team ...` to manage paths, team assignments, and default/backlog iterations |
| **migrate** | `migrate project` or `migrate batch` for experimental project migration; see the [PowerShell limitations](references/powershell/migration.md) before using the fallback |
| **self update** | `azdocli --version` — what you have; `check-update` — is there a newer one; `update` — install it (refuses if a package manager owns the binary, naming the command to use instead) |
| **projects** | `azdocli projects list`; discover teams with `projects teams`, members with `projects members --team <team>`, and templates with `projects processes` |

See [REFERENCE.md](REFERENCE.md) for the full command catalog with all flags and examples.
