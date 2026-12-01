# PowerShell backend

The PowerShell backend is a pure PowerShell module that ships with this skill in `scripts/AzDo`, intended for enterprise-managed machines where azdocli cannot run. **Implementation is partial:** the documented domains and experimental migration have offline-tested helpers, but Universal Package publishing is unavailable. Live service interoperability has not been verified. Use it only when [SKILL.md](SKILL.md#choosing-a-backend) says to, and do not substitute a missing function with a guessed REST call.

It needs:

- Windows PowerShell 5.1, or PowerShell 7+ on Windows, macOS or Linux
- `git`, only for cloning and migrating repositories

It installs nothing, downloads no executables, and never changes the execution policy or disables certificate validation. Windows PowerShell may enable TLS 1.2 alongside configured protocols.

## Loading the module

Every agent shell call starts a fresh process, so import the module in the same command that uses it:

```powershell
pwsh -NoProfile -Command "Import-Module '<skill-dir>/scripts/AzDo'; Get-AzDoProject | Format-Table"
```

On Windows PowerShell 5.1, use `powershell -NoProfile -Command ...`.

If the execution policy blocks the unsigned module, stop and tell the user. Do not bypass the policy: on a managed machine that is the organization's decision. The user can ask IT to allow the module, or run it in an approved location.

## Signing in (equivalent of `azdocli login`)

The PAT must never pass through the chat. Ask the user to run this **in their own terminal**:

```powershell
Import-Module '<skill-dir>/scripts/AzDo'
Connect-AzDo -Organization https://dev.azure.com/myorg -Persist   # prompts for the PAT
Set-AzDoDefaultProject -Name 'MyProject'                          # azdocli project "MyProject"
```

`-Persist` keeps the PAT for later processes in protected form:

- **Windows:** DPAPI, bound to the user and the machine.
- **Other systems:** a registered `Microsoft.PowerShell.SecretManagement` vault, if one is already installed.

If neither is available, `Connect-AzDo` warns and keeps the PAT for the current session only. The user can instead set `AZURE_DEVOPS_EXT_PAT` in the environment the agent runs in. Configuration lives in `~/.azdo-pwsh` (override it with `AZDO_PWSH_HOME`) and is separate from azdocli's own files.

| azdocli | PowerShell |
|---------|------------|
| `azdocli login` | `Connect-AzDo -Organization <org> [-Persist] [-Profile <name>] [-ApiVersion <ver>]` |
| `azdocli logout` | `Disconnect-AzDo [-Profile <name>] [-All]` |
| `azdocli project <name>` / `azdocli project` | `Set-AzDoDefaultProject -Name <name>` / `Get-AzDoDefaultProject` |
| switching organizations | `Connect-AzDo -Profile <name> ...`, then `Use-AzDoProfile <name>` |
| who am I | `Get-AzDoContext` |

Azure DevOps Server works too. Pass the collection URL (for example `https://tfs.contoso.com/tfs/DefaultCollection`). Pass `-ApiVersion` if the server is older than the 7.1 REST API. Commands that only exist in Azure DevOps Services, such as user entitlements, say so and stop.

## Conventions

- Functions are named `Verb-AzDoNoun`. Each one's help starts with `Equivalent of: azdocli ...` (`Get-Help <function>`). `Get-Command -Module AzDo` lists them all.
- Parameters generally mirror azdocli flags: `--project` is `-Project`, `--repo` is `-Repo`, `--yes` is `-Yes`, `--web` is `-Web`. Consult the command maps for supported options and differences.
- Results are PowerShell objects, not text. For JSON, pipe to `ConvertTo-Json -Depth 10`; for tables, use `Format-Table`. Present the results to the user the same way you would present azdocli output.
- Commands azdocli asks to confirm never prompt here. Without `-Yes` they stop with "Confirmation required". Confirm with the user, then re-run with `-Yes`.
- Errors carry the HTTP status and the Azure DevOps message, never the PAT.
- Non-GET redirects stop with an unknown-outcome error; inspect the target before retrying instead of replaying the request.
- `Invoke-AzDoRequest` exposes the shared authenticated transport. It is not proof of parity for workflows without dedicated helpers.

## Command maps

The implemented domains have command maps and examples. Pending domains must continue using azdocli where it is allowed:

| Area | Page |
|------|------|
| Repositories | [references/powershell/repos.md](references/powershell/repos.md) |
| Pull requests | [references/powershell/pull-requests.md](references/powershell/pull-requests.md) |
| Work items, queries and backlogs | [references/powershell/boards.md](references/powershell/boards.md) |
| Sprints, capacity, area and iteration paths | [references/powershell/planning.md](references/powershell/planning.md) |
| Pipelines | [references/powershell/pipelines.md](references/powershell/pipelines.md) |
| Classic releases | [references/powershell/releases.md](references/powershell/releases.md) |
| Azure Artifacts | [references/powershell/artifacts.md](references/powershell/artifacts.md); publishing remains blocked |
| Projects, teams, processes | [references/powershell/projects.md](references/powershell/projects.md) |
| Users | [references/powershell/users.md](references/powershell/users.md) |
| Wiki | [references/powershell/wiki.md](references/powershell/wiki.md) |
| Migration (experimental) | [references/powershell/migration.md](references/powershell/migration.md) |

## Known differences from azdocli

- **Universal Package publish** is not supported yet. The required dedup upload contract has not been established, and this backend won't guess it or run Microsoft's ArtifactTool. Publish from a machine where azdocli is allowed. Consult the parity checklist for download implementation and verification status.
- **Migration** is experimental and has only been exercised with local fixtures. It runs sequentially and has important fidelity and safety limits; read the [migration guide](references/powershell/migration.md) before using it.
- Self-update commands (`azdocli update`, `check-update`, `--version`) have no equivalent. The module updates with the skill.
- Output formats (`-o json|yaml|markdown`) are replaced by PowerShell objects. Use `ConvertTo-Json`, `ConvertTo-Csv` or `Format-Table`.

The full parity checklist, with the status of each command, is in [references/POWERSHELL-PARITY.md](references/POWERSHELL-PARITY.md).

## Tests

```powershell
pwsh -NoProfile -File <skill-dir>/tests/Run-Tests.ps1          # PowerShell 7
powershell -NoProfile -File <skill-dir>/tests/Run-Tests.ps1    # Windows PowerShell 5.1
```

The tests run offline against local HTTP fixtures and isolated local Git repositories; they need no Azure DevOps access.

## Opt-in service verification

Live Azure DevOps Services and Server verification has not been performed. Offline fixtures do not establish service interoperability or cross-platform compatibility; the CI workflow targets PowerShell 7 on Windows, macOS and Linux, plus Windows PowerShell 5.1.

For an authorized live check, sign in locally with a least-privilege PAT and select a disposable project. Begin with repository, work-item and pipeline reads. Obtain explicit permission before creating or modifying resources, including package uploads, migration, and cleanup.

Package interoperability needs independently produced packages covering empty files/directories, multiple chunks, compressed blobs and filters. Compare downloaded bytes with the producer's files and reject traversal/symlink escapes. A successful fixture download alone is not proof of interoperability. Publishing remains blocked pending reliable protocol documentation or independently obtained wire fixtures.
