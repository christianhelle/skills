$script:MigrationPhaseOrder = @(
    'process', 'project', 'areas', 'iterations', 'teams_create', 'teams_configure', 'repos', 'wikis',
    'work_items', 'wi_links', 'wi_attachments', 'wi_comments', 'prs', 'variable_groups',
    'service_connections', 'pipelines_yaml', 'pipelines_classic', 'test_plans', 'dashboards'
)
$script:MigrationPhaseHandlers = @{ process = 'Invoke-MigrationProcessPhaseInternal' }
$script:MigrationFidelity = @{ process = 'upstream export placeholder; process customizations are not imported' }

function Get-MigrationNowInternal {
    [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-MigrationSafeNameInternal {
    param([string] $Name)
    $safe = [regex]::Replace($Name, '[^A-Za-z0-9._-]', '_')
    if (-not $safe -or $safe -in @('.', '..')) { throw "Invalid migration output name '$Name'" }
    $safe
}

function Get-MigrationPhaseListInternal {
    param([string[]] $Value)
    $result = @()
    foreach ($entry in $Value) {
        foreach ($part in $entry.Split(',')) {
            $name = $part.Trim().ToLowerInvariant()
            if (-not $name) { continue }
            if ($script:MigrationPhaseOrder -notcontains $name) { throw "Unknown migration phase '$name'" }
            if ($result -notcontains $name) { $result += $name }
        }
    }
    $result
}

function Write-MigrationJsonInternal {
    param([string] $Path, $Value)
    $parent = Split-Path -Parent $Path
    [IO.Directory]::CreateDirectory($parent) | Out-Null
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $Value -Depth 100), (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporary -Destination $Path -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -ErrorAction Stop }
    }
}

function Save-MigrationStateInternal {
    param($Context)
    $Context.State.updated = Get-MigrationNowInternal
    Write-MigrationJsonInternal $Context.StatePath $Context.State
}

function Write-MigrationReportsInternal {
    param($Context)
    Save-MigrationStateInternal $Context
    $lines = @('# Azure DevOps migration report', '', "Source: $($Context.Source.Organization)/$($Context.Source.Project)",
        "Target: $($Context.Target.Organization)/$($Context.Target.Project)", "Dry-run: $($Context.DryRun)", '',
        '| Phase | Status | Fidelity | Done | Failed | Total | Error |', '|---|---|---|---|---|---|---|')
    foreach ($phase in $Context.State.phases) {
        $errorText = ([string]$phase.error).Replace('|', '\|').Replace("`r", ' ').Replace("`n", ' ')
        $lines += "| $($phase.name) | $($phase.status) | $($phase.fidelity) | $($phase.items_done) | $($phase.items_failed) | $($phase.items_total) | $errorText |"
    }
    $lines += @('', '## Warnings and manual follow-up', '')
    foreach ($phase in $Context.State.phases) {
        foreach ($warning in $phase.warnings) { $lines += "- [$($phase.name)] $warning" }
    }
    [IO.File]::WriteAllText((Join-Path $Context.ProjectDir 'report.md'), ($lines -join "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Get-MigrationProjectsInternal {
    param($Session)
    Invoke-AzDoSkipPagedRequest -Path '_apis/projects' -Session $Session
}

function Invoke-MigrationProcessPhaseInternal {
    param($Context, $Summary)
    $note = 'Upstream process export placeholder: process customizations are not imported. A compatible target process must already exist.'
    Write-MigrationJsonInternal (Join-Path $Context.ProjectDir 'process-export.json') @{
        source_project = $Context.Source.Project; target_project = $Context.Target.Project; note = $note
    }
    $Summary.items_total = 1; $Summary.items_done = 1
    $Summary.warnings += $note
    Write-Warning $note
}

function Invoke-AzDoMigrateProject {
    <# .SYNOPSIS
    Equivalent of: azdocli migrate project
    .DESCRIPTION
    Experimental, incrementally implemented migration. Unavailable phases fail before any service request.
    Dry runs write only local state and exports. Real runs require prior user confirmation and -Yes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SourceProfile, [Parameter(Mandatory)] [string] $TargetProfile,
        [Parameter(Mandatory)] [string] $Source, [string] $Target, [switch] $CreateTarget,
        [string[]] $Phases, [string[]] $SkipPhases, [switch] $DryRun, [switch] $FailFast, [switch] $Resume,
        [string] $StateFile, [string] $OutputDir, [ValidateRange(0, 2147483647)] [int] $Concurrency = 4, [switch] $Yes
    )
    $ErrorActionPreference = 'Stop'
    if (-not $Target) { $Target = $Source }
    $include = @(Get-MigrationPhaseListInternal $Phases)
    $skip = @(Get-MigrationPhaseListInternal $SkipPhases)
    $selected = @($script:MigrationPhaseOrder | Where-Object { (-not $include.Count -or $include -contains $_) -and $skip -notcontains $_ })
    foreach ($name in $selected) {
        if (-not $script:MigrationPhaseHandlers.ContainsKey($name)) { throw "Migration phase '$name' is not implemented in the PowerShell backend yet; use azdocli where it is allowed" }
    }
    if ($Resume -and -not $OutputDir -and -not $StateFile) { throw '-Resume requires the original -OutputDir or -StateFile' }
    $sourceConnection = Get-AzDoContext -ProfileName $SourceProfile
    $targetConnection = Get-AzDoContext -ProfileName $TargetProfile
    if ($sourceConnection.Organization -eq $targetConnection.Organization -and $Source -eq $Target) { throw 'Source and target refer to the same project' }
    if (-not $OutputDir -and -not $StateFile) { $OutputDir = 'azdocli-migration-' + [datetime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) }
    $resolver = $ExecutionContext.SessionState.Path
    if ($OutputDir) { $projectDir = Join-Path ($resolver.GetUnresolvedProviderPathFromPSPath($OutputDir)) (ConvertTo-MigrationSafeNameInternal $Source) }
    else { $projectDir = Split-Path -Parent ($resolver.GetUnresolvedProviderPathFromPSPath($StateFile)) }
    if ($StateFile) { $statePath = $resolver.GetUnresolvedProviderPathFromPSPath($StateFile) }
    else { $statePath = Join-Path $projectDir 'report.json' }
    if ($Resume -and -not (Test-Path -LiteralPath $statePath -PathType Leaf)) { throw "Migration state '$statePath' not found; refusing to resume without its ID maps" }
    if (-not $DryRun) { Assert-AzDoConfirmed -Yes:$Yes -Action "migrate '$Source' to '$Target' using profiles '$SourceProfile' and '$TargetProfile'" }
    $identity = @{
        source_organization = $sourceConnection.Organization; target_organization = $targetConnection.Organization
        source_project = $Source; target_project = $Target; dry_run = [bool]$DryRun
    }
    [IO.Directory]::CreateDirectory((Split-Path -Parent $statePath)) | Out-Null
    [IO.Directory]::CreateDirectory($projectDir) | Out-Null
    $lock = [IO.File]::Open(($statePath + '.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        if (Test-Path -LiteralPath $statePath) {
            if (-not $Resume) { throw "Migration state '$statePath' already exists; use -Resume or a different output location" }
            $jsonOptions = @{}
            if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $jsonOptions.DateKind = 'String' }
            $state = ConvertTo-AzDoHashtable (ConvertFrom-Json ([IO.File]::ReadAllText($statePath)) @jsonOptions)
            if ($state.schema_version -ne 1 -or -not $state.identity) { throw 'Unsupported or invalid migration state' }
            foreach ($key in @('source_organization','target_organization','source_project','target_project')) {
                if ($state.identity[$key] -ne $identity[$key]) { throw 'The state belongs to a different migration' }
            }
            if ([bool]$state.identity.dry_run -ne [bool]$DryRun) { throw 'Cannot mix dry-run and real migration state' }
        } else {
            $state = @{
                schema_version = 1; identity = $identity; created = Get-MigrationNowInternal
                id_maps = @{}; phase_items = @{}; pending_creations = @{}
                phases = @($script:MigrationPhaseOrder | ForEach-Object {
                    @{ name = $_; status = 'pending'; fidelity = $script:MigrationFidelity[$_]
                        items_total = 0; items_done = 0; items_failed = 0; error = $null; warnings = @() }
                })
            }
        }
        $context = @{
            Source = @{ Organization = $sourceConnection.Organization; Project = $Source; Session = $sourceConnection.Session }
            Target = @{ Organization = $targetConnection.Organization; Project = $Target; Session = $targetConnection.Session }
            ProjectDir = $projectDir; StatePath = $statePath; State = $state
            DryRun = [bool]$DryRun; CreateTarget = [bool]$CreateTarget; FailFast = [bool]$FailFast; Concurrency = [Math]::Max(1, $Concurrency)
            SourceProject = $null; TargetProject = $null
        }
        $context.SourceProject = Get-MigrationProjectsInternal $context.Source.Session | Where-Object { $_.name -eq $Source } | Select-Object -First 1
        if (-not $context.SourceProject) { throw "Source project '$Source' not found" }
        $context.TargetProject = Get-MigrationProjectsInternal $context.Target.Session | Where-Object { $_.name -eq $Target } | Select-Object -First 1
        if (-not $context.TargetProject -and (-not $CreateTarget -or $selected -notcontains 'project')) {
            throw "Target project '$Target' is missing; use -CreateTarget and select the project phase"
        }
        if ($sourceConnection.Organization -eq $targetConnection.Organization -and $context.SourceProject.id -eq $context.TargetProject.id) { throw 'Source and target resolve to the same project' }
        foreach ($phase in $state.phases) {
            if ($phase.status -eq 'done') { continue }
            if ($selected -notcontains $phase.name) { $phase.status = 'skipped'; continue }
            $phase.status = 'in_progress'; $phase.error = $null; $phase.warnings = @()
            $phase.items_total = 0; $phase.items_done = 0; $phase.items_failed = 0
            Save-MigrationStateInternal $context
            try {
                & $script:MigrationPhaseHandlers[$phase.name] -Context $context -Summary $phase | Out-Null
                if ($phase.items_failed) { $phase.status = 'failed' } else { $phase.status = 'done' }
            } catch {
                $phase.status = 'failed'; $phase.error = $_.Exception.Message; $phase.items_failed++
                Write-Warning "[$($phase.name)] $($phase.error)"
            }
            Save-MigrationStateInternal $context
            if ($FailFast -and $phase.status -eq 'failed') { break }
        }
        Write-MigrationReportsInternal $context
        if (@($state.phases | Where-Object status -eq failed).Count) { throw "Migration finished with errors; inspect report.md in '$projectDir'" }
        [pscustomobject]@{
            SourceProject = $Source; TargetProject = $Target; DryRun = [bool]$DryRun
            OutputDirectory = $projectDir; StatePath = $statePath; ReportPath = Join-Path $projectDir 'report.md'
            Phases = $state.phases
        }
    } finally { $lock.Dispose() }
}
