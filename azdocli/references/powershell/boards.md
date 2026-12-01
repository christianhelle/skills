# Work items, queries and backlogs

Every function accepts `-Project`, defaulting to the configured project.
Load and authenticate the module as described in [setup](../../POWERSHELL.md).
Functions return objects, not azdocli's terminal rendering.

| azdocli | PowerShell |
|---|---|
| `boards work-item list` | `Get-AzDoWorkItemList [-AssignedTo U] [-All] [-State S] [-WorkItemType T] [-Limit N]` |
| `boards work-item show --id N` | `Get-AzDoWorkItem -Id N [-Web]` |
| `boards work-item create TYPE --title T` | `New-AzDoWorkItem -Type TYPE -Title T [-Parent N] [-Task T,...]` |
| `boards work-item update --id N[,N...]` | `Update-AzDoWorkItem -Id N,...` |
| `boards work-item delete --id N` | `Remove-AzDoWorkItem -Id N [-SoftDelete]` |
| `boards work-item types` | `Get-AzDoWorkItemType` |
| `boards work-item states` | `Get-AzDoWorkItemState -WorkItemType T` |
| `boards work-item comment list` | `Get-AzDoWorkItemComment -Id N [-Top N]` |
| `boards work-item comment add` | `Add-AzDoWorkItemComment -Id N -Message M` |
| `boards work-item attachment list` | `Get-AzDoWorkItemAttachment -Id N` |
| `boards work-item attachment download` | `Save-AzDoWorkItemAttachment -Id N [-Name FILE] [-Dir D]` |
| `boards work-item link list` | `Get-AzDoWorkItemLink -Id N` |
| `boards work-item link add` | `Add-AzDoWorkItemLink -Id N -Type T -Target N,... [-Comment C]` |
| `boards work-item link remove` | `Remove-AzDoWorkItemLink -Id N -Target N,... [-Type T]` |
| `boards work-item history` | `Get-AzDoWorkItemHistory -Id N [-Field F,...] [-Top N]` |
| `boards work-item move` | `Move-AzDoWorkItem -Id N (-Top \| -Before N \| -After N) [-Team T]` |
| `boards query` | `Invoke-AzDoWorkItemQuery (-Wiql Q \| -Saved NAME) [-Limit N]` |
| `boards queries` | `Get-AzDoSavedQuery [-Depth N]` |
| `boards backlog list` | `Get-AzDoBacklog [-Team T] [-Top N]` |

Creation and update accept `-Iteration`, `-Area`, `-Team`, `-AssignedTo`,
`-Effort`, `-OriginalEstimate`, `-RemainingWork`, `-CompletedWork`, `-Priority`,
`-Description` or `-DescriptionFile`, `-AcceptanceCriteria` or
`-AcceptanceCriteriaFile`, `-Tag`, `-Field 'REFERENCE_NAME=VALUE'`, and
`-Attachment`. Update additionally accepts `-Title`, `-State`, `-RemoveTag`
and `-Parent`. Arrays replace repeatable CLI flags. Text/file pairs conflict;
contents are sent unchanged, without Markdown-to-HTML conversion.

```powershell
Get-AzDoWorkItemList -AssignedTo '@me' -State Active
New-AzDoWorkItem -Type pbi -Title 'Sign up' -Iteration '@current' -Effort 5 -Task 'Design','Build'
New-AzDoWorkItem -Type bug -Title 'Crash' -DescriptionFile '.\bug.html' -Attachment '.\log.txt'
Update-AzDoWorkItem -Id 12,13 -State Done -Tag release -RemoveTag wip
Update-AzDoWorkItem -Id 12 -Field 'Microsoft.VSTS.Common.BusinessValue=50'
Get-AzDoWorkItemHistory -Id 12 -Field 'Remaining Work'
Add-AzDoWorkItemLink -Id 12 -Type related -Target 14
Invoke-AzDoWorkItemQuery -Wiql "SELECT [System.Id] FROM WorkItems WHERE [System.State] = 'Active'"
Move-AzDoWorkItem -Id 12 -Top
```

List defaults to the current user's items and a limit of 50. `-All` removes the
assignee filter. `@me` resolves to the PAT's account; `@current` resolves the
selected/default team's iteration. Type aliases include `pbi`, `bug`, `task`,
`epic` and `feature`. Effort uses the type's actual Effort, Story Points or Size
field. History selectors accept reference names, last parts or readable names,
ignoring case. Only flat saved queries are supported.

Incremental tags and parent edits retain unrelated values and relations.
Bulk updates attempt every ID, return successful items, then throw an aggregate
error for failures. Attachment downloads refuse existing files and use only
attachment basenames. Backlog moves return the observed post-write position.

Confirm deletions with the user before calling `Remove-AzDoWorkItem`; there is
no `-Yes`, matching azdocli's lack of a CLI prompt. Default deletion uses the
service recycle bin, not permanent destruction. `-SoftDelete` changes state
using upstream's type-dependent Removed/Closed behavior.

Sprint, area and iteration commands are in [planning.md](planning.md).
Offline evidence: `tests/Boards.Tests.ps1` (19 scenarios). Live verification has
not been run.
