$script:MigrationPhaseOrder = @(
    'process', 'project', 'areas', 'iterations', 'teams_create', 'teams_configure', 'repos', 'wikis',
    'work_items', 'wi_links', 'wi_attachments', 'wi_comments', 'prs', 'variable_groups',
    'service_connections', 'pipelines_yaml', 'pipelines_classic', 'test_plans', 'dashboards'
)
$script:MigrationPhaseHandlers = @{
    process = 'Invoke-MigrationProcessPhaseInternal'; project = 'Invoke-MigrationProjectPhaseInternal'
    areas = 'Invoke-MigrationAreasPhaseInternal'; iterations = 'Invoke-MigrationIterationsPhaseInternal'
    teams_create = 'Invoke-MigrationTeamsCreatePhaseInternal'; teams_configure = 'Invoke-MigrationTeamsConfigurePhaseInternal'
    service_connections = 'Invoke-MigrationServiceConnectionsPhaseInternal'
    variable_groups = 'Invoke-MigrationVariableGroupsPhaseInternal'
    test_plans = 'Invoke-MigrationTestPlansPhaseInternal'
    dashboards = 'Invoke-MigrationDashboardsPhaseInternal'
    work_items = 'Invoke-MigrationWorkItemsPhaseInternal'
    wi_links = 'Invoke-MigrationWorkItemLinksPhaseInternal'
    wi_comments = 'Invoke-MigrationWorkItemCommentsPhaseInternal'
    wi_attachments = 'Invoke-MigrationWorkItemAttachmentsPhaseInternal'
    repos = 'Invoke-MigrationReposPhaseInternal'
    wikis = 'Invoke-MigrationWikisPhaseInternal'
    prs = 'Invoke-MigrationPullRequestsPhaseInternal'
    pipelines_yaml = 'Invoke-MigrationYamlPipelinesPhaseInternal'
    pipelines_classic = 'Invoke-MigrationClassicPipelinesPhaseInternal'
}
$script:MigrationFidelity = @{
    process = 'upstream export placeholder; process customizations are not imported'; project = 'recreated; compatible target process required'
    areas = 'recreated; existing paths reused'; iterations = 'recreated; existing paths reused without changing their dates'
    teams_create = 'recreated; team memberships and permissions are not migrated'; teams_configure = 'recreated; unmapped iterations require manual follow-up'
    service_connections = 'export-only; authorization parameters omitted; manual recreation required'
    variable_groups = 'recreated; secret values blanked; linked providers require manual reconfiguration'
    test_plans = 'export-only; plans suites and test cases; manual import required'
    dashboards = 'export-only; team dashboards and widget settings; manual import required'
    work_items = 'latest revision recreated; identities are text and history is summarized, not replayed'
    wi_links = 'internal links remapped; external or unmigrated links skipped with warnings'
    wi_comments = 'reposted in order with original author and date annotations; deleted comments omitted'
    wi_attachments = 'streamed and chunked; supported inline references remapped; HTML responses refused'
    repos = 'all Git refs copied to empty targets without deletion; Git LFS objects are not migrated'
    wikis = 'project wiki Git refs copied to an empty target; code wikis are not migrated'
    prs = 'active pull requests recreated; closed pull requests and commits exported'
    pipelines_yaml = 'recreated against mapped repositories and variable groups; service connections need review'
    pipelines_classic = 'classic builds and releases exported and recreated; secrets blanked; dependencies need review'
}
$script:MigrationDependencies = @{
    teams_configure = @{ Phase = 'teams_create'; Map = 'teams' }
    wi_links = @{ Phase = 'work_items'; Map = 'work_items' }
    wi_comments = @{ Phase = 'work_items'; Map = 'work_items' }
    wi_attachments = @{ Phase = 'work_items'; Map = 'work_items' }
    prs = @{ Phase = 'repos'; Map = 'repos' }
    pipelines_yaml = @{ Phase = 'repos'; Map = 'repos' }
}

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
    $lines += @('', '## Errors', '')
    foreach ($phase in $Context.State.phases) {
        foreach ($message in $phase.errors) { $lines += "- [$($phase.name)] $message" }
    }
    [IO.File]::WriteAllText((Join-Path $Context.ProjectDir 'report.md'), ($lines -join "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Get-MigrationProjectsInternal {
    param($Session)
    Invoke-AzDoSkipPagedRequest -Path '_apis/projects' -Session $Session
}

function Assert-MigrationDependenciesInternal {
    param($State, [string[]] $Selected, [string] $Running)
    $names = $Selected
    if ($Running) { $names = @($Running) }
    foreach ($name in $names) {
        if ($name -eq 'wi_comments') {
            $attachments = @($State.phases | Where-Object name -eq wi_attachments)
            if ($attachments.Count -and $attachments[0].status -in @('failed','in_progress') -and ($Running -or $Selected -notcontains 'wi_attachments')) {
                throw "Phase 'wi_comments' requires the failed wi_attachments phase to complete before copying comments"
            }
        }
        $dependency = $script:MigrationDependencies[$name]
        if (-not $dependency) { continue }
        $prior = @($State.phases | Where-Object { $_.name -eq $dependency.Phase })
        $status = $null
        if ($prior.Count) { $status = $prior[0].status }
        if ($status -eq 'done') { continue }
        if (-not $Running -and $Selected -contains $dependency.Phase) { continue }
        if ($status -notin @('failed','in_progress') -and $State.id_maps[$dependency.Map].Count -gt 0) { continue }
        throw "Phase '$name' requires $($dependency.Phase) to complete successfully or have a valid saved ID map"
    }
}

function Add-MigrationErrorInternal {
    param($Summary, [string] $Message)
    $Summary.items_failed++
    if (-not $Summary.error) { $Summary.error = $Message }
    $Summary.errors += $Message
    Write-Warning "[$($Summary.name)] $Message"
}

function Invoke-MigrationWriteInternal {
    param($Context, $Tracker, [hashtable] $Request)
    if ($Context.DryRun) { throw 'A migration dry-run attempted a target mutation' }
    $Tracker.Attempted = $true
    Invoke-AzDoRequest @Request -Session $Context.Target.Session
}

function Add-MigrationMapInternal {
    param($Tracker, [string] $Kind, [string] $Key, [string] $Value)
    if (-not $Key -or -not $Value) { throw "Migration returned an empty '$Kind' mapping" }
    $Tracker.Maps.Add(@{ Kind = $Kind; Key = $Key; Value = $Value })
}

function Invoke-MigrationItemsInternal {
    param($Context, $Summary, [object[]] $Items, [string] $Worker)
    $phase = $Summary.name
    if (-not $Context.State.phase_items.ContainsKey($phase)) { $Context.State.phase_items[$phase] = @{} }
    $done = $Context.State.phase_items[$phase]
    foreach ($item in $Items) {
        $Summary.items_total++
        $key = [string]$item.Key
        $pending = $phase + ':' + $key
        if ($done.ContainsKey($key)) {
            $Summary.items_done++
            foreach ($warning in $done[$key].warnings) { $Summary.warnings += $warning }
            continue
        }
        if ($Context.State.pending_creations.ContainsKey($pending)) {
            Add-MigrationErrorInternal $Summary "$key`: the outcome of an earlier write is unknown; inspect the target and reconcile pending_creations '$pending' before resuming"
            if ($Context.FailFast) { break }
            continue
        }
        $tracker = @{ Attempted = $false; Maps = (New-Object 'Collections.Generic.List[object]'); Warnings = @() }
        if (-not $Context.DryRun) {
            $Context.State.pending_creations[$pending] = @{ phase = $phase; key = $key; started = Get-MigrationNowInternal }
            Save-MigrationStateInternal $Context
        }
        $failed = $false
        try {
            & $Worker $Context $item.Data $tracker | Out-Null
            $done[$key] = @{ warnings = @($tracker.Warnings) }
            $Summary.items_done++
            $Context.State.pending_creations.Remove($pending)
        } catch {
            $failed = $true
            if (-not $tracker.Attempted) { $Context.State.pending_creations.Remove($pending) }
            Add-MigrationErrorInternal $Summary "$key`: $($_.Exception.Message)"
        }
        foreach ($map in $tracker.Maps) {
            if (-not $Context.State.id_maps.ContainsKey($map.Kind)) { $Context.State.id_maps[$map.Kind] = @{} }
            $Context.State.id_maps[$map.Kind][$map.Key] = $map.Value
        }
        foreach ($warning in $tracker.Warnings) { $Summary.warnings += $warning; Write-Warning "[$phase] $warning" }
        Save-MigrationStateInternal $Context
        if ($failed -and $Context.FailFast) { break }
    }
}

function Invoke-MigrationProjectPhaseInternal {
    param($Context, $Summary)
    Invoke-MigrationItemsInternal $Context $Summary @(@{ Key = $Context.SourceProject.id; Data = $null }) 'Invoke-MigrationProjectItemInternal'
}

function Invoke-MigrationProjectItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.TargetProject) {
        Add-MigrationMapInternal $Tracker projects $Context.SourceProject.id $Context.TargetProject.id
        return
    }
    $source = Invoke-AzDoRequest -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $Context.Source.Project)) -Query @{ includeCapabilities = $true } -Session $Context.Source.Session
    $template = $source.capabilities.processTemplate
    $name = $template.templateName
    if (-not $name) {
        $processes = @(Invoke-AzDoPagedRequest -Path '_apis/process/processes' -Session $Context.Source.Session)
        $name = ($processes | Where-Object { $_.id -eq $template.templateTypeId } | Select-Object -First 1).name
    }
    if (-not $name) { throw 'Could not resolve the source process name; refusing to guess target capabilities' }
    $compatible = @(Invoke-AzDoPagedRequest -Path '_apis/process/processes' -Session $Context.Target.Session | Where-Object { $_.name -eq $name })
    if ($compatible.Count -ne 1) { throw "Target needs exactly one compatible process named '$name'; process customizations are not imported" }
    $versionControl = $source.capabilities.versioncontrol.sourceControlType
    if (-not $versionControl) { throw 'The source project has no version-control capability' }
    $visibility = $Context.SourceProject.visibility
    if (-not $visibility -or $visibility -eq 'unchanged') { $visibility = 'private' }
    $body = @{
        name = $Context.Target.Project; description = $Context.SourceProject.description; visibility = $visibility
        capabilities = @{ processTemplate = @{ templateTypeId = $compatible[0].id }; versioncontrol = @{ sourceControlType = $versionControl } }
    }
    if ($Context.DryRun) { $Tracker.Warnings += "Would create project '$($Context.Target.Project)' using existing target process '$name'"; return }
    $operation = Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'POST'; Path = '_apis/projects'; Body = $body }
    if (-not $operation.id) { throw 'Project creation returned no operation ID; inspect the target before resuming' }
    for ($attempt = 0; $attempt -lt 150; $attempt++) {
        $status = Invoke-AzDoRequest -Path ('_apis/operations/' + (ConvertTo-AzDoSegment $operation.id)) -Session $Context.Target.Session
        if ($status.status -eq 'succeeded') { break }
        if ($status.status -in @('failed','cancelled')) { throw "Project creation $($status.status): $($status.resultMessage)" }
        Start-Sleep -Seconds 2
    }
    if ($status.status -ne 'succeeded') { throw 'Project creation has not completed; inspect its operation before resuming' }
    $Context.TargetProject = Get-MigrationProjectsInternal $Context.Target.Session | Where-Object { $_.name -eq $Context.Target.Project } | Select-Object -First 1
    if (-not $Context.TargetProject) { throw 'The created project is not visible yet; inspect it before resuming' }
    $Context.State.identity.target_project_id = $Context.TargetProject.id
    Add-MigrationMapInternal $Tracker projects $Context.SourceProject.id $Context.TargetProject.id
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
                        items_total = 0; items_done = 0; items_failed = 0; error = $null; errors = @(); warnings = @() }
                })
            }
        }
        Assert-MigrationDependenciesInternal $state $selected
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
        foreach ($side in @('source','target')) {
            $info = $context.($side + 'Project')
            $key = $side + '_project_id'
            if ($state.identity[$key] -and $state.identity[$key] -ne $info.id) { throw "The $side project identity changed; its saved ID no longer matches. Start a new migration rather than reusing old ID maps." }
            if ($info.id) { $state.identity[$key] = $info.id }
        }
        if (-not $context.TargetProject -and (-not $CreateTarget -or $selected -notcontains 'project')) {
            throw "Target project '$Target' is missing; use -CreateTarget and select the project phase"
        }
        if ($sourceConnection.Organization -eq $targetConnection.Organization -and $context.SourceProject.id -eq $context.TargetProject.id) { throw 'Source and target resolve to the same project' }
        foreach ($phase in $state.phases) {
            if ($phase.status -eq 'done') { continue }
            if ($selected -notcontains $phase.name) { $phase.status = 'skipped'; continue }
            $phase.status = 'in_progress'; $phase.fidelity = $script:MigrationFidelity[$phase.name]
            $phase.error = $null; $phase.errors = @(); $phase.warnings = @()
            $phase.items_total = 0; $phase.items_done = 0; $phase.items_failed = 0
            Save-MigrationStateInternal $context
            try {
                Assert-MigrationDependenciesInternal $state $selected -Running $phase.name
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

function Invoke-AzDoMigrateBatch {
    <# .SYNOPSIS
    Equivalent of: azdocli migrate batch
    .DESCRIPTION
    Runs a JSON manifest with separate, identity-bound state for each project.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Config, [switch] $DryRun, [switch] $FailFast, [switch] $Resume, [switch] $Yes)
    $ErrorActionPreference = 'Stop'
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Config)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Migration manifest '$Config' does not exist" }
    try { $manifest = ConvertTo-AzDoHashtable (ConvertFrom-Json ([IO.File]::ReadAllText($path))) }
    catch { throw "Migration manifest '$Config' is not valid JSON: $($_.Exception.Message)" }
    if ($manifest -isnot [System.Collections.IDictionary]) { throw 'Migration manifest must be an object' }
    foreach ($key in @('source_profile','target_profile')) {
        if ($manifest[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($manifest[$key])) { throw "Migration manifest requires '$key'" }
    }
    if ($manifest.projects -isnot [array] -or -not $manifest.projects.Count) { throw 'Migration manifest must contain a nonempty projects array' }
    $defaults = $manifest.default_options
    if ($null -eq $defaults) { $defaults = @{} }
    if ($defaults -isnot [System.Collections.IDictionary]) { throw 'Manifest default_options must be an object' }
    $output = $manifest.output_dir
    if ($null -ne $output -and ($output -isnot [string] -or [string]::IsNullOrWhiteSpace($output))) { throw 'Manifest output_dir must be a nonempty path' }
    if ($Resume -and -not $output) { throw '-Resume requires output_dir in the migration manifest' }
    if (-not $output) { $output = 'azdocli-migration-batch-' + [datetime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) }
    $plans = New-Object 'Collections.Generic.List[object]'
    $sources = @{}; $targets = @{}
    foreach ($entry in $manifest.projects) {
        if ($entry -isnot [System.Collections.IDictionary] -or $entry.source -isnot [string] -or [string]::IsNullOrWhiteSpace($entry.source)) {
            throw 'Each migration project requires a source name'
        }
        $target = $entry.target
        if ($null -eq $target) { $target = $entry.source }
        if ($target -isnot [string] -or [string]::IsNullOrWhiteSpace($target)) { throw "Project '$($entry.source)' has an invalid target name" }
        $safe = ConvertTo-MigrationSafeNameInternal $entry.source
        if ($sources.ContainsKey($safe) -or $targets.ContainsKey($target)) { throw "Project '$($entry.source)' has a duplicate output folder or target" }
        $sources[$safe] = $true; $targets[$target] = $true
        $options = $entry.options
        if ($null -eq $options) { $options = @{} }
        if ($options -isnot [System.Collections.IDictionary]) { throw "Options for '$($entry.source)' must be an object" }
        foreach ($candidate in @($defaults, $options)) {
            foreach ($key in @('create_target','fail_fast')) {
                if ($null -ne $candidate[$key] -and $candidate[$key] -isnot [bool]) { throw "Manifest option '$key' must be a boolean" }
            }
        }
        $merged = @{ create_target = [bool]$defaults.create_target -or [bool]$options.create_target }
        foreach ($key in @('concurrency','fail_fast','phases','skip_phases')) {
            $value = $options[$key]
            if ($null -eq $value) { $value = $defaults[$key] }
            $merged[$key] = $value
        }
        if ($null -eq $merged.concurrency) { $merged.concurrency = 4 }
        [int]$concurrency = 0
        if (-not [int]::TryParse([string]$merged.concurrency, [ref]$concurrency) -or $concurrency -lt 0) { throw "Invalid concurrency for '$($entry.source)'" }
        $merged.concurrency = $concurrency
        foreach ($key in @('phases','skip_phases')) {
            if ($null -eq $merged[$key]) { $merged[$key] = @() }
            if ($merged[$key] -isnot [array]) { throw "Manifest option '$key' must be an array" }
            foreach ($phase in $merged[$key]) { if ($phase -isnot [string]) { throw "Manifest option '$key' must contain phase names" } }
            [void](Get-MigrationPhaseListInternal $merged[$key])
        }
        $plans.Add(@{ Source = $entry.source; Target = $target; Options = $merged })
    }
    if (-not $DryRun) { Assert-AzDoConfirmed -Yes:$Yes -Action "migrate $($plans.Count) projects from profile '$($manifest.source_profile)' to '$($manifest.target_profile)'" }
    $failures = New-Object 'Collections.Generic.List[string]'
    foreach ($plan in $plans) {
        $options = $plan.Options
        try {
            Invoke-AzDoMigrateProject -SourceProfile $manifest.source_profile -TargetProfile $manifest.target_profile `
                -Source $plan.Source -Target $plan.Target -CreateTarget:([bool]$options.create_target) `
                -Phases $options.phases -SkipPhases $options.skip_phases -DryRun:$DryRun `
                -FailFast:([bool]$FailFast -or [bool]$options.fail_fast) -Resume:$Resume -OutputDir $output `
                -Concurrency $options.concurrency -Yes
        } catch {
            $detail = "Project '$($plan.Source)': $($_.Exception.Message)"
            $failures.Add($detail)
            Write-Warning $detail
            if ($FailFast) { throw }
        }
    }
    if ($failures.Count) { throw "Batch migration finished with $($failures.Count) project failure(s): $($failures -join '; ')" }
}
