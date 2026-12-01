# azdocli Reference

Complete command catalog for [azdocli](https://github.com/christianhelle/azdocli).

For managed machines where azdocli cannot run, see the [PowerShell backend](POWERSHELL.md) and its [implementation status](references/POWERSHELL-PARITY.md). This catalog remains the application contract, not a claim of fallback parity.

## Authentication & config

### `azdocli login`

Login to Azure DevOps with a Personal Access Token (PAT). Interactive prompts for org + PAT.

| Flag | Description |
|------|-------------|
| `--profile <NAME>` | Named credential profile (for `migrate`, or to keep cloud and on-prem logins side by side). Omit to use default store. |

```bash
azdocli login
azdocli login --profile my-org
```

The PAT is never stored in plaintext: `~/.azdocli/credentials.json` and `~/.azdocli/profiles/*.json` hold an encrypted value (`enc:v1:...`) bound to the machine (DPAPI on Windows, AES-256-GCM on macOS/Linux). A copied credentials file does not work on another machine — run `azdocli login` there again. Plaintext credentials from older versions are re-encrypted automatically on next read.

Enterprise/on-prem: at the org prompt enter the server URL (e.g. `https://devops.mycompany.com` or `https://tfs.mycompany.com/tfs/DefaultCollection`); the last path segment is treated as the collection. `user` commands only work on the default cloud host.

### `azdocli logout`

Remove stored credentials and config.

### Global options

| Option | Description |
|--------|-------------|
| `-o, --output <FMT>` | `text` (default), `json`, `yaml`, `markdown`. Before or after the subcommand. Non-text formats omit progress messages so output can be piped; errors still go to stderr |
| `--no-update-check` | Disable the daily update notice (or set env `AZDOCLI_NO_UPDATE_CHECK`) |

Non-text formats are supported by: `repos list/show`, `repos pr list/show`, `pipelines list/show`, `pipelines runs list`, `boards work-item list/show/create/update`, `boards work-item attachment list`, `boards work-item link list/add/remove`, `boards work-item history`, `boards work-item move`, `boards query`, `boards queries`, `boards backlog list`, `boards sprint show/capacity/set-capacity/set-days-off`. Other commands accept only `text`.

```bash
azdocli repos list -o json | jq -r '.[].name'
azdocli repos pr list --output markdown
```

### `azdocli check-update` / `azdocli update`

Check for a newer release, or download it (SHA-256 verified) and replace the running binary. Installs from Cargo, Snap, Homebrew or Chocolatey must update via that package manager.

```bash
azdocli check-update   # is there a newer release?
azdocli update         # install it, replacing the running binary
```

`check-update` prints the version, or says you are up to date. `update` downloads the archive for your platform, checks it against GitHub's SHA-256 digest, and swaps the binary in place; it reports either the version it installed or that you were already current. An asset without a digest is refused rather than installed unverified.

**azdocli also checks on its own.** Once a day, after any other command, it asks GitHub whether there is a newer release and mentions it on stderr:

```
azdocli 0.9.0 is available (you have 0.8.0). Run `azdocli update` to install it.
```

That notice is skipped when stderr is not a terminal, when `--output` is not `text`, and for `check-update`/`update`/no command at all. So a script or a piped `-o json` run is never slowed or polluted by it. Turn it off with `--no-update-check` or `AZDOCLI_NO_UPDATE_CHECK=1`.

The answer is cached at `<cache dir>/azdocli/update-check.json` (e.g. `~/.cache/azdocli/` on Linux, `~/Library/Caches/azdocli/` on macOS, `%LOCALAPPDATA%\azdocli\cache\` on Windows) for 24 hours, so the unasked check costs nothing on most runs. A failed check is cached too, so GitHub being down or rate-limiting does not slow every command; the previous answer stands.

> **When azdocli updates itself, and when it refuses.** `azdocli update` replaces the running binary only for a manual or script install. If a package manager put azdocli there, it says which one and refuses, because that package manager owns the file:

| Installed by | Location it looks for | `update` says |
|---|---|---|
| Cargo | `$CARGO_HOME/bin` or `~/.cargo/bin` | `cargo install azdocli` |
| Snap | `/snap/...` | `snap refresh azdocli` |
| Homebrew | `/Cellar/` or `/Homebrew/` | `brew upgrade azdocli` |
| Chocolatey | `/chocolatey/` | `choco upgrade azdocli` |
| WinGet | `/Microsoft/WinGet/` | `winget upgrade ChristianHelle.AzureDevOpsCLI` |

So when the daily notice appears, offer the matching command rather than assuming `azdocli update` will work — and if the install method is unknown, `azdocli update` is the right first try, since it tells you which package manager to use if it cannot do the job itself.

The download is staged next to the running binary and then swapped in, so the update never crosses file systems and a half-written binary is never left in place. Linux musl builds and other targets without a published archive are refused with a pointer to the release page.

### `azdocli project [PROJECT_NAME]`

Set or view the default project (persisted in user config).

| Arg | Description |
|-----|-------------|
| `[PROJECT_NAME]` | If provided, sets the default. If omitted, shows current default. |

```bash
azdocli project MyProject   # set default
azdocli project             # view current default
```

The default project survives logging in again; `azdocli logout` clears it along with the credentials.

## Repos

### `azdocli repos create`

Create a new repository.

| Flag | Required | Description |
|------|----------|-------------|
| `-n, --name <NAME>` | Yes | Repository name |
| `-p, --project <NAME>` | No | Team project (defaults to configured) |

```bash
azdocli repos create --name NewRepo
```

### `azdocli repos list`

List all repositories in a project.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos list
```

### `azdocli repos show`

Show repository details.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <REPO_NAME>` | Yes | Repository name (not GUID) |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos show --id MyRepo
```

### `azdocli repos delete`

Delete a repository.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <REPO_NAME>` | Yes | | Repository name |
| `-p, --project <NAME>` | No | default | Team project |
| `--hard` | No | `false` | Permanent deletion |
| `-y, --yes` | No | `false` | Skip confirmation |

```bash
azdocli repos delete --id MyRepo
azdocli repos delete --id MyRepo --hard --yes
```

### `azdocli repos clone`

Clone all repositories from a project.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-p, --project <NAME>` | No | default | Team project |
| `-d, --target-dir <DIR>` | No | `.` | Target directory |
| `-y, --yes` | No | `false` | Skip confirmation |
| `-j, --parallel` | No | `false` | Clone in parallel |
| `--concurrency <N>` | No | `4` | Max concurrent clones (1-8) |

```bash
azdocli repos clone
azdocli repos clone --target-dir ./repos --yes --parallel --concurrency 8
```

### `azdocli repos branches`

List branches in a repository. The default branch is marked in the output.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <REPO>` | Yes | Repository name or ID |
| `-p, --project <NAME>` | No | Team project |
| `--filter <TEXT>` | No | Only list branches whose names contain this text |
| `--top <N>` | No | Maximum number of branches to return |

```bash
azdocli repos branches --id MyRepo
azdocli repos branches --id MyRepo --filter feature --top 20
```

### `azdocli repos commits`

List a repository's commit history. The repository's default branch is used unless `--branch` is specified.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <REPO>` | Yes | | Repository name or ID |
| `-p, --project <NAME>` | No | default | Team project |
| `-b, --branch <BRANCH>` | No | default branch | Branch to read history from |
| `--author <NAME>` | No | *(none)* | Only list commits by this author |
| `--path <PATH>` | No | *(none)* | Only list commits that touch this path |
| `--top <N>` | No | `25` | Maximum number of commits to return |

```bash
azdocli repos commits --id MyRepo
azdocli repos commits --id MyRepo --branch develop --author "Alex Smith" --path src --top 50
```

### `azdocli repos files`

List files and folders in a repository without cloning it. The default branch is used unless `--branch` is specified.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <REPO>` | Yes | | Repository name or ID |
| `-p, --project <NAME>` | No | default | Team project |
| `--path <PATH>` | No | `/` | Folder to list |
| `-b, --branch <BRANCH>` | No | default branch | Branch to read from |
| `-r, --recursive` | No | `false` | List the whole tree instead of only immediate children |

```bash
azdocli repos files --id MyRepo
azdocli repos files --id MyRepo --path /src --branch develop --recursive
```

### `azdocli repos file`

Print a file's contents to standard output. The default branch is used unless `--branch` is specified.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <REPO>` | Yes | Repository name or ID |
| `-p, --project <NAME>` | No | Team project |
| `--path <PATH>` | Yes | Path of the file |
| `-b, --branch <BRANCH>` | No | Branch to read from |

```bash
azdocli repos file --id MyRepo --path /README.md
azdocli repos file --id MyRepo --path /src/main.rs --branch develop
```

### `azdocli repos pr list`

List pull requests for a repository, or across every repository in the project when `--repo` is omitted. Output includes draft state and creation date.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-r, --repo <NAME>` | No | *(all repos)* | Repository name; omit to list across the whole project |
| `--status <STATUS>` | No | `active` | `active`, `completed`, `abandoned`, or `all` |
| `--mine` | No | `false` | PRs you created and PRs assigned to you for review (with your vote), in separate sections — like the web portal's "Mine" tab. Conflicts with `--creator`/`--reviewer` |
| `--creator <IDENTITY>` | No | *(none)* | Filter by author; email, identity ID, or `@me` |
| `--reviewer <IDENTITY>` | No | *(none)* | Filter by reviewer; email, identity ID, or `@me` |
| `-s, --source <BRANCH>` | No | *(none)* | Filter by source branch |
| `--target <BRANCH>` | No | *(none)* | Filter by target branch |
| `--top <N>` | No | `50` for non-active statuses | Cap the number of results (per section with `--mine`) |
| `-p, --project <NAME>` | No | default | Team project |

```bash
azdocli repos pr list --repo MyRepo
azdocli repos pr list                      # every repository in the project
azdocli repos pr list --mine
azdocli repos pr list --mine --status completed --repo MyRepo
azdocli repos pr list --repo MyRepo --status completed
azdocli repos pr list --repo MyRepo --creator @me --top 10
```

### `azdocli repos pr show`

Show details of a specific pull request.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `-p, --project <NAME>` | No | Team project |
| `--web` | No | Open in browser instead |

```bash
azdocli repos pr show --repo MyRepo --id 123
azdocli repos pr show --repo MyRepo --id 123 --web
```

### `azdocli repos pr create`

Create a new pull request.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-r, --repo <NAME>` | Yes | | Repository name |
| `-s, --source <BRANCH>` | Yes | | Source branch (auto-prefixed `refs/heads/`) |
| `--target <BRANCH>` | No | `main` | Target branch (auto-prefixed) |
| `-t, --title <TITLE>` | No | `Pull Request` | PR title |
| `-d, --description <DESC>` | No | *(none)* | PR description |
| `--draft` | No | `false` | Open as a draft |
| `--reviewer <IDENTITY>` | No | *(none)* | Repeatable; email, identity ID, or `@me` |
| `--work-item <ID>` | No | *(none)* | Repeatable; link a work item ID |
| `--label <LABEL>` | No | *(none)* | Repeatable |
| `--auto-complete` | No | `false` | Complete automatically once policies pass |
| `--delete-source-branch` | No | `false` | Delete source branch on completion |
| `-p, --project <NAME>` | No | default | Team project |

```bash
azdocli repos pr create --repo MyRepo --source feature/my-feature --target main --title "My Feature"
azdocli repos pr create --repo MyRepo --source bugfix/fix-login --title "Fix login" --description "Detailed description here"
azdocli repos pr create --repo MyRepo --source feature/my-feature --title "My Feature" \
  --draft --reviewer alice@example.com --work-item 1234 --label "needs-review"
azdocli repos pr create --repo MyRepo --source feature/my-feature --title "My Feature" \
  --auto-complete --delete-source-branch
```

### `azdocli repos pr update`

Update an existing pull request's title and/or description.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `-t, --title <TITLE>` | One of | New title |
| `-d, --description <DESC>` | One of | New description |
| `--description-file <PATH>` | One of | Read description from markdown file |
| `-p, --project <NAME>` | No | Team project |

> At least one of `--title`, `--description`, or `--description-file` is required. File contents take precedence over `--description`.

```bash
azdocli repos pr update --repo MyRepo --id 123 --title "New title" --description "New description"
azdocli repos pr update --repo MyRepo --id 123 --title "New title"
azdocli repos pr update --repo MyRepo --id 123 --description-file ./description.md
```

### `azdocli repos pr commits`

Show commits in a pull request.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos pr commits --repo MyRepo --id 123
```

### `azdocli repos pr work-item`

List, link, or unlink work items associated with an existing pull request.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-r, --repo <NAME>`, `-i, --id <PR_ID>`, `-p, --project <NAME>` | List linked work items with their type, state, and title |
| `add` | `-r, --repo <NAME>`, `-i, --id <PR_ID>`, `--work-item <ID>` (repeatable or comma-separated), `-p, --project <NAME>` | Link work item(s) |
| `remove` | `-r, --repo <NAME>`, `-i, --id <PR_ID>`, `--work-item <ID>` (repeatable or comma-separated), `-p, --project <NAME>` | Unlink work item(s) |

Already-linked work items are reported and skipped when using `add`.

```bash
azdocli repos pr work-item list --repo MyRepo --id 123
azdocli repos pr work-item add --repo MyRepo --id 123 --work-item 42 --work-item 43
azdocli repos pr work-item remove --repo MyRepo --id 123 --work-item 42
```

### `azdocli repos pr complete`

Merge a pull request.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-r, --repo <NAME>` | Yes | | Repository name |
| `-i, --id <PR_ID>` | Yes | | Pull request ID (numeric) |
| `--merge-strategy <STRATEGY>` | No | *(server default)* | e.g. `squash` |
| `--delete-source-branch` | No | `false` | Delete source branch after merge |
| `--auto-complete` | No | `false` | Complete automatically once policies pass |
| `--bypass-policy` | No | `false` | Complete despite failing branch policies |
| `--bypass-reason <TEXT>` | No | *(none)* | Reason recorded when bypassing policy |
| `-y, --yes` | No | `false` | Skip confirmation |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos pr complete --repo MyRepo --id 123 --merge-strategy squash --delete-source-branch
azdocli repos pr complete --repo MyRepo --id 123 --auto-complete --yes
azdocli repos pr complete --repo MyRepo --id 123 --bypass-policy --bypass-reason "hotfix"
```

### `azdocli repos pr abandon`

Close a pull request without merging.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `-y, --yes` | No | Skip confirmation |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos pr abandon --repo MyRepo --id 123 --yes
```

### `azdocli repos pr reactivate`

Reopen an abandoned pull request.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos pr reactivate --repo MyRepo --id 123
```

### `azdocli repos pr reviewers`

Manage pull request reviewers. Reviewers can be given as an email address, an identity ID, or `@me` for the signed-in user.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-r, --repo`, `-i, --id`, `-p, --project` | List reviewers with their votes |
| `add` | `-r, --repo`, `-i, --id`, `--reviewer <IDENTITY>` (repeatable), `--required`, `-p, --project` | Add reviewer(s), optionally required |
| `remove` | `-r, --repo`, `-i, --id`, `--reviewer <IDENTITY>`, `-p, --project` | Remove a reviewer |
| `vote` | `-r, --repo`, `-i, --id`, `--vote <VOTE>`, `-p, --project` | Cast your own vote |

Valid votes: `approve`, `approve-with-suggestions`, `reset`, `wait-for-author`, `reject`.

```bash
azdocli repos pr reviewers list --repo MyRepo --id 123
azdocli repos pr reviewers add --repo MyRepo --id 123 --reviewer alice@example.com --required
azdocli repos pr reviewers remove --repo MyRepo --id 123 --reviewer alice@example.com
azdocli repos pr reviewers vote --repo MyRepo --id 123 --vote approve
```

### `azdocli repos pr threads`

Read the discussion on a pull request. System-generated threads are hidden unless `--all` is given.

| Flag | Required | Description |
|------|----------|-------------|
| `-r, --repo <NAME>` | Yes | Repository name |
| `-i, --id <PR_ID>` | Yes | Pull request ID (numeric) |
| `--all` | No | Include system-generated threads |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli repos pr threads --repo MyRepo --id 123
azdocli repos pr threads --repo MyRepo --id 123 --all
```

### `azdocli repos pr comment`

Write to pull request discussion threads.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `add` | `-r, --repo`, `-i, --id`, `--message <TEXT>`, `--file <PATH>`, `--line <N>`, `-p, --project` | Start a new thread, optionally anchored to a file/line |
| `reply` | `-r, --repo`, `-i, --id`, `--thread <ID>`, `--message <TEXT>`, `-p, --project` | Reply to an existing thread |
| `resolve` | `-r, --repo`, `-i, --id`, `--thread <ID>`, `--status <STATUS>`, `-p, --project` | Resolve a thread |

Valid thread statuses: `fixed`, `wont-fix`, `closed`, `by-design`, `active`, `pending`.

```bash
azdocli repos pr comment add --repo MyRepo --id 123 --message "Looks good to me"
azdocli repos pr comment add --repo MyRepo --id 123 --message "Needs a null check" --file "/src/main.rs" --line 42
azdocli repos pr comment reply --repo MyRepo --id 123 --thread 7 --message "Fixed in the latest push"
azdocli repos pr comment resolve --repo MyRepo --id 123 --thread 7
azdocli repos pr comment resolve --repo MyRepo --id 123 --thread 7 --status wont-fix
```

## Pipelines

The `pipelines` commands mirror the official `az pipelines` CLI: same command names and arguments for the read commands and `run`. Commands that change pipelines (`create`, `update`, `delete`, `folder create`, `runs tag add`, `variable-group create`), the `build`, `release`, `pool`, `agent` and `queue` groups, and the `az`-style global `--query` are not supported. `-o/--output` is supported by `pipelines list`, `pipelines show` and `pipelines runs list` (see [Global options](#global-options)). `--open` also accepts the alias `--web`.

> **Breaking change** — older azdocli versions used a different shape:
>
> | Before | Now |
> |--------|-----|
> | `pipelines runs --id 42` | `pipelines runs list --pipeline-ids 42` |
> | `pipelines show --id 42 --build-id 123` | `pipelines runs show --id 123` |
> | `pipelines logs --id 42 --build-id 123` | `pipelines runs logs --run-id 123` |
> | `pipelines artifacts --build-id 123` | `pipelines runs artifact list --run-id 123` |
> | `pipelines run --id 42 --variable a=1 --variable b=2` | `pipelines run --id 42 --variables a=1 b=2` |
> | `pipelines variable-group list --name x` | `pipelines variable-group list --group-name x` (`--name` still works) |
>
> `pipelines show` now shows the pipeline itself, not one of its runs.

### `azdocli pipelines list`

List pipelines in a project.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |
| `--name <NAME>` | No | Pipeline name; `*` is a wildcard |
| `--folder-path <PATH>` | No | Only pipelines under this folder |
| `--top <N>` | No | Max results |
| `--query-order <ORDER>` | No | `ModifiedAsc`, `ModifiedDesc`, `NameAsc`, `NameDesc`, `None` |
| `--repository <NAME_OR_ID>` | No | Only pipelines using this repository |
| `--repository-type <TYPE>` | No | Requires `--repository`; `tfsgit` (default), `git`, `github`, `githubenterprise`, `bitbucket`, `svn`, `tfsversioncontrol` |

```bash
azdocli pipelines list
azdocli pipelines list --name "web*" --folder-path team/web --top 10 --query-order NameAsc
azdocli pipelines list --repository owner/repo --repository-type github
```

### `azdocli pipelines show`

Show a pipeline by ID or name.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <ID>` | One of | Pipeline ID |
| `--name <NAME>` | One of | Pipeline name (ignored if `--id` is given) |
| `--folder-path <PATH>` | No | Disambiguate pipelines with the same name |
| `-p, --project <NAME>` | No | Team project |
| `--open` | No | Open the pipeline in the browser |

```bash
azdocli pipelines show --id 42
azdocli pipelines show --name web-ci --folder-path team/web
azdocli pipelines show --id 42 --open
```

### `azdocli pipelines run`

Queue a pipeline run.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <ID>` | One of | | Pipeline ID |
| `--name <NAME>` | One of | | Pipeline name (ignored if `--id` is given) |
| `--folder-path <PATH>` | No | | Disambiguate pipelines with the same name |
| `-p, --project <NAME>` | No | default | Team project |
| `-b, --branch <BRANCH>` | No | pipeline default | `main`, `refs/heads/main`, or `refs/tags/v1` |
| `--commit-id <SHA>` | No | | Commit to run on |
| `--variables <NAME=VALUE>...` | No | | Space-separated variables |
| `--parameters <NAME=VALUE>...` | No | | Space-separated template parameters |
| `--open` | No | `false` | Open the new run in the browser |

```bash
azdocli pipelines run --id 42
azdocli pipelines run --name web-ci --branch develop
azdocli pipelines run --id 42 --commit-id 1a2b3c4d
azdocli pipelines run --id 42 --variables environment=staging verbose=true --parameters image=ubuntu-latest
```

### `azdocli pipelines runs`

Inspect pipeline runs.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-p, --project`, `--pipeline-ids <ID>...`, `--branch`, `--top <N>`, `--query-order`, `--reason`, `--result`, `--status`, `--requested-for <USER>`, `--tags <TAG>...` | List runs of the project or of specific pipelines. Without `--top` only the first page is shown (with a note when more exist) |
| `show` | `-i, --id <RUN_ID>`, `-p, --project`, `--open` | Show a run |
| `artifact list` | `--run-id <ID>`, `-p, --project` | List a run's artifacts (with download URLs) |
| `tag list` | `--run-id <ID>`, `-p, --project` | List a run's tags |
| `logs` | `--run-id <ID>`, `-p, --project`, `--log-id <ID>` | List a run's logs, or print one log to stdout (not part of `az pipelines`) |

Filter values:

- `--query-order`: `FinishTimeAsc`, `FinishTimeDesc`, `QueueTimeAsc`, `QueueTimeDesc`, `StartTimeAsc`, `StartTimeDesc`
- `--reason`: `all`, `batchedCI`, `buildCompletion`, `checkInShelveset`, `individualCI`, `manual`, `pullRequest`, `schedule`, `triggered`, `userCreated`, `validateShelveset`
- `--result`: `canceled`, `failed`, `none`, `partiallySucceeded`, `succeeded`
- `--status`: `all`, `cancelling`, `completed`, `inProgress`, `none`, `notStarted`, `postponed`

```bash
azdocli pipelines runs list
azdocli pipelines runs list --pipeline-ids 42 43 --top 10
azdocli pipelines runs list --branch main --result failed --query-order QueueTimeDesc
azdocli pipelines runs list --status inProgress --reason pullRequest
azdocli pipelines runs list --requested-for "someone@example.com" --tags nightly release
azdocli pipelines runs show --id 123 --open
azdocli pipelines runs artifact list --run-id 123
azdocli pipelines runs tag list --run-id 123
azdocli pipelines runs logs --run-id 123
azdocli pipelines runs logs --run-id 123 --log-id 7
```

### `azdocli pipelines folder list`

List the folders pipelines are organized in.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |
| `--path <PATH>` | No | Folder to list, along with folders under it |
| `--query-order <ORDER>` | No | `Asc`, `Desc`, `None` |

```bash
azdocli pipelines folder list
azdocli pipelines folder list --path team --query-order Asc
```

### `azdocli pipelines variable list`

List the variables defined on a pipeline in Azure DevOps (the pipeline editor's Variables button). Variables declared in YAML are not included; secret values are never returned.

| Flag | Required | Description |
|------|----------|-------------|
| `--pipeline-id <ID>` | One of | Pipeline ID |
| `--pipeline-name <NAME>` | One of | Pipeline name (ignored if `--pipeline-id` is given) |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli pipelines variable list --pipeline-id 42
azdocli pipelines variable list --pipeline-name web-ci
```

### `azdocli pipelines variable-group`

Inspect variable groups in a project.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-p, --project`, `--group-name <TEXT>` (alias `--name`), `--top <N>`, `--query-order <Asc\|Desc>`, `--action <manage\|none\|use>` | List groups. `--group-name` matches as a substring, or as a pattern when it contains `*` |
| `show` | `-i, --group-id <ID>` (alias `--id`), `-p, --project` | Show a group's variables; unknown IDs are reported as not found |

Secret variable values are not returned by Azure DevOps and are displayed as `<secret>`.

```bash
azdocli pipelines variable-group list
azdocli pipelines variable-group list --group-name release --query-order Asc --top 10
azdocli pipelines variable-group list --group-name "release-*"
azdocli pipelines variable-group list --action use
azdocli pipelines variable-group show --group-id 7
```

### `azdocli pipelines service-connection`

Inspect service connections in a project.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-p, --project <NAME>`, `--type <TYPE>` | List connections, optionally filtered by type |
| `show` | `-i, --id <ID>`, `-p, --project <NAME>` | Show a service connection |

```bash
azdocli pipelines service-connection list
azdocli pipelines service-connection list --type azurerm
azdocli pipelines service-connection show --id 00000000-0000-0000-0000-000000000000
```

## Releases (classic)

Work with classic release pipelines — mainly to create a release that deploys a *specific* build rather than the latest one.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `definitions` | `--name <TEXT>`, `-p, --project` | List release definitions (name substring filter) |
| `list` | `-d, --definition-id <ID>`, `--top <N>`, `-p, --project` | List releases, optionally for one definition |
| `show` | `-i, --id <ID>`, `-p, --project` | Show a release and the status of each stage |
| `create` | `-d, --definition-id <ID>` (required), `-b, --build-id <ID>` (required), `-a, --artifact-alias <ALIAS>`, `--description <TEXT>`, `-p, --project` | Create a release of a build. The build is pinned to the definition's primary build artifact, or to `--artifact-alias` when the definition links several builds |

An unknown alias, or a definition without a primary build artifact, reports the aliases you can choose from.

```bash
azdocli releases definitions --name web
azdocli pipelines runs list --pipeline-ids 42          # find the build to release
azdocli releases create --definition-id 5 --build-id 1234
azdocli releases create --definition-id 5 --build-id 1234 --artifact-alias _web-ci --description "Hotfix for #321"
azdocli releases list --definition-id 5 --top 10
azdocli releases show --id 87
```

## Artifacts

Browse Azure Artifacts feeds and transfer Universal Packages (mirrors `az artifacts universal`).

Every `artifacts` command takes the feed scope flags:

| Flag | Default | Description |
|------|---------|-------------|
| `--scope <organization\|project>` | `organization` | Where the feed lives; `--scope project` alone uses the default project |
| `-p, --project <NAME>` | | Project of a project-scoped feed (implies `--scope project`) |

| Command | Flags | Description |
|---------|-------|-------------|
| `feeds list` | scope flags | List feeds in the organization, or only those of a project |
| `packages list` | `--feed <NAME_OR_ID>` (required), `--protocol <upack\|nuget\|npm\|maven\|pypi\|cargo>`, `--name <TEXT>` | List a feed's packages |
| `packages versions` | `--feed` (required), `-n, --name <PACKAGE>` (required), `--protocol` | List a package's versions; `--protocol` disambiguates same-named packages |
| `universal download` | `--feed`, `-n, --name`, `-v, --version`, `--path <DIR>` (all required), `--file-filter <GLOB>` | Download a Universal Package natively (no extra tools). Paths escaping `--path` are refused |
| `universal publish` | `--feed`, `-n, --name`, `-v, --version`, `--path <DIR>` (all required), `-d, --description` | Publish a directory via Microsoft's ArtifactTool (downloaded on first use, cached in `~/.azdocli/tools/ArtifactTool/<version>`) |

Universal Packages require Azure DevOps Services (`https://dev.azure.com`); they are not available on Azure DevOps Server.

```bash
azdocli artifacts feeds list
azdocli artifacts feeds list --project MyProject
azdocli artifacts packages list --feed tools --protocol upack --name cli
azdocli artifacts packages versions --feed tools --name cli
azdocli artifacts universal download --feed tools --name cli --version 1.2.3 --path ./cli --file-filter "*.dll"
azdocli artifacts universal publish --feed tools --name cli --version 1.2.4 --path ./dist --description "CLI tools"
```

## Boards (work items)

### `azdocli boards work-item list`

List work items assigned to the current user (default), to someone else, or to anyone.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-p, --project <NAME>` | No | default | Team project |
| `--assigned-to <PERSON>` | No | `@me` | Display name or email; conflicts with `--all` |
| `--all` | No | `false` | All work items in the project, whoever they are assigned to |
| `--state <STATE>` | No | all | Filter by state (e.g., `Active`) |
| `--work-item-type <TYPE>` | No | all | Filter by type (e.g., `Bug`, `Task`) |
| `--limit <N>` | No | `50` | Max results |

```bash
azdocli boards work-item list
azdocli boards work-item list --assigned-to "jane@contoso.com"
azdocli boards work-item list --all --state Active
azdocli boards work-item list --state Active --work-item-type Bug --limit 20
```

### `azdocli boards work-item show`

Show details of a work item.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <ID>` | Yes | | Work item ID (numeric) |
| `-p, --project <NAME>` | No | default | Team project |
| `--web` | No | `false` | Open in browser |

```bash
azdocli boards work-item show --id 123
azdocli boards work-item show --id 123 --web
```

The details include the assignee, iteration, area, tags, effort, the three task hour fields, and the acceptance criteria when the item has one.

### `azdocli boards work-item create`

Create a new work item. The type is a positional argument.

| Type | Resolves to |
|------|-------------|
| `bug` | Bug |
| `task` | Task |
| `user-story` | User Story |
| `feature` | Feature |
| `epic` | Epic |
| `pbi`, `product-backlog-item` | Product Backlog Item |
| `issue` | Issue |
| `impediment` | Impediment |
| `requirement` | Requirement |
| `test-case` | Test Case |

Any other name is used as given, so the types of a Scrum, CMMI or custom process work too — `boards work-item types` lists them.

| Flag | Required | Description |
|------|----------|-------------|
| `-t, --title <TITLE>` | Yes | Work item title |
| `-p, --project <NAME>` | No | Team project |
| `--parent <ID>` | No | ID of a parent work item |
| `--task <TITLE>` | No | Repeatable; creates a child task of the new item, in the same iteration and area |
| `--iteration <PATH>` | No | Iteration path (`System.IterationPath`), e.g. `MyProject\Sprint 1`, or `@current` for the team's current sprint |
| `--area <PATH>` | No | Area path (`System.AreaPath`), e.g. `MyProject\Team A` |
| `--team <NAME>` | No | Team whose current sprint `@current` means (default: the project's default team) |
| `--assigned-to <USER>` | No | Assign to a user; email or `@me`. `""` leaves it unassigned |
| `--effort <POINTS>` | No | Size of the item: sets Effort (Scrum), Story Points (Agile) or Size (CMMI), whichever the type has |
| `--original-estimate <HOURS>` | No | Hours a task was first estimated to take |
| `--remaining-work <HOURS>` | No | Hours of work left |
| `--completed-work <HOURS>` | No | Hours of work done |
| `--description <DESC>` | No | Description (HTML or plain text); conflicts with `--description-file` |
| `--description-file <PATH>` | No | Read the description from a file |
| `--acceptance-criteria <TEXT>` | No | Acceptance criteria; conflicts with `--acceptance-criteria-file` |
| `--acceptance-criteria-file <PATH>` | No | Read the acceptance criteria from a file |
| `--tag <TAG>` | No | Repeatable or comma-separated; adds tags |
| `--priority <N>` | No | Priority (1-4) |
| `--field <REF=VALUE>` | No | Any field by reference name, e.g. `Microsoft.VSTS.Common.BusinessValue=50`; repeatable |
| `--attachment <PATH>` | No | Repeatable; uploads the file and attaches it |

```bash
azdocli boards work-item create bug --title "Fix login issue"
azdocli boards work-item create task --title "Write tests" --iteration "MyProject\Sprint 1" --area "MyProject\Team A"
azdocli boards work-item create user-story --title "Dark mode"
azdocli boards work-item create task --title "Write integration tests" --parent 1234

# Scrum backlog item with acceptance criteria, tags, priority and an attached spec
azdocli boards work-item create pbi --title "Sign up with email" \
  --description "Short summary for humans" \
  --acceptance-criteria-file criteria.md \
  --tag backend --tag auth --priority 2 \
  --attachment spec.md

# Any field by reference name, for fields without a flag of their own
azdocli boards work-item create pbi --title "Sign up" --field Microsoft.VSTS.Common.BusinessValue=50

# Capture the new work item's ID in a script
azdocli boards work-item create task --title "Write tests" -o json | jq .id
```

`--effort` picks the field the type really has: Effort in Scrum, Story Points in Agile, Size in CMMI. A type with none of them is refused, so use `--field` there.

### `azdocli boards work-item update`

Update one or more work items. All the content flags of `work-item create` work here too.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <ID>` | Yes | Work item ID; repeat the flag or separate IDs with commas to change several at once |
| `-p, --project <NAME>` | No | Team project |
| `--title <TITLE>` | No | New title |
| `--state <STATE>` | No | New state (e.g., `Resolved`, `Closed`) |
| `--iteration <PATH>` | No | New iteration path, or `@current` for the team's current sprint |
| `--area <PATH>` | No | New area path (`System.AreaPath`) |
| `--assigned-to <USER>` | No | New assignee; email or `@me`. `""` unassigns |
| `--team <NAME>` | No | Team whose current sprint `@current` means |
| `--effort <POINTS>` | No | New Effort, Story Points or Size, whichever the type has |
| `--original-estimate <HOURS>` | No | New original estimate in hours |
| `--remaining-work <HOURS>` | No | New remaining work in hours |
| `--completed-work <HOURS>` | No | New completed work in hours |
| `--priority <N>` | No | New priority (1-4) |
| `--description <DESC>` / `--description-file <PATH>` | No | New description, inline or from a file |
| `--acceptance-criteria <TEXT>` / `--acceptance-criteria-file <PATH>` | No | New acceptance criteria |
| `--tag <TAG>` | No | Adds a tag, keeping the existing ones; repeatable or comma-separated |
| `--remove-tag <TAG>` | No | Removes a tag, keeping the others; repeatable or comma-separated |
| `--parent <ID>` | No | New parent work item; replaces the current parent |
| `--field <REF=VALUE>` | No | Any field by reference name; repeatable |
| `--attachment <PATH>` | No | Repeatable; uploads the file and attaches it |

With several IDs, one failure does not stop the others: the command fails at the end, naming the ones that did not update.

```bash
azdocli boards work-item update --id 123 --state Active --priority 2
azdocli boards work-item update --id 123 --iteration "MyProject\Sprint 1" --area "MyProject\Team A"

# Add tags and acceptance criteria, and attach a design
azdocli boards work-item update --id 123 --tag needs-review --acceptance-criteria "Given ..." --attachment design.png

# Swap one tag for another
azdocli boards work-item update --id 123 --tag ready --remove-tag needs-review

# Move a backlog item to another feature
azdocli boards work-item update --id 123 --parent 456

# Pull several items into the current sprint at once
azdocli boards work-item update --id 123,124,125 --iteration "@current" --tag sprint-12
```

### `azdocli boards work-item delete`

Delete a work item.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-i, --id <ID>` | Yes | | Work item ID (numeric) |
| `-p, --project <NAME>` | No | default | Team project |
| `--soft-delete` | No | `false` | Change state to `Removed` instead of permanent delete |

```bash
azdocli boards work-item delete --id 123
azdocli boards work-item delete --id 123 --soft-delete
```

### `azdocli boards work-item types`

List the work item types available in a project.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli boards work-item types
azdocli boards work-item types --project MyProject
```

### `azdocli boards work-item states`

List the states a work item type moves through, with the category of each (for example `Proposed` or `InProgress`). The type takes the same aliases as `create`.

| Arg | Required | Description |
|-----|----------|-------------|
| `<WORK_ITEM_TYPE>` | Yes | `pbi`, `bug`, or any type name |

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli boards work-item states pbi     # New, Approved, Committed, Done, Removed in Scrum
azdocli boards work-item states bug
```

An unknown type is reported as not found. `text` output only.

### `azdocli boards work-item comment`

Read or add comments on a work item.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-i, --id <ID>`, `-p, --project <NAME>`, `--top <N>` | List comments, optionally limiting the number returned |
| `add` | `-i, --id <ID>`, `-p, --project <NAME>`, `-m, --message <TEXT>` | Add a comment |

```bash
azdocli boards work-item comment list --id 123
azdocli boards work-item comment list --id 123 --top 5
azdocli boards work-item comment add --id 123 --message "Reproduced on the staging build"
```

### `azdocli boards work-item attachment`

List and download the files attached to a work item.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-i, --id <ID>`, `-p, --project <NAME>` | List the attachments with their size and ID |
| `download` | `-i, --id <ID>`, `-p, --project <NAME>`, `--name <FILE>`, `--dir <DIR>` (default `.`) | Download all attachments, or only the one named |

```bash
azdocli boards work-item attachment list --id 123
azdocli boards work-item attachment download --id 123
azdocli boards work-item attachment download --id 123 --name spec.md --dir ./specs
```

A download never overwrites an existing file; remove it or pick another `--dir`. Attachment names are reduced to their last path component, so a name like `../../x` cannot write outside `--dir`. `download` is `text` only.

### `azdocli boards work-item link`

List, add and remove the links between work items.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `list` | `-i, --id <ID>`, `-p, --project <NAME>` | List the linked items with their type, state and title |
| `add` | `-i, --id <ID>`, `--type <TYPE>` (required), `--target <ID>` (required, repeatable or comma-separated), `--comment <TEXT>`, `-p, --project <NAME>` | Link the item to the targets |
| `remove` | `-i, --id <ID>`, `--target <ID>` (required, repeatable or comma-separated), `--type <TYPE>`, `-p, --project <NAME>` | Remove the links, of one type only if `--type` is given |

Link types, seen from the work item the links are on:

| `--type` | The target is... |
|----------|------------------|
| `parent` | the work item this one belongs to |
| `child` | a work item that belongs to this one |
| `related` | just related |
| `predecessor` | done before this one starts |
| `successor` | waiting for this one |
| `duplicate` | a duplicate of this one |
| `duplicate-of` | the original this one duplicates |

```bash
azdocli boards work-item link list --id 123

# This item can only start once 124 and 125 are done
azdocli boards work-item link add --id 123 --type predecessor --target 124,125 --comment "API first"

# Remove the dependency on 125, or every link to 200 whatever its type
azdocli boards work-item link remove --id 123 --target 125 --type predecessor
azdocli boards work-item link remove --id 123 --target 200
```

Linking an item to itself is refused, and so is removing a link that does not exist. Attachments, hyperlinks and links to commits or builds are not listed.

### `azdocli boards work-item history`

Show who changed a work item's fields, and when. Updates are listed newest first, each with its revision, timestamp, author and every changed field as `old → new`, plus added and removed links. Fields that change on every revision (`System.Rev`, `System.ChangedDate` and so on) are left out.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <ID>` | Yes | Work item ID (numeric) |
| `-p, --project <NAME>` | No | Team project |
| `--field <NAME>` | No | Only show changes to this field; repeatable |
| `--top <N>` | No | Show only the newest N updates |

`--field` takes a reference name (`Microsoft.VSTS.Scheduling.RemainingWork`), its last part (`RemainingWork`) or its readable name (`Remaining Work`), ignoring case.

```bash
azdocli boards work-item history --id 123
azdocli boards work-item history --id 123 --field State --field RemainingWork --top 5
azdocli boards work-item history --id 123 -o json
```

Text output shortens long HTML values such as a description; JSON and YAML keep them whole.

### `azdocli boards work-item move`

Reorder a work item in a team's product backlog, like dragging it in the web UI. Exactly one placement is required, and the item's new position is reported afterwards.

| Flag | Required | Description |
|------|----------|-------------|
| `-i, --id <ID>` | Yes | Work item ID to move |
| `--top` | One of | Put the item at the top of the backlog |
| `--before <ID>` | One of | Put the item directly above this work item |
| `--after <ID>` | One of | Put the item directly below this work item |
| `--team <NAME>` | No | Whose backlog to reorder (default: the project's default team) |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli boards work-item move --id 42 --top
azdocli boards work-item move --id 42 --before 17
azdocli boards work-item move --id 42 --after 17 --team "Web Team"
```

### `azdocli boards query`

Run a WIQL query and list the work items it returns.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-w, --wiql <QUERY>` | One of | WIQL query |
| `--saved <PATH_OR_ID>` | One of | Run a saved query instead, by path (case-insensitive) or by id |
| `-p, --project <NAME>` | No | default | Team project |
| `--limit <N>` | No | `50` | Maximum number of work items to return |

Exactly one of `--wiql` and `--saved` is required. Only flat queries can be run with `--saved`; a folder, or a tree or one-hop query, is refused with a message saying so.

```bash
azdocli boards query --wiql "SELECT [System.Id] FROM WorkItems WHERE [System.State] = 'Active'"
azdocli boards query --wiql "SELECT [System.Id] FROM WorkItems" --limit 10
azdocli boards query --saved "Shared Queries/Active Bugs"
azdocli boards query --saved 7b09e90a-11fd-443b-9526-6e15a73ff4f7 --limit 20
```

### `azdocli boards queries`

List the project's saved queries as a tree. Folders are marked, and each query shows its path, kind and id.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-p, --project <NAME>` | No | default | Team project |
| `--depth <N>` | No | `2` | Levels of folders to list below the root folders (1 or 2) |

```bash
azdocli boards queries
azdocli boards queries --depth 1
```

At most two folder levels are listed per call.

### `azdocli boards backlog`

List a team's product backlog in backlog order: the product backlog item, user story or requirement level of the process. Each row shows its position, effort, assignee and title. Finished items are left out.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |
| `--team <NAME>` | No | Whose backlog to list (default: the project's default team) |
| `--top <N>` | No | Only list the first N items |

```bash
azdocli boards backlog list --top 10
azdocli boards backlog list --team "Web Team" -o json
```

### `azdocli boards sprint`

Show how a team's current sprint is going, and manage the capacity planned into it. Every subcommand takes `--team <NAME>`, defaulting to the project's default team.

| Subcommand | Flags | Description |
|------------|-------|-------------|
| `show` | `-p, --project`, `--team` | The sprint's work items grouped by state, with effort and remaining work totals per state |
| `capacity` | `-p, --project`, `--team` | Each member's capacity for the rest of the sprint against the remaining work assigned to them |
| `set-capacity` | `-p, --project`, `--team`, `--member <USER>` (required), `--per-day <HOURS>`, `--activity <NAME>`, `--day-off <DATE>` | Set a member's hours a day and/or days off, then show the team's capacity |
| `set-days-off` | `-p, --project`, `--team`, `--day-off <DATE>` (required, repeatable) | Set the days the whole team is off, then show the team's capacity |

`set-capacity` needs at least one of `--per-day` and `--day-off`; `--activity` requires `--per-day`. `--member` takes an email or unique name, a display name, or `@me`.

A day off is a date, `2026-11-24`, or a run of days, `2026-11-24..2026-11-26`. Both setters replace what was set before.

```bash
# How the current sprint is going, and what is left in it
azdocli boards sprint show
azdocli boards sprint show --team "Web Team" -o json

# Capacity left per member
azdocli boards sprint capacity

# 6 hours a day of development, off on 24 November
azdocli boards sprint set-capacity --member "@me" --per-day 6 --activity Development --day-off 2026-11-24

# Change only someone's days off, keeping their hours
azdocli boards sprint set-capacity --member jane@example.com --day-off 2026-11-24..2026-11-26

# Public holidays for the whole team
azdocli boards sprint set-days-off --day-off 2026-12-24..2026-12-26 --day-off 2026-12-31
```

`capacity` counts the team's working days from today, by your computer's local date, to the sprint's finish date, less team and personal days off. A ⚠️ marks members with more remaining work than capacity; work assigned to someone without capacity, or to no one, is listed below the total. A sprint with no start and finish dates has no capacity to count, and says so.

### `azdocli boards area`

Manage a project's area paths and the areas each team owns. `--path` accepts the absolute form (`\MyProject\Area\Team A`), the work-item form (`MyProject\Team A`), or a path relative to the project root (`Team A`). All commands take `-p, --project`.

| Command | Flags | Description |
|---------|-------|-------------|
| `project list` | `--path`, `--depth <N>` (default `1`) | Show the area tree |
| `project show` | `--path` (required) | Show an area |
| `project create` | `--name` (required), `--path <PARENT>` | Create an area (under the root by default) |
| `project update` | `--path` (required), `--name <NEW>`, `--child-id <ID>` | Rename an area and/or move area `<ID>` (with children) under it; at least one of `--name`/`--child-id` |
| `project delete` | `--path` (required), `--reclassify-id <ID>` | Delete an area, moving its work items to area `<ID>` |
| `team list` | `--team` (required) | List the areas a team owns |
| `team add` | `--team`, `--path` (required), `--include-sub-areas [true\|false]`, `--set-as-default` | Give a team an area |
| `team update` | `--team`, `--path` (required), `--include-sub-areas [true\|false]`, `--set-as-default` | Change sub-area inclusion or make it the default; at least one change |
| `team remove` | `--team`, `--path` (required) | Take an area away from a team |

Adding an area a team already owns, or removing a team's default area, is refused.

```bash
azdocli boards area project list --depth 3
azdocli boards area project show --path "\MyProject\Area\Team A"
azdocli boards area project create --name "Backend" --path "MyProject\Team A"
azdocli boards area project update --path "MyProject\Team A\Backend" --name "Services"
azdocli boards area project update --path "MyProject\Team A" --child-id 15
azdocli boards area project delete --path "MyProject\Team A\Services" --reclassify-id 12
azdocli boards area team list --team "Team A"
azdocli boards area team add --team "Team A" --path "MyProject\Team A" --include-sub-areas --set-as-default
azdocli boards area team update --team "Team A" --path "MyProject\Team A" --include-sub-areas false
azdocli boards area team remove --team "Team A" --path "MyProject\Shared"
```

### `azdocli boards iteration`

Manage a project's iterations and the iterations each team works in. Paths follow the same rules as areas. Team commands that pick an iteration take either `--id <GUID>` or `--path`. All commands take `-p, --project`.

| Command | Flags | Description |
|---------|-------|-------------|
| `project list` | `--path`, `--depth <N>` (default `1`) | Show the iteration tree |
| `project show` | `--path` (required) | Show an iteration |
| `project create` | `--name` (required), `--path <PARENT>`, `--start-date`, `--finish-date` | Create an iteration; dates (`YYYY-MM-DD`) must be given together |
| `project update` | `--path` (required), `--name`, `--child-id <ID>`, `--start-date` + `--finish-date` | Rename, reschedule, or move iteration `<ID>` under it; at least one change |
| `project delete` | `--path` (required), `--reclassify-id <ID>` | Delete an iteration, moving its work items to `<ID>` |
| `team list` | `--team` (required), `--timeframe current` | List a team's iterations |
| `team add` | `--team`, `--id` or `--path` | Add an iteration to a team |
| `team remove` | `--team`, `--id` or `--path` | Remove an iteration from a team |
| `team list-work-items` | `--team`, `--id` or `--path` | List the work items in a team iteration |
| `team show-default-iteration` | `--team` | Show where new work items go |
| `team set-default-iteration` | `--team`, one of `--id`, `--path`, `--default-iteration-macro <MACRO>` | Set where new work items go (e.g. `@CurrentIteration`) |
| `team show-backlog-iteration` | `--team` | Show the team's backlog iteration |
| `team set-backlog-iteration` | `--team`, `--id` or `--path` | Set the team's backlog iteration |

```bash
azdocli boards iteration project list --depth 2
azdocli boards iteration project create --name "Sprint 1" --start-date 2026-06-01 --finish-date 2026-06-14
azdocli boards iteration project update --path "MyProject\Sprint 1" --start-date 2026-06-02 --finish-date 2026-06-15
azdocli boards iteration project update --path "MyProject\Sprint 1" --name "Sprint 01"
azdocli boards iteration project show --path "\MyProject\Iteration\Sprint 01"
azdocli boards iteration project delete --path "MyProject\Sprint 01"
azdocli boards iteration team list --team "Team A" --timeframe current
azdocli boards iteration team add --team "Team A" --path "MyProject\Sprint 1"
azdocli boards iteration team remove --team "Team A" --id 5a8e3c5e-8d61-4b0f-b5c4-1b9a6a9c5e3e
azdocli boards iteration team list-work-items --team "Team A" --path "MyProject\Sprint 1"
azdocli boards iteration team set-default-iteration --team "Team A" --default-iteration-macro @CurrentIteration
azdocli boards iteration team set-backlog-iteration --team "Team A" --path "MyProject"
```

## Projects

### `azdocli projects list`

List all team projects in the organization.

```bash
azdocli projects list
```

### `azdocli projects teams`

List teams in a project, optionally limiting results to teams you belong to.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-p, --project <NAME>` | No | default | Team project |
| `--mine` | No | `false` | List only teams you are a member of |
| `--top <N>` | No | *(none)* | Maximum number of teams to return |

```bash
azdocli projects teams
azdocli projects teams --mine --top 10
```

### `azdocli projects members`

List members of a team. Administrators are marked in the output.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-t, --team <NAME_OR_ID>` | Yes | | Team name or ID |
| `-p, --project <NAME>` | No | default | Team project |
| `--top <N>` | No | *(none)* | Maximum number of members to return |

```bash
azdocli projects members --team "MyProject Team"
azdocli projects members --team "MyProject Team" --project MyProject
```

### `azdocli projects processes`

List process templates available in the organization. Use the listed names or IDs with `projects create --process`.

```bash
azdocli projects processes
```

### `azdocli projects show`

Show a team project.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `-p, --project <NAME>` | Yes | | Project name or ID |
| `--open` | No | `false` | Open in default browser |

```bash
azdocli projects show --project MyProject
azdocli projects show --project MyProject --open
```

### `azdocli projects create`

Create a new team project.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--name <NAME>` | Yes | | Project name |
| `-d, --description <DESC>` | No | *(none)* | Description |
| `-s, --source-control <TYPE>` | No | `git` | `git` or `tfvc` |
| `--visibility <VIS>` | No | `private` | `private` or `public` |
| `-p, --process <PROCESS>` | No | default | Process template name or ID |
| `--open` | No | `false` | Open in browser after creation |

```bash
azdocli projects create --name NewProject --description "My new project"
azdocli projects create --name NewProject --source-control git --visibility private --open
```

### `azdocli projects delete`

Delete a team project.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--id <ID>` | Yes | | Project ID |
| `-y, --yes` | No | `false` | Skip confirmation |

```bash
azdocli projects delete --id <project-id>
azdocli projects delete --id <project-id> --yes
```

> Project ID is a GUID — use `azdocli projects show --project Name` to get it.

## Users

### `azdocli user add`

Add a user to the organization.

| Flag | Required | Description |
|------|----------|-------------|
| `--email <EMAIL>` | Yes | User email (principal name) |
| `--license <TYPE>` | Yes | License type: `none`, `earlyAdopter`, `express`, `professional`, `advanced`, `stakeholder` |

```bash
azdocli user add --email user@company.com --license express
```

### `azdocli user list`

List users (excludes AAD group rule assignments).

```bash
azdocli user list
```

### `azdocli user show`

Show user details. Requires exactly one of `--id` or `--email`.

| Flag | Description |
|------|-------------|
| `--id <UUID>` | User ID (mutually exclusive with `--email`) |
| `--email <EMAIL>` | User email (mutually exclusive with `--id`) |

```bash
azdocli user show --email user@company.com
azdocli user show --id <uuid>
```

### `azdocli user remove`

Remove a user from the organization. Requires exactly one of `--id` or `--email`.

| Flag | Description |
|------|-------------|
| `--id <UUID>` | User ID |
| `--email <EMAIL>` | User email |

```bash
azdocli user remove --email user@company.com
```

### `azdocli user update`

Update a user's license type. Requires exactly one of `--id` or `--email`.

| Flag | Required | Description |
|------|----------|-------------|
| `--license <TYPE>` | Yes | New license type |
| `--id <UUID>` | One of | User ID |
| `--email <EMAIL>` | One of | User email |

```bash
azdocli user update --email user@company.com --license stakeholder
```

## Wiki

### `azdocli wiki list`

List wikis in a project.

| Flag | Required | Description |
|------|----------|-------------|
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli wiki list
```

### `azdocli wiki show`

Show wiki details. Auto-resolves if only one wiki exists.

| Arg/Flag | Required | Description |
|----------|----------|-------------|
| `[ID]` | No | Wiki ID or name |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli wiki show
azdocli wiki show MyWiki
```

### `azdocli wiki page list`

List pages in a wiki.

| Arg/Flag | Required | Default | Description |
|----------|----------|---------|-------------|
| `[PATH]` | No | `/` | Root path to list from |
| `-w, --wiki <ID>` | No | auto-resolve | Wiki ID or name |
| `-p, --project <NAME>` | No | default | Team project |

```bash
azdocli wiki page list
azdocli wiki page list /Home
```

### `azdocli wiki page show`

Show page content.

| Arg/Flag | Required | Description |
|----------|----------|-------------|
| `<PATH>` | Yes | Page path (e.g., `/My-Page`) |
| `-w, --wiki <ID>` | No | Wiki ID or name |
| `-p, --project <NAME>` | No | Team project |
| `--web` | No | Open in browser |

```bash
azdocli wiki page show /Getting-Started
azdocli wiki page show /Getting-Started --web
```

### `azdocli wiki page download`

Download page content to a file.

| Arg/Flag | Required | Default | Description |
|----------|----------|---------|-------------|
| `<PATH>` | Yes | | Page path |
| `--dir <DIR>` | No | `.` | Output folder |
| `--name <NAME>` | No | derived from path | Output file name |
| `--overwrite` | No | `false` | Overwrite existing file |
| `-w, --wiki <ID>` | No | auto-resolve | Wiki ID or name |
| `-p, --project <NAME>` | No | default | Team project |

```bash
azdocli wiki page download /Getting-Started --dir ./docs
```

### `azdocli wiki page search`

Search wiki content.

| Arg/Flag | Required | Default | Description |
|----------|----------|---------|-------------|
| `<QUERY>` | Yes | | Search query |
| `--show-contents` | No | `false` | Show content snippets |
| `-l, --limit <N>` | No | `3` | Max results |
| `-p, --project <NAME>` | No | default | Team project |

```bash
azdocli wiki page search "API key"
azdocli wiki page search "deploy" --show-contents --limit 10
```

### `azdocli wiki page move`

Move or rename a page.

| Arg/Flag | Required | Description |
|----------|----------|-------------|
| `<PATH>` | Yes | Current page path |
| `<NEW_PATH>` | Yes | New page path |
| `-w, --wiki <ID>` | No | Wiki ID or name |
| `-p, --project <NAME>` | No | Team project |

```bash
azdocli wiki page move /Old-Name /New-Name
```

## Migrate (experimental)

Cross-tenant team-project migration. Requires named credential profiles via `azdocli login --profile <name>`.

### `azdocli migrate project`

Migrate a single team project.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--source-profile <NAME>` | Yes | | Source credential profile |
| `--target-profile <NAME>` | Yes | | Target credential profile |
| `--source <PROJECT>` | Yes | | Source team project name |
| `--target <PROJECT>` | No | source name | Target team project name |
| `--create-target` | No | `false` | Create target project if missing |
| `--phases <PHASES>` | No | all | Comma-separated phases to include |
| `--skip-phases <PHASES>` | No | none | Comma-separated phases to skip |
| `--dry-run` | No | `false` | Enumerate without writing |
| `--fail-fast` | No | `false` | Stop on first error |
| `--resume` | No | `false` | Continue from state file |
| `--state-file <PATH>` | No | auto | Override state-file path |
| `--output-dir <DIR>` | No | `./azdocli-migration-...` | Artifacts directory |
| `--concurrency <N>` | No | `4` | Max concurrent API calls per phase |
| `-y, --yes` | No | `false` | Skip confirmations |

```bash
azdocli migrate project --source-profile src --target-profile dst --source "OldProject" --create-target --dry-run
```

### `azdocli migrate batch`

Migrate multiple projects from a JSON manifest.

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--config <PATH>` | Yes | | Path to JSON manifest file |
| `--dry-run` | No | `false` | Enumerate only |
| `--fail-fast` | No | `false` | Stop on first project error |
| `--resume` | No | `false` | Continue from state files |
| `-y, --yes` | No | `false` | Skip confirmations |

```bash
azdocli migrate batch --config manifest.json --dry-run
```

### Available migration phases

`project`, `process`, `areas`, `iterations`, `teams_create`, `teams_configure`, `repos`, `wikis`, `variable_groups`, `service_connections`, `work_items`, `wi_links`, `wi_attachments`, `wi_comments`, `prs`, `pipelines_yaml`, `pipelines_classic`, `test_plans`, `dashboards`
