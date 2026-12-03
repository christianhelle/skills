# Projects - PowerShell backend

Import the module and sign in as described in [POWERSHELL.md](../../POWERSHELL.md).
Functions return objects; use `Format-Table` or `ConvertTo-Json` for presentation.

| azdocli | PowerShell | Parameters and behavior |
|---|---|---|
| `azdocli projects list` | `Get-AzDoProject` | Follows continuation pages |
| `azdocli projects show --project X [--open]` | `Get-AzDoProject -Project X [-Web]` | Name or ID; `-Open` aliases `-Web` |
| `azdocli projects teams` | `Get-AzDoProjectTeam` | `-Project`, `-Mine`, `-Top` |
| `azdocli projects members --team T` | `Get-AzDoProjectTeamMember -Team T` | `-Project`, `-Top`; includes administrator indicator |
| `azdocli projects processes` | `Get-AzDoProcess` | Process names, IDs and default indicator |
| `azdocli projects create --name N` | `New-AzDoProject -Name N` | `-Description`, `-SourceControl git\|tfvc`, `-Visibility private\|public`, `-Process`, `-Web` |
| `azdocli projects delete --id ID --yes` | `Remove-AzDoProject -Id ID -Yes` | Refuses deletion without confirmation |

```powershell
Get-AzDoProject | Select-Object name, id, state, visibility
Get-AzDoProject -Project MyProject -Web
Get-AzDoProjectTeam -Mine -Top 10
Get-AzDoProjectTeamMember -Team 'MyProject Team' -Project MyProject
Get-AzDoProcess | Select-Object name, id, isDefault
New-AzDoProject -Name NewProject -Description 'My new project'
New-AzDoProject -Name NewProject -SourceControl git -Visibility private -Web
$id = (Get-AzDoProject -Project NewProject).id
Remove-AzDoProject -Id $id -Yes # Only after the user confirms
```

Defaults are Git, private visibility and the organization's default process.
`-Process` accepts a process name or ID; an unknown process fails before creation.

Creation and deletion return queued operation references and are asynchronous.
With `-Web`, creation polls the project every two seconds, up to 30 times, until
it is `wellFormed`, then opens it. Deletion resolves the project first so the
confirmation error names it; a name also works for `-Id`.

Unlike the application's first-page project listing, `Get-AzDoProject` returns
all continuation pages. Offline evidence: `tests/Projects.Tests.ps1`. Live
Services and Server verification has not been run.
