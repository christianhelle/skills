function Get-MigrationClassificationRouteInternal {
    param([string] $Project, [string] $Group, [string] $LogicalPath)
    $route = (ConvertTo-AzDoSegment $Project) + "/_apis/wit/classificationnodes/$Group"
    if ($LogicalPath -ne $Project) {
        foreach ($segment in $LogicalPath.Substring($Project.Length + 1).Split('\')) { $route += '/' + (ConvertTo-AzDoSegment $segment) }
    }
    $route
}

function Add-MigrationClassificationRecordsInternal {
    param($Connection, [string] $Group, $Node, [string] $Path, $Records)
    if (-not $Node.name) { throw "The $Group API returned a node without a name" }
    $children = @($Node.children | Where-Object { $_ })
    if ($Node.hasChildren -and -not $children.Count) {
        $Node = Invoke-AzDoRequest -Path (Get-MigrationClassificationRouteInternal $Connection.Project $Group $Path) -Query @{ '$depth' = 50 } -Session $Connection.Session
        $children = @($Node.children | Where-Object { $_ })
        if ($Node.hasChildren -and -not $children.Count) { throw "The service returned an incomplete classification tree at '$Path'" }
    }
    $Records.Add(@{ Path = $Path; Node = $Node })
    foreach ($child in $children) {
        if (-not $child.name -or $child.name.IndexOfAny([char[]]@('\','/')) -ge 0) { throw "Invalid classification node name '$($child.name)'" }
        Add-MigrationClassificationRecordsInternal $Connection $Group $child ($Path + '\' + $child.name) $Records
    }
}

function Get-MigrationClassificationRecordsInternal {
    param($Connection, [string] $Group)
    $root = Invoke-AzDoRequest -Path (Get-MigrationClassificationRouteInternal $Connection.Project $Group $Connection.Project) -Query @{ '$depth' = 50 } -Session $Connection.Session
    $records = New-Object 'Collections.Generic.List[object]'
    Add-MigrationClassificationRecordsInternal $Connection $Group $root $Connection.Project $records
    $records.ToArray()
}

function Invoke-MigrationClassificationPhaseInternal {
    param($Context, $Summary, [string] $Group)
    $source = @(Get-MigrationClassificationRecordsInternal $Context.Source $Group)
    $existing = @{}
    if ($Context.TargetProject) {
        foreach ($entry in @(Get-MigrationClassificationRecordsInternal $Context.Target $Group)) { $existing[$entry.Path] = $entry.Node }
    }
    $items = @(foreach ($entry in $source) {
        $targetPath = $Context.Target.Project + $entry.Path.Substring($Context.Source.Project.Length)
        $pending = $Summary.name + ':' + $entry.Path
        if ($existing.ContainsKey($targetPath) -and $Context.State.pending_creations.ContainsKey($pending)) {
            $Context.State.pending_creations.Remove($pending)
            $Summary.warnings += "Reconciled the earlier node creation by reading existing target path '$targetPath'"
            Save-MigrationStateInternal $Context
        }
        @{ Key = $entry.Path; Data = @{
            Group = $Group; SourcePath = $entry.Path; TargetPath = $targetPath; Node = $entry.Node
            Existing = $existing[$targetPath]; Root = ($entry.Path -eq $Context.Source.Project)
        } }
    })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationClassificationItemInternal'
}

function Invoke-MigrationClassificationItemInternal {
    param($Context, $Data, $Tracker)
    $target = $Data.Existing
    if (-not $target -and -not $Data.Root -and -not $Context.DryRun) {
        $separator = $Data.TargetPath.LastIndexOf('\')
        $parent = $Data.TargetPath.Substring(0, $separator)
        $kind = 'area'
        if ($Data.Group -eq 'iterations') { $kind = 'iteration' }
        $body = @{ name = $Data.Node.name; structureType = $kind }
        if ($Data.Group -eq 'iterations') {
            $attributes = @{}
            foreach ($name in @('startDate','finishDate')) {
                $date = ConvertFrom-PlanningApiDateInternal $Data.Node.attributes.$name
                if ($null -ne $date) { $attributes[$name] = Format-PlanningApiDateInternal $date }
            }
            if ($attributes.Count) { $body.attributes = $attributes }
        }
        $target = Invoke-MigrationWriteInternal $Context $Tracker @{
            Method = 'POST'; Path = Get-MigrationClassificationRouteInternal $Context.Target.Project $Data.Group $parent; Body = $body
        }
        if (-not $target.id -and -not $target.identifier) { throw "Creating '$($Data.TargetPath)' returned no node ID" }
    }
    Add-MigrationMapInternal $Tracker $Data.Group $Data.SourcePath $Data.TargetPath
    if ($Data.Group -eq 'iterations' -and $target.identifier) { Add-MigrationMapInternal $Tracker iteration_ids $Data.TargetPath $target.identifier }
}

function Invoke-MigrationAreasPhaseInternal {
    param($Context, $Summary)
    Invoke-MigrationClassificationPhaseInternal $Context $Summary areas
}

function Invoke-MigrationIterationsPhaseInternal {
    param($Context, $Summary)
    Invoke-MigrationClassificationPhaseInternal $Context $Summary iterations
}

function Get-MigrationTeamsInternal {
    param($Connection)
    Invoke-AzDoSkipPagedRequest -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $Connection.Project) + '/teams') -Session $Connection.Session
}

function Invoke-MigrationTeamsCreatePhaseInternal {
    param($Context, $Summary)
    $teams = @(Get-MigrationTeamsInternal $Context.Source)
    $existing = @{}
    if ($Context.TargetProject) {
        foreach ($team in @(Get-MigrationTeamsInternal $Context.Target)) { $existing[$team.name] = $team }
    }
    $items = @(foreach ($team in $teams) {
        if (-not $team.id -or -not $team.name) { throw 'The source returned a team without its ID or name' }
        $target = $existing[$team.name]
        if ($target) {
            $Context.State.pending_creations.Remove('teams_create:' + $team.id)
        }
        @{ Key = $team.id; Data = @{ Team = $team; Existing = $target } }
    })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationTeamCreateItemInternal'
}

function Invoke-MigrationTeamCreateItemInternal {
    param($Context, $Data, $Tracker)
    $team = $Data.Team
    $target = $Data.Existing
    if (-not $target -and $Context.DryRun) {
        Add-MigrationMapInternal $Tracker teams $team.id ('planned:' + $team.id)
        return
    }
    if (-not $target) {
        $target = Invoke-MigrationWriteInternal $Context $Tracker @{
            Method = 'POST'; Path = '_apis/projects/' + (ConvertTo-AzDoSegment $Context.Target.Project) + '/teams'
            Body = @{ name = $team.name; description = $team.description }
        }
    }
    Add-MigrationMapInternal $Tracker teams $team.id $target.id
}
