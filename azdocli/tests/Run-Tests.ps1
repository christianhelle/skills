param([string[]] $Filter = @())
<#
Runs the offline behavioral tests for the azdocli PowerShell backend against a
local HTTP fixture server. Usage:
  pwsh -NoProfile -File azdocli/tests/Run-Tests.ps1
  powershell -NoProfile -File azdocli/tests/Run-Tests.ps1 -Filter Repos
#>
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'TestHarness.ps1')

$env:AZDO_PWSH_HOME = New-TestHome
Remove-Item Env:\AZURE_DEVOPS_EXT_PAT -ErrorAction SilentlyContinue
Import-Module (Join-Path (Split-Path -Parent $here) 'scripts/AzDo/AzDo.psm1') -Force

$Server = Start-FixtureServer
try {
    $files = Get-ChildItem -Path $here -Filter '*.Tests.ps1' | Sort-Object Name
    if ($Filter.Count -gt 0) {
        $files = $files | Where-Object { $n = $_.Name; @($Filter | Where-Object { $n -like "*$_*" }).Count -gt 0 }
    }
    foreach ($file in $files) { . $file.FullName }
} finally {
    Stop-FixtureServer $Server
    Remove-Item -Recurse -Force $env:AZDO_PWSH_HOME -ErrorAction SilentlyContinue
}

$summary = Get-TestSummary
Write-Host ''
Write-Host ("{0} tests, {1} failed (PowerShell {2})" -f $summary.Total, $summary.Failed, $PSVersionTable.PSVersion)
if ($summary.Failed -gt 0) {
    $summary.Failures | ForEach-Object { Write-Host " - $($_.Name): $($_.Error)" -ForegroundColor Red }
    exit 1
}
exit 0
