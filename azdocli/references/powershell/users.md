# Users - PowerShell backend

User entitlements use `vsaex` and are available on Azure DevOps Services only.
Functions refuse Server organizations before sending requests.

| azdocli | PowerShell | Parameters and behavior |
|---|---|---|
| `azdocli user add --email E --license L` | `Add-AzDoUser -Email E -License L` | `none`, `earlyAdopter`, `express`, `professional`, `advanced`, `stakeholder` |
| `azdocli user list` | `Get-AzDoUser` | Follows continuation pages; excludes AAD group-rule assignments |
| `azdocli user show --id X` | `Get-AzDoUser -Id X` | Or `-Email E`, but not both |
| `azdocli user remove --id X` | `Remove-AzDoUser -Id X` | Or `-Email E`; no `-Yes`, matching the application |
| `azdocli user update --license L --id X` | `Update-AzDoUser -License L -Id X` | Or `-Email E`; returns refreshed user |

```powershell
Add-AzDoUser -Email user@company.com -License express
Get-AzDoUser | Format-Table Id, Email, DisplayName, License
Get-AzDoUser -Email user@company.com
Remove-AzDoUser -Email user@company.com # Confirm with the user first
Update-AzDoUser -Email user@company.com -License stakeholder
```

Show, remove and update require exactly one of `-Id` or `-Email`. Email searches
escape single quotes, trim whitespace, then require an exact case-insensitive
principal-name or mail-address match. No matches or ambiguous matches produce
errors rather than selecting an arbitrary user.

Results include `Id`, `Email`, `DisplayName`, `License`, `AssignmentSource`,
`Status`, `DateCreated`, `LastAccessedDate`, and the raw `Entitlement`.
Rejected add operations expose service operation errors instead of a generic
missing-entitlement message.

Offline evidence: `tests/Users.Tests.ps1`. Live service verification has not
been run.
