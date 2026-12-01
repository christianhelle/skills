function Initialize-MigrationFixture {
    param([switch] $TargetMissing)
    Clear-Fixture $Server
    Disconnect-AzDo -All
    foreach ($org in 'src', 'dst') {
        Add-Route $Server -Pattern "^/$org/_apis/connectionData" -Body @{ authenticatedUser = @{ id = "$org-user"; providerDisplayName = "$org user" } }
        Connect-AzDo -Organization "$($Server.BaseUrl)/$org" -Pat (ConvertTo-SecureString "$org-pat" -AsPlainText -Force) -ProfileName $org -WarningAction SilentlyContinue | Out-Null
    }
    Add-Route $Server -Pattern '^/src/_apis/projects\?' -Body @{ value = @(@{ id = 'sp1'; name = 'Old'; description = 'Source'; visibility = 'private' }) }
    $targets = @(@{ id = 'tp1'; name = 'New' })
    if ($TargetMissing) { $targets = @() }
    Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = $targets }
    $Server.State.Requests.Clear()
    Join-Path (New-TestHome) 'migration'
}

function Invoke-MigrationFixture {
    param([hashtable] $Options)
    Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile dst -Source Old -Target New -WarningAction SilentlyContinue @Options
}

Describe 'Migration project creation' {
    It 'maps the compatible target process and waits for project creation before reporting success' {
        $out = Initialize-MigrationFixture -TargetMissing
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @(@{ id = 'tp1'; name = 'New' }) }
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @() } -Times 1
        Add-Route $Server -Pattern '^/src/_apis/projects/Old\?' -Body @{ capabilities = @{
            versioncontrol = @{ sourceControlType = 'Git' }; processTemplate = @{ templateName = 'Custom Agile'; templateTypeId = 'source-process' }
        } }
        Add-Route $Server -Pattern '^/dst/_apis/process/processes\?' -Body @{ value = @(@{ name = 'Custom Agile'; id = 'target-process' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects\?' -Body @{ id = 'op1'; status = 'queued' }
        Add-Route $Server -Pattern '^/dst/_apis/operations/op1\?' -Body @{ status = 'succeeded' }
        $result = Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Yes = $true }
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'target-process' $body.capabilities.processTemplate.templateTypeId
        Assert-Equal 'Git' $body.capabilities.versioncontrol.sourceControlType
        Assert-Equal 'Source' $body.description
        Assert-Equal 1 @(Get-Requests $Server -Pattern '/operations/op1').Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'tp1' $state.id_maps.projects.sp1
    }

    It 'journals an uncertain project create so resume cannot post a duplicate' {
        $out = Initialize-MigrationFixture -TargetMissing
        Add-Route $Server -Pattern '^/src/_apis/projects/Old\?' -Body @{ capabilities = @{
            versioncontrol = @{ sourceControlType = 'Git' }; processTemplate = @{ templateName = 'Agile'; templateTypeId = 'agile' }
        } }
        Add-Route $Server -Pattern '^/dst/_apis/process/processes\?' -Body @{ value = @(@{ name = 'Agile'; id = 'agile' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects\?' -Status 500 -Body @{ message = 'outcome unknown' }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Yes = $true } } -Like '*Migration finished with errors*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*Migration finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST).Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path (Join-Path $out 'Old') 'report.json')))
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties['project:sp1'])
        Assert-True (@($state.phases | Where-Object name -eq project)[0].error -like '*earlier write is unknown*')
    }
}

Describe 'Migration preflight and state' {
    It 'rejects unknown phases missing resume state and source-target identity collisions without requests' {
        $out = Initialize-MigrationFixture
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'bogus'; DryRun = $true; OutputDir = $out } } -Like '*Unknown migration phase*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true } } -Like '*Resume*OutputDir*StateFile*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true; OutputDir = $out } } -Like '*state*not found*'
        Assert-Throws { Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile src -Source Old -Target OLD -Phases process -DryRun -OutputDir $out } -Like '*same project*'
        Assert-Equal 0 @(Get-Requests $Server).Count
    }

    It 'keeps profiles separate and reports the upstream process placeholder as an export not an import' {
        $out = Initialize-MigrationFixture
        $result = Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out }
        Assert-Equal 'src' (Get-AzDoContext).Profile
        $requests = @(Get-Requests $Server)
        foreach ($org in 'src','dst') {
            $request = @($requests | Where-Object { $_.Path.StartsWith("/$org/") })[0]
            Assert-Equal ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$org-pat"))) $request.Headers.Authorization
        }
        Assert-Equal 0 @($requests | Where-Object Method -ne GET).Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'done' @($state.phases | Where-Object name -eq process)[0].status
        Assert-Equal 18 @($state.phases | Where-Object status -eq skipped).Count
        $export = [IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'process-export.json'))
        Assert-True ($export.Contains('not imported'))
        Assert-True (-not [IO.File]::ReadAllText($result.StatePath).Contains('src-pat'))
        Assert-True ([IO.File]::ReadAllText($result.ReportPath).Contains('export placeholder'))
    }

    It 'binds resume to identity and mode while skipping completed exports' {
        $out = Initialize-MigrationFixture
        $first = Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out } } -Like '*already exists*Resume*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; OutputDir = $out; Yes = $true } } -Like '*dry-run*'
        Assert-Throws { Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile dst -Source Old -Target Other -Phases process -DryRun -Resume -OutputDir $out } -Like '*different migration*'
        Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true; OutputDir = $out } | Out-Null
        Assert-True (Test-Path -LiteralPath $first.ReportPath)
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; OutputDir = (Join-Path $out 'real') } } -Like '*Confirmation required*'
    }

    It 'refuses a missing target before any phase unless project creation is selected' {
        $out = Initialize-MigrationFixture -TargetMissing
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out } } -Like '*Target project*CreateTarget*'
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }
}
