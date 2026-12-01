# Pipelines - PowerShell backend

Every function accepts `-Project`, falling back to the configured project.
These commands have the same read/queue boundary as azdocli: they do not
create, update or delete pipeline definitions.

| azdocli | PowerShell |
|---|---|
| `pipelines list` | `Get-AzDoPipeline [-Name N] [-FolderPath P] [-Top N] [-QueryOrder O] [-Repository R] [-RepositoryType T]` |
| `pipelines show` | `Show-AzDoPipeline [-Id N] [-Name N] [-FolderPath P] [-Web]` |
| `pipelines run` | `Start-AzDoPipeline [-Id N] [-Name N] [-FolderPath P] [-Branch B] [-CommitId C] [-Variables NAME=VALUE,...] [-Parameters NAME=VALUE,...] [-Web]` |
| `pipelines runs list` | `Get-AzDoPipelineRun [-PipelineIds N,...] [-Branch B] [-Top N] [-QueryOrder O] [-Reason R] [-Result R] [-Status S] [-RequestedFor U] [-Tags T,...]` |
| `pipelines runs show` | `Show-AzDoPipelineRun -Id N [-Web]` |
| `pipelines runs artifact list` | `Get-AzDoPipelineRunArtifact -RunId N` |
| `pipelines runs tag list` | `Get-AzDoPipelineRunTag -RunId N` |
| `pipelines runs logs` | `Get-AzDoPipelineRunLog -RunId N [-LogId N] [-OutFile P]` |
| `pipelines folder list` | `Get-AzDoPipelineFolder [-Path P] [-QueryOrder Asc\|Desc\|None]` |
| `pipelines variable list` | `Get-AzDoPipelineVariable [-PipelineId N] [-PipelineName N]` |
| `pipelines variable-group list` | `Get-AzDoVariableGroup [-GroupName N] [-Top N] [-QueryOrder Asc\|Desc] [-Action manage\|none\|use]` |
| `pipelines variable-group show` | `Show-AzDoVariableGroup -GroupId N` |
| `pipelines service-connection list` | `Get-AzDoServiceConnection [-Type T]` |
| `pipelines service-connection show` | `Show-AzDoServiceConnection -Id N` |

```powershell
Get-AzDoPipeline -Name 'web*' -FolderPath team/web -Top 10 -QueryOrder NameAsc
Get-AzDoPipeline -Repository owner/repo -RepositoryType github
Show-AzDoPipeline -Name web-ci -FolderPath team/web
Start-AzDoPipeline -Id 42 -Branch develop -Variables env=staging,verbose=true -Parameters image=ubuntu-latest
Get-AzDoPipelineRun -PipelineIds 42,43 -Result failed -QueryOrder QueueTimeDesc -Top 10
Get-AzDoPipelineRun -RequestedFor someone@example.com -Tags nightly,release
Get-AzDoPipelineRunLog -RunId 123 -LogId 7
Get-AzDoVariableGroup -GroupName release -QueryOrder Asc -Action use
```

`-Id` takes precedence over names. Name lookups match whole names
case-insensitively and reject ambiguity; use a folder or ID to disambiguate.
Definition list names permit wildcards. Repository types, definition/run
ordering, and run filter values are listed in [REFERENCE.md](../../REFERENCE.md#pipelines).

Branch names gain `refs/heads/`; existing `refs/heads/` and `refs/tags/` are
preserved. Assignments split on the first `=`, so values may contain `=`;
variables and template parameters are separate. A browser failure after queueing
warns without claiming that the run failed. Do not retry an uncertain queue.
`-Open` is an alias for `-Web`.

Run lists without `-Top` return the first page and warn when more exist.
With `-Top`, they follow continuation pages until that limit.
Artifacts return metadata and download URLs, not downloaded files.
Logs return either metadata, text or a file; signed log URLs are fetched
without the PAT. Variable lists show editor variables, not YAML variables.
Secret variable values are masked, and service-connection authorization
parameters are omitted.

Offline evidence: `tests/Pipelines.Tests.ps1`. Live service verification has
not been run. Queueing may trigger deployments; obtain authorization first.
