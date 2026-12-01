# Classic releases - PowerShell backend

Every function accepts `-Project`, falling back to the configured project.
These operations use the release-management (`vsrm`) service.

| azdocli | PowerShell |
|---|---|
| `releases definitions [--name N]` | `Get-AzDoReleaseDefinition [-Name N]` |
| `releases list` | `Get-AzDoRelease [-DefinitionId N] [-Top N]` |
| `releases show --id N` | `Show-AzDoRelease -Id N` |
| `releases create --definition-id N --build-id B` | `New-AzDoRelease -DefinitionId N -BuildId B [-ArtifactAlias A] [-Description D]` |

```powershell
Get-AzDoReleaseDefinition -Name web
Get-AzDoRelease -DefinitionId 5 -Top 10
Show-AzDoRelease -Id 87
New-AzDoRelease -DefinitionId 5 -BuildId 1234 -ArtifactAlias _web -Description Hotfix
```

Lists follow continuation pages; `-Top` stops after the requested number.
Show/create add `Stages`, containing each environment's name and status.
Creation pins the specified build to the primary Build artifact unless an
explicit Build artifact alias is supplied. Unknown aliases and a missing
primary Build artifact fail before the release is created.

Offline evidence: `tests/Releases.Tests.ps1`. Live service verification has not
been run. Creating a release can start deployments; obtain authorization first.
