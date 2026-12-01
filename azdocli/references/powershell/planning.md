# Sprints, areas and iterations

Every function accepts `-Project`, defaulting to the configured project.
Sprint functions default to the project's default team; area/iteration team
functions require `-Team`. Load the module using [setup](../../POWERSHELL.md).

| azdocli | PowerShell |
|---|---|
| `boards sprint show` | `Get-AzDoSprint [-Team T]` |
| `boards sprint capacity` | `Get-AzDoSprintCapacity [-Team T]` |
| `boards sprint set-capacity` | `Set-AzDoSprintCapacity -Member U [-PerDay H [-Activity A]] [-DayOff D,...] [-Team T]` |
| `boards sprint set-days-off` | `Set-AzDoSprintDaysOff -DayOff D,... [-Team T]` |
| `boards area project list` | `Get-AzDoAreaTree [-Path P] [-Depth N]` |
| `boards area project show` | `Get-AzDoArea -Path P` |
| `boards area project create` | `New-AzDoArea -Name N [-Path PARENT]` |
| `boards area project update` | `Update-AzDoArea -Path P [-Name N] [-ChildId ID]` |
| `boards area project delete` | `Remove-AzDoArea -Path P [-ReclassifyId ID]` |
| `boards area team list` | `Get-AzDoTeamArea -Team T` |
| `boards area team add` | `Add-AzDoTeamArea -Team T -Path P [-IncludeSubAreas] [-SetAsDefault]` |
| `boards area team update` | `Update-AzDoTeamArea -Team T -Path P [-IncludeSubAreas $true\|$false] [-SetAsDefault]` |
| `boards area team remove` | `Remove-AzDoTeamArea -Team T -Path P` |
| `boards iteration project list` | `Get-AzDoIterationTree [-Path P] [-Depth N]` |
| `boards iteration project show` | `Get-AzDoIteration -Path P` |
| `boards iteration project create` | `New-AzDoIteration -Name N [-Path PARENT] [-StartDate D -FinishDate D]` |
| `boards iteration project update` | `Update-AzDoIteration -Path P [-Name N] [-ChildId ID] [-StartDate D -FinishDate D]` |
| `boards iteration project delete` | `Remove-AzDoIteration -Path P [-ReclassifyId ID]` |
| `boards iteration team list` | `Get-AzDoTeamIteration -Team T [-Timeframe current]` |
| `boards iteration team add` | `Add-AzDoTeamIteration -Team T (-Id GUID \| -Path P)` |
| `boards iteration team remove` | `Remove-AzDoTeamIteration -Team T (-Id GUID \| -Path P)` |
| `boards iteration team list-work-items` | `Get-AzDoTeamIterationWorkItem -Team T (-Id GUID \| -Path P)` |
| `boards iteration team show-default-iteration` | `Get-AzDoTeamDefaultIteration -Team T` |
| `boards iteration team set-default-iteration` | `Set-AzDoTeamDefaultIteration -Team T (-Id GUID \| -Path P \| -DefaultIterationMacro M)` |
| `boards iteration team show-backlog-iteration` | `Get-AzDoTeamBacklogIteration -Team T` |
| `boards iteration team set-backlog-iteration` | `Set-AzDoTeamBacklogIteration -Team T (-Id GUID \| -Path P)` |

```powershell
Get-AzDoSprint
Get-AzDoSprintCapacity -Team 'Team A'
Set-AzDoSprintCapacity -Member '@me' -PerDay 6 -Activity Development -DayOff '2099-11-24'
Set-AzDoSprintDaysOff -DayOff '2099-12-24..2099-12-26','2099-12-31'
New-AzDoIteration -Name 'Sprint 10' -StartDate 2099-04-01 -FinishDate 2099-04-14
Update-AzDoArea -Path 'MyProject\Team A' -ChildId 15
Add-AzDoTeamArea -Team 'Team A' -Path 'MyProject\Team A' -IncludeSubAreas -SetAsDefault
Set-AzDoTeamDefaultIteration -Team 'Team A' -DefaultIterationMacro '@CurrentIteration'
```

Paths accept absolute `\MyProject\Area\Team A` (or `Iteration`), logical
`MyProject\Team A`, or relative `Team A` forms. Tree depth defaults to 1.
Dates use `YYYY-MM-DD`; start and finish must be supplied together, in order.
`-ChildId` moves a node under the selected parent. Updates require a change.
Project root deletion, duplicate team areas and removal of the default team
area are refused. Confirm deletes with the user first; there is no `-Yes`.

Sprint results contain state summaries, totals and ordered work items.
Capacity counts the team's working days from the later of local today and the
sprint start through its finish, subtracting team and personal days off once.
It flags overallocation and lists unassigned work and work without member
capacity separately. A sprint without dates fails explicitly.

Members resolve by email/unique name, an unambiguous display name, or `@me`.
`-PerDay` is finite and between 0 and 24. `-DayOff` accepts individual dates or
inclusive ranges. Member updates need hours or days off; activity needs hours.
Each supplied collection replaces its previous values; omitted collections
are preserved. Setters return refreshed capacity; if refreshing fails after a
successful write, the error explicitly says the change was saved.

Offline evidence: `tests/Planning.Tests.ps1` (15 scenarios). Live verification
has not been run. Capacity follows the pinned upstream
[implementation](https://github.com/christianhelle/azdocli/blob/f36a02f5f88da00e35a13e72803ed71a6a552737/src/boards/capacity.rs)
and the documented
[team capacity API](https://learn.microsoft.com/en-us/rest/api/azure/devops/work/capacities/get-capacities-with-identity-ref-and-totals?view=azure-devops-rest-7.1).
