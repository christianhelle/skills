# Repositories - PowerShell backend

Every function accepts `-Project`, defaulting to the configured project.

| azdocli | PowerShell |
|---|---|
| `repos create --name N` | `New-AzDoRepository -Name N` |
| `repos list` | `Get-AzDoRepository` |
| `repos show --id NAME` | `Get-AzDoRepository -Id NAME` (exact name or ID) |
| `repos delete --id NAME [--hard] --yes` | `Remove-AzDoRepository -Id NAME [-Hard] -Yes` |
| `repos clone` | `Copy-AzDoRepository [-TargetDir D] -Yes [-Parallel] [-Concurrency N]` |
| `repos branches --id NAME` | `Get-AzDoRepositoryBranch -Id NAME [-Filter S] [-Top N]` |
| `repos commits --id NAME` | `Get-AzDoRepositoryCommit -Id NAME [-Branch B] [-Author A] [-Path P] [-Top N]` |
| `repos files --id NAME` | `Get-AzDoRepositoryItem -Id NAME [-Path P] [-Branch B] [-Recursive]` |
| `repos file --id NAME --path P` | `Get-AzDoRepositoryFile -Id NAME -Path P [-Branch B]` |

```powershell
Get-AzDoRepository -Id api
Get-AzDoRepositoryBranch -Id api -Filter release -Top 10
Get-AzDoRepositoryCommit -Id api -Branch develop -Author alice -Top 5
Get-AzDoRepositoryItem -Id api -Path /src -Recursive
Get-AzDoRepositoryFile -Id api -Path /README.md
Copy-AzDoRepository -TargetDir ./repos -Parallel -Concurrency 4 -Yes
Remove-AzDoRepository -Id old-repo -Yes # Only after confirmation
```

Commit history defaults to 25 entries; file listings default to one level below
`/`. File content is returned as text, not formatted output.

Clone requires existing Git. It uses HTTPS `remoteUrl` rather than the
application's SSH URL, with PAT authentication only in child process
`GIT_CONFIG_*` variables, never command-line arguments or config files.
Authenticated redirects are disabled to prevent credential forwarding.
Repositories without clone URLs and occupied destinations are skipped with
warnings. Unsafe destination names are rejected. Each result includes `Name`,
`Path`, `Status` (`Cloned`, `Skipped`, `Failed`) and `Error`.

Parallel concurrency defaults to four and is clamped to 1-8 with a warning.
Without `-Parallel`, cloning is serial. Clone and delete refuse without `-Yes`;
confirm in the conversation first. Hard deletion also purges the recycle bin
and cannot be undone. If purging fails, the error explicitly reports that soft
deletion already succeeded.

Offline evidence: `tests/Repos.Tests.ps1`. Live service verification has not
been run.
