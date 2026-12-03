# Azure DevOps PowerShell backend for the azdocli skill.
# Pure PowerShell + .NET; no external modules or executables (Git only for clone/mirror).

$script:ModuleRoot = $PSScriptRoot
foreach ($file in Get-ChildItem -Path $PSScriptRoot -Filter '*.ps1' | Sort-Object Name) {
    . $file.FullName
}

Export-ModuleMember -Function '*-AzDo*'
