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

function Resolve-MigrationLogicalPathInternal {
    param($Context, [string] $Path, [string] $Group)
    $segments = @($Path.TrimStart([char[]]@('\','/')).Split([char[]]@('\','/')))
    if (-not $segments.Count -or $segments[0] -ne $Context.Source.Project) { throw "Path '$Path' is outside the source project" }
    $root = 'Area'
    if ($Group -eq 'iterations') { $root = 'Iteration' }
    $logical = Get-PlanningLogicalPathInternal $Context.Source.Project $Path $root
    $map = $Context.State.id_maps[$Group]
    if ($map -and $map.ContainsKey($logical)) { return $map[$logical] }
    $Context.Target.Project + $logical.Substring($Context.Source.Project.Length)
}

function Resolve-MigrationIterationReferenceInternal {
    param($Context, $Data, $Reference, $Tracker)
    if (-not $Reference) { return $null }
    $path = $Reference.path
    if (-not $path -and $Reference.id) {
        $found = @($Data.SourceIterations | Where-Object { $_.Node.identifier -eq $Reference.id })
        if ($found.Count -eq 1) { $path = $found[0].Path }
    }
    if (-not $path -and $Reference.name) {
        $found = @($Data.SourceIterations | Where-Object { $_.Node.name -eq $Reference.name -or $_.Path -eq $Reference.name })
        if ($found.Count -eq 1) { $path = $found[0].Path }
    }
    if ($path) {
        $target = Resolve-MigrationLogicalPathInternal $Context $path iterations
        if ($Data.TargetIterationIds[$target]) { return $Data.TargetIterationIds[$target] }
        $map = $Context.State.id_maps.iterations
        if ($Context.DryRun -and $map -and $map.ContainsKey($path)) { return 'planned:' + $target }
    }
    $Tracker.Warnings += "Unmapped iteration '$($Reference.name)$($Reference.path)' was skipped; configure it manually"
    $null
}

function Invoke-MigrationTeamsConfigurePhaseInternal {
    param($Context, $Summary)
    $teams = $Context.State.id_maps.teams
    if (-not $teams.Count) { return }
    $sourceIterations = @(Get-MigrationClassificationRecordsInternal $Context.Source iterations)
    $targetIds = @{}
    if ($Context.State.id_maps.iteration_ids) {
        foreach ($path in $Context.State.id_maps.iteration_ids.Keys) { $targetIds[$path] = $Context.State.id_maps.iteration_ids[$path] }
    }
    if ($Context.TargetProject) {
        foreach ($entry in @(Get-MigrationClassificationRecordsInternal $Context.Target iterations)) {
            if ($entry.Node.identifier) { $targetIds[$entry.Path] = $entry.Node.identifier }
        }
    }
    $items = New-Object 'Collections.Generic.List[object]'
    foreach ($sourceTeam in @($teams.Keys | Sort-Object)) {
        $targetTeam = $teams[$sourceTeam]
        if (-not $Context.DryRun -and $targetTeam.StartsWith('planned:')) { throw 'A planned team ID cannot be used for a real migration' }
        $data = @{
            SourceTeam = $sourceTeam; TargetTeam = $targetTeam
            SourceIterations = $sourceIterations; TargetIterationIds = $targetIds
        }
        foreach ($kind in @('field_values','iterations','settings')) {
            $part = $data.Clone(); $part.Kind = $kind
            $items.Add(@{ Key = "$sourceTeam`:$kind"; Data = $part })
        }
        $sourceBase = Get-BoardsTeamPathInternal $Context.Source.Project $sourceTeam '/_apis/work/boards'
        $sourceBoards = @(Invoke-AzDoPagedRequest -Path $sourceBase -Session $Context.Source.Session)
        $targetBoards = @()
        if (-not $targetTeam.StartsWith('planned:')) {
            $targetBase = Get-BoardsTeamPathInternal $Context.Target.Project $targetTeam '/_apis/work/boards'
            $targetBoards = @(Invoke-AzDoPagedRequest -Path $targetBase -Session $Context.Target.Session)
        }
        foreach ($board in $sourceBoards) {
            $matching = @($targetBoards | Where-Object { $_.name -eq $board.name })
            if (-not $Context.DryRun -and $matching.Count -ne 1) { throw "Target team '$targetTeam' needs exactly one board named '$($board.name)'" }
            foreach ($kind in @('columns','rows')) {
                $part = $data.Clone(); $part.Kind = 'board'; $part.Part = $kind
                $part.SourceBoard = $board; $part.TargetBoard = $matching | Select-Object -First 1
                $items.Add(@{ Key = "$sourceTeam`:board:$($board.id):$kind"; Data = $part })
            }
        }
    }
    Invoke-MigrationItemsInternal $Context $Summary $items.ToArray() 'Invoke-MigrationTeamConfigureItemInternal'
}

$script:MigrationWorkItemFields = @(
    'System.Title', 'System.State', 'System.Reason', 'System.AreaPath', 'System.IterationPath',
    'System.AssignedTo', 'System.CreatedBy', 'System.CreatedDate', 'System.ChangedBy', 'System.ChangedDate',
    'System.Tags', 'System.Description', 'Microsoft.VSTS.Common.Priority', 'Microsoft.VSTS.TCM.ReproSteps',
    'Microsoft.VSTS.Common.AcceptanceCriteria'
)
$script:MigrationWorkItemIdentities = @('System.AssignedTo', 'System.CreatedBy', 'System.ChangedBy', 'System.AuthorizedAs')

function ConvertTo-MigrationIdentityInternal {
    param($Value)
    if ($Value -is [string]) { return $Value }
    if ($Value.displayName -and $Value.uniqueName) { return "$($Value.displayName) <$($Value.uniqueName)>" }
    if ($Value.displayName) { return [string]$Value.displayName }
    if ($Value.uniqueName) { return [string]$Value.uniqueName }
    $null
}

function Get-MigrationWorkItemHistoryInternal {
    param($Context, [int] $Id)
    $path = (ConvertTo-AzDoSegment $Context.Source.Project) + "/_apis/wit/workItems/$Id/updates"
    $last = New-Object 'Collections.Generic.Queue[object]'
    foreach ($update in (Invoke-AzDoSkipPagedRequest -Path $path -Session $Context.Source.Session)) {
        $last.Enqueue($update)
        if ($last.Count -gt 50) { [void]$last.Dequeue() }
    }
    $enc = { param($value) [Net.WebUtility]::HtmlEncode([string]$value) }
    $html = New-Object Text.StringBuilder
    [void]$html.Append("<hr/><div><h3>Migrated from $(& $enc $Context.Source.Organization)/$(& $enc $Context.Source.Project) work item #$Id</h3><ul>")
    foreach ($update in $last) {
        $who = ConvertTo-MigrationIdentityInternal $update.revisedBy
        if (-not $who) { $who = 'unknown' }
        $date = $update.revisedDate
        if (-not $date -or "$date" -like '9999-*') { $date = 'unknown date' }
        elseif ($date -is [datetime]) { $date = $date.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
        $changed = 'no field changes recorded'
        if ($update.fields) { $changed = @($update.fields.PSObject.Properties.Name) -join ', ' }
        [void]$html.Append("<li>Rev $(& $enc $update.rev) by $(& $enc $who) on $(& $enc $date) - fields changed: $(& $enc $changed)</li>")
    }
    [void]$html.Append('</ul></div>')
    $html.ToString()
}

function Invoke-MigrationWorkItemsPhaseInternal {
    param($Context, $Summary)
    $project = ConvertTo-AzDoSegment $Context.Source.Project
    $name = ConvertTo-BoardsWiqlLiteralInternal $Context.Source.Project
    $result = Invoke-AzDoRequest -Method POST -Path "$project/_apis/wit/wiql" -Query @{ timePrecision = $true } `
        -Body @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = $name ORDER BY [System.Id]" } -Session $Context.Source.Session
    if ($result.queryType -and $result.queryType -ne 'flat') { throw 'The source work item query did not return a flat result' }
    $items = @(foreach ($reference in $result.workItems) {
        $id = ConvertTo-BoardsIdInternal $reference.id
        @{ Key = [string]$id; Data = $id }
    })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationWorkItemItemInternal'
}

function Invoke-MigrationWorkItemItemInternal {
    param($Context, $Data, $Tracker)
    $source = (ConvertTo-AzDoSegment $Context.Source.Project) + "/_apis/wit/workitems/$Data"
    $item = Invoke-AzDoRequest -Path $source -Query @{ '$expand' = 'All' } -Session $Context.Source.Session
    if ($item.id -ne $Data -or -not $item.fields.'System.WorkItemType') { throw "Source work item $Data is missing its ID or type" }
    $fields = $item.fields
    $names = @($script:MigrationWorkItemFields) + @($fields.PSObject.Properties.Name | Where-Object { $_ -like 'Custom.*' -or $_ -like 'MyCustom.*' })
    $history = Get-MigrationWorkItemHistoryInternal $Context $Data
    $ops = @(foreach ($name in $names) {
        $value = $fields.$name
        if ($name -eq 'System.Description') { $value = [string]$value + $history }
        if ($null -eq $value) { continue }
        if ($name -in @('System.AreaPath','System.IterationPath')) {
            $kind = 'areas'
            if ($name -eq 'System.IterationPath') { $kind = 'iterations' }
            $mapping = $Context.State.id_maps[$kind]
            if ($mapping -and $mapping.ContainsKey([string]$value)) { $value = $mapping[[string]$value] }
            else {
                $Tracker.Warnings += "Work item $Data $name '$value' has no migrated path; using target project root"
                $value = $Context.Target.Project
            }
        } elseif ($script:MigrationWorkItemIdentities -contains $name) {
            $value = ConvertTo-MigrationIdentityInternal $value
            if (-not $value) { $Tracker.Warnings += "Work item $Data $name could not be represented as text"; continue }
        }
        @{ op = 'add'; path = '/fields/' + $name.Replace('~','~0').Replace('/','~1'); value = $value }
    })
    if ($Context.DryRun) { Add-MigrationMapInternal $Tracker work_items ([string]$Data) ('planned:' + $Data); return }
    $type = ConvertTo-AzDoSegment $fields.'System.WorkItemType'
    $path = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/wit/workitems/$' + $type
    $created = Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'POST'; Path = $path; Query = @{ bypassRules = $true; suppressNotifications = $true }; JsonPatch = $true; Body = $ops
    }
    Add-MigrationMapInternal $Tracker work_items ([string]$Data) ([string](ConvertTo-BoardsIdInternal $created.id))
}

function Get-MigrationWorkItemMapItemsInternal {
    param($Context)
    $map = $Context.State.id_maps.work_items
    if (-not $map) { return }
    foreach ($key in @($map.Keys | Sort-Object { [int]$_ })) {
        @{ Key = [string]$key; Data = @{ SourceId = (ConvertTo-BoardsIdInternal $key); TargetId = $map[$key] } }
    }
}

function Get-MigrationLinkIdInternal {
    param($Connection, [string] $Url)
    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { return }
    $org = [uri]$Connection.Organization
    if ($uri.GetLeftPart([UriPartial]::Authority) -ne $org.GetLeftPart([UriPartial]::Authority)) { return }
    if (-not $uri.AbsolutePath.StartsWith($org.AbsolutePath.TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase)) { return }
    $match = [regex]::Match($uri.AbsolutePath, '/_apis/wit/workitems/(\d+)/?$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($match.Success) { return $match.Groups[1].Value }
}

function Invoke-MigrationWorkItemLinksPhaseInternal {
    param($Context, $Summary)
    $items = @(Get-MigrationWorkItemMapItemsInternal $Context)
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationWorkItemLinkItemInternal'
}

function Invoke-MigrationWorkItemLinkItemInternal {
    param($Context, $Data, $Tracker)
    $source = (ConvertTo-AzDoSegment $Context.Source.Project) + "/_apis/wit/workitems/$($Data.SourceId)"
    $item = Invoke-AzDoRequest -Path $source -Query @{ '$expand' = 'Relations' } -Session $Context.Source.Session
    $wanted = @{}
    foreach ($relation in $item.relations) {
        if ($relation.rel -notlike 'System.LinkTypes.*') { continue }
        $linked = Get-MigrationLinkIdInternal $Context.Source $relation.url
        $targetId = $null
        if ($linked) { $targetId = $Context.State.id_maps.work_items[$linked] }
        if (-not $linked -or -not $targetId) {
            $Tracker.Warnings += "Work item $($Data.SourceId) link '$($relation.rel)' to '$($relation.url)' skipped: external or unmigrated work item"
            continue
        }
        $url = $Context.Target.Organization.TrimEnd('/') + '/' + (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/wit/workItems/' + $targetId
        $attrs = @{}
        foreach ($name in @('comment','isLocked')) {
            if ($null -ne $relation.attributes.$name) { $attrs[$name] = $relation.attributes.$name }
        }
        $wanted["$($relation.rel)|$targetId"] = @{ rel = $relation.rel; url = $url; attributes = $attrs }
    }
    if (-not $wanted.Count -or $Context.DryRun) { return }
    $targetId = ConvertTo-BoardsIdInternal $Data.TargetId
    $target = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/wit/workitems/$targetId"
    $current = Invoke-AzDoRequest -Path $target -Query @{ '$expand' = 'Relations' } -Session $Context.Target.Session
    foreach ($relation in $current.relations) {
        $linked = Get-MigrationLinkIdInternal $Context.Target $relation.url
        if ($linked) { $wanted.Remove("$($relation.rel)|$linked") }
    }
    if (-not $wanted.Count) { return }
    $ops = @($wanted.Values | ForEach-Object { @{ op = 'add'; path = '/relations/-'; value = $_ } })
    Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'PATCH'; Path = $target; JsonPatch = $true; Body = $ops } | Out-Null
}

function Get-MigrationAttachmentIdInternal {
    param($Connection, [string] $Url)
    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { return }
    $org = [uri]$Connection.Organization
    if ($uri.GetLeftPart([UriPartial]::Authority) -ne $org.GetLeftPart([UriPartial]::Authority)) { return }
    if (-not $uri.AbsolutePath.StartsWith($org.AbsolutePath.TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase)) { return }
    $match = [regex]::Match($uri.AbsolutePath, '/_apis/wit/attachments/([^/]+)/?$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $id = [guid]::Empty
    if ($match.Success -and [guid]::TryParse($match.Groups[1].Value, [ref]$id)) { return $id.ToString() }
}

function Convert-MigrationAttachmentReferencesInternal {
    param($Context, [string] $Text)
    $map = $Context.State.id_maps.work_item_attachments
    if (-not $Text -or -not $map) { return $Text }
    $pattern = 'https?://[^\s"''<>()[\]]+/_apis/wit/attachments/[0-9a-fA-F-]{36}(?:\?[^\s"''<>()[\]]*)?'
    [regex]::Replace($Text, $pattern, [Text.RegularExpressions.MatchEvaluator]{
        param($match)
        $id = Get-MigrationAttachmentIdInternal $Context.Source $match.Value
        if ($id -and $map.ContainsKey($id) -and $map[$id] -notlike 'planned:*') { return $map[$id] }
        $match.Value
    }, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Invoke-MigrationWorkItemAttachmentsPhaseInternal {
    param($Context, $Summary)
    $uploads = New-Object 'Collections.Generic.List[object]'
    $links = New-Object 'Collections.Generic.List[object]'
    $rewrites = New-Object 'Collections.Generic.List[object]'
    $seen = @{}
    foreach ($mapping in @(Get-MigrationWorkItemMapItemsInternal $Context)) {
        $sourceId = $mapping.Data.SourceId
        $path = (ConvertTo-AzDoSegment $Context.Source.Project) + "/_apis/wit/workitems/$sourceId"
        $item = Invoke-AzDoRequest -Path $path -Query @{ '$expand' = 'Relations' } -Session $Context.Source.Session
        foreach ($relation in $item.relations) {
            if ($relation.rel -ne 'AttachedFile') { continue }
            $id = Get-MigrationAttachmentIdInternal $Context.Source $relation.url
            if (-not $id) { throw "Work item $sourceId has an invalid or external attachment URL; no attachments were uploaded" }
            $name = $relation.attributes.name
            if (-not $name) { $name = $id }
            if (-not $seen.ContainsKey($id)) {
                $seen[$id] = $true
                $uploads.Add(@{ Key = 'upload:' + $id; Data = @{ Id = $id; Url = $relation.url; Name = $name } })
            }
            $links.Add(@{ Key = "link:$sourceId`:$id"; Data = @{
                Id = $id; SourceId = $sourceId; TargetId = $mapping.Data.TargetId
                Name = $name; Comment = $relation.attributes.comment
            } })
        }
        $rewrites.Add(@{ Key = "rewrite:$sourceId"; Data = $mapping.Data })
    }
    Invoke-MigrationItemsInternal $Context $Summary $uploads.ToArray() 'Invoke-MigrationAttachmentUploadItemInternal'
    if ($Summary.items_failed) { return }
    Invoke-MigrationItemsInternal $Context $Summary $links.ToArray() 'Invoke-MigrationAttachmentLinkItemInternal'
    if ($Summary.items_failed) { return }
    Invoke-MigrationItemsInternal $Context $Summary $rewrites.ToArray() 'Invoke-MigrationAttachmentRewriteItemInternal'
}

function Invoke-MigrationAttachmentUploadItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.DryRun) { Add-MigrationMapInternal $Tracker work_item_attachments $Data.Id ('planned:' + $Data.Id); return }
    $temporary = Join-Path $Context.ProjectDir ('attachment-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $created = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $created.Dispose()
    try {
        $download = Invoke-AzDoRequest -Url $Data.Url -Query @{ download = $true } -OutFile $temporary -IncludeHeaders -Session $Context.Source.Session
        if ($download.Headers['content-type'] -like 'text/html*') { throw 'The attachment download returned HTML; refusing a possible sign-in page' }
        $length = (Get-Item -LiteralPath $temporary).Length
        $path = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/wit/attachments'
        if ($length -le 4MB) {
            $uploaded = Invoke-MigrationWriteInternal $Context $Tracker @{
                Method = 'POST'; Path = $path; Query = @{ fileName = $Data.Name }; RawBody = [IO.File]::ReadAllBytes($temporary)
            }
        } else {
            $uploaded = Invoke-MigrationWriteInternal $Context $Tracker @{
                Method = 'POST'; Path = $path; Query = @{ fileName = $Data.Name; uploadType = 'chunked' }; RawBody = [byte[]]@()
            }
        }
        $id = Get-MigrationAttachmentIdInternal $Context.Target $uploaded.url
        if (-not $id -or $id -ne $uploaded.id) { throw 'Target attachment response did not contain matching ID and URL' }
        if ($length -gt 4MB) {
            $stream = [IO.File]::OpenRead($temporary)
            try {
                [long]$offset = 0
                while ($offset -lt $length) {
                    $count = [int][Math]::Min(4MB, $length - $offset)
                    $chunk = New-Object byte[] $count
                    $read = 0
                    while ($read -lt $count) {
                        $n = $stream.Read($chunk, $read, $count - $read)
                        if (-not $n) { throw 'The local attachment download changed during upload' }
                        $read += $n
                    }
                    $end = $offset + $count - 1
                    $result = Invoke-MigrationWriteInternal $Context $Tracker @{
                        Method = 'PUT'; Path = "$path/$id"; RawBody = $chunk
                        Headers = @{ 'Content-Range' = "bytes $offset-$end/$length" }
                    }
                    if ($result.id -and $result.id -ne $id) { throw 'Target attachment chunk response returned a different ID' }
                    $offset += $count
                }
                if ($stream.ReadByte() -ne -1) { throw 'The local attachment download changed during upload' }
            } finally { $stream.Dispose() }
        }
        Add-MigrationMapInternal $Tracker work_item_attachments $Data.Id $uploaded.url
    } finally { Remove-Item -LiteralPath $temporary -Force -ErrorAction Stop }
}

function Invoke-MigrationAttachmentLinkItemInternal {
    param($Context, $Data, $Tracker)
    $url = $Context.State.id_maps.work_item_attachments[$Data.Id]
    if (-not $url) { throw "Attachment '$($Data.Id)' has no successful target upload" }
    if ($Context.DryRun) { return }
    $id = ConvertTo-BoardsIdInternal $Data.TargetId
    $path = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/wit/workitems/$id"
    $item = Invoke-AzDoRequest -Path $path -Query @{ '$expand' = 'Relations' } -Session $Context.Target.Session
    $attachmentId = Get-MigrationAttachmentIdInternal $Context.Target $url
    foreach ($relation in $item.relations) {
        if ($relation.rel -eq 'AttachedFile' -and (Get-MigrationAttachmentIdInternal $Context.Target $relation.url) -eq $attachmentId) { return }
    }
    $attrs = @{ name = $Data.Name }
    if ($null -ne $Data.Comment) { $attrs.comment = $Data.Comment }
    $ops = @(@{ op = 'add'; path = '/relations/-'; value = @{ rel = 'AttachedFile'; url = $url; attributes = $attrs } })
    Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'PATCH'; Path = $path; Query = @{ bypassRules = $true; suppressNotifications = $true }; JsonPatch = $true; Body = $ops
    } | Out-Null
}

function Invoke-MigrationAttachmentRewriteItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.DryRun -or -not $Context.State.id_maps.work_item_attachments.Count) { return }
    $id = ConvertTo-BoardsIdInternal $Data.TargetId
    $path = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/wit/workitems/$id"
    $item = Invoke-AzDoRequest -Path $path -Session $Context.Target.Session
    $ops = @(foreach ($field in @('System.Description','Microsoft.VSTS.TCM.ReproSteps','Microsoft.VSTS.Common.AcceptanceCriteria')) {
        $original = $item.fields.$field
        if (-not $original) { continue }
        $updated = Convert-MigrationAttachmentReferencesInternal $Context $original
        if ($updated -ne $original) { @{ op = 'replace'; path = '/fields/' + $field; value = $updated } }
    })
    if (-not $ops.Count) { return }
    if (-not $item.rev) { throw "Target work item $id has no revision; refusing to overwrite concurrent edits" }
    $ops = @(@{ op = 'test'; path = '/rev'; value = $item.rev }) + $ops
    Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'PATCH'; Path = $path; Query = @{ bypassRules = $true; suppressNotifications = $true }; JsonPatch = $true; Body = $ops
    } | Out-Null
}

function Invoke-MigrationWorkItemCommentsPhaseInternal {
    param($Context, $Summary)
    $items = New-Object 'Collections.Generic.List[object]'
    foreach ($mapping in @(Get-MigrationWorkItemMapItemsInternal $Context)) {
        $sourceId = $mapping.Data.SourceId
        $path = (ConvertTo-AzDoSegment $Context.Source.Project) + "/_apis/wit/workItems/$sourceId/comments"
        $query = @{ '$top' = 200; order = 'asc' }
        $seen = @{}
        do {
            $page = Invoke-AzDoRequest -Path $path -Query $query -ApiVersion '7.1-preview.4' -Session $Context.Source.Session
            if (-not $page -or -not $page.PSObject.Properties['comments']) { throw "Work item $sourceId comments response is missing its comments collection" }
            foreach ($comment in $page.comments) {
                if ($comment.isDeleted) { continue }
                $id = ConvertTo-BoardsIdInternal $comment.id
                $items.Add(@{
                    Key = "$sourceId`:$id"
                    Data = @{ SourceId = $sourceId; TargetId = $mapping.Data.TargetId; Comment = $comment }
                })
            }
            $token = [string]$page.continuationToken
            if ($token) {
                if ($seen.ContainsKey($token)) { throw "Work item $sourceId comments returned a repeated continuation token" }
                $seen[$token] = $true
                $query.continuationToken = $token
            }
        } while ($token)
    }
    Invoke-MigrationItemsInternal $Context $Summary $items.ToArray() 'Invoke-MigrationWorkItemCommentItemInternal'
}

function Invoke-MigrationWorkItemCommentItemInternal {
    param($Context, $Data, $Tracker)
    $comment = $Data.Comment
    $key = "$($Data.SourceId):$($comment.id)"
    if ($Context.DryRun) { Add-MigrationMapInternal $Tracker work_item_comments $key ('planned:' + $key); return }
    $id = ConvertTo-BoardsIdInternal $Data.TargetId
    $author = ConvertTo-MigrationIdentityInternal $comment.createdBy
    if (-not $author) { $author = 'unknown' }
    $date = $comment.createdDate
    if (-not $date) { $date = 'unknown date' }
    elseif ($date -is [datetime]) { $date = $date.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
    $path = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/wit/workItems/$id/comments"
    $created = Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'POST'; Path = $path; Query = @{ format = 'markdown' }; ApiVersion = '7.1-preview.4'
        Body = @{ text = "[Originally by $author on $date]`n`n$(Convert-MigrationAttachmentReferencesInternal $Context $comment.text)" }
    }
    Add-MigrationMapInternal $Tracker work_item_comments $key ([string](ConvertTo-BoardsIdInternal $created.id))
}

function Invoke-MigrationDashboardsPhaseInternal {
    param($Context, $Summary)
    $teams = @(Get-MigrationTeamsInternal $Context.Source)
    $items = New-Object 'Collections.Generic.List[object]'
    foreach ($team in $teams) {
        $path = Get-BoardsTeamPathInternal $Context.Source.Project $team.id '/_apis/dashboard/dashboards'
        $dashboards = @(Invoke-AzDoPagedRequest -Path $path -ApiVersion '7.1-preview.3' -Session $Context.Source.Session)
        foreach ($dashboard in $dashboards) {
            $items.Add(@{ Key = "$($team.id):$($dashboard.id)"; Data = @{ Team = $team; Dashboard = $dashboard } })
        }
    }
    if ($items.Count) {
        $note = 'Dashboards are exported only; manual import and reference remapping are required on the target'
        $Summary.warnings += $note
        Write-Warning $note
    }
    Invoke-MigrationItemsInternal $Context $Summary $items.ToArray() 'Invoke-MigrationDashboardItemInternal'
}

function Invoke-MigrationDashboardItemInternal {
    param($Context, $Data, $Tracker)
    $path = Get-BoardsTeamPathInternal $Context.Source.Project $Data.Team.id ('/_apis/dashboard/dashboards/' + (ConvertTo-AzDoSegment $Data.Dashboard.id))
    $options = @{ ApiVersion = '7.1-preview.3'; Session = $Context.Source.Session }
    $dashboard = Invoke-AzDoRequest -Path $path @options
    $widgets = @(Invoke-AzDoPagedRequest -Path ($path + '/widgets') @options)
    $file = 'dashboard-' + (ConvertTo-MigrationSafeNameInternal $Data.Team.id) + '-' + (ConvertTo-MigrationSafeNameInternal $Data.Dashboard.id) + '.json'
    Write-MigrationJsonInternal (Join-Path (Join-Path $Context.ProjectDir 'dashboards') $file) @{
        team = @{ id = $Data.Team.id; name = $Data.Team.name }; dashboard = $dashboard; widgets = $widgets; exportOnly = $true
    }
}

function Invoke-MigrationTestPlansPhaseInternal {
    param($Context, $Summary)
    $path = (ConvertTo-AzDoSegment $Context.Source.Project) + '/_apis/testplan/plans'
    $plans = @(Invoke-AzDoPagedRequest -Path $path -Query @{ includePlanDetails = $true } -ApiVersion '7.1-preview' -Session $Context.Source.Session)
    $items = @($plans | ForEach-Object { @{ Key = [string]$_.id; Data = $_ } })
    if ($items.Count) {
        $note = 'Test plans are exported only; manual import is required on the target'
        $Summary.warnings += $note
        Write-Warning $note
    }
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationTestPlanItemInternal'
}

function Get-MigrationSuiteIdsInternal {
    param($Suites)
    foreach ($suite in $Suites) {
        if (-not $suite.id) { throw 'A source test suite has no ID; its export would be incomplete' }
        [string]$suite.id
        if ($suite.children) { Get-MigrationSuiteIdsInternal $suite.children }
    }
}

function Invoke-MigrationTestPlanItemInternal {
    param($Context, $Data, $Tracker)
    $id = ConvertTo-AzDoSegment ([string]$Data.id)
    $base = (ConvertTo-AzDoSegment $Context.Source.Project) + '/_apis/testplan/Plans/' + $id
    $options = @{ ApiVersion = '7.1-preview'; Session = $Context.Source.Session }
    $plan = Invoke-AzDoRequest -Path $base @options
    $suites = @(Invoke-AzDoPagedRequest -Path ($base + '/suites') -Query @{ expand = 'Children'; asTreeView = $true } @options)
    $cases = @(foreach ($suiteId in @(Get-MigrationSuiteIdsInternal $suites | Select-Object -Unique)) {
        $path = $base + '/Suites/' + (ConvertTo-AzDoSegment $suiteId) + '/TestCase'
        $testCases = @(Invoke-AzDoPagedRequest -Path $path -Query @{ expand = $true; isRecursive = $false } @options)
        @{ suiteId = $suiteId; testCases = $testCases }
    })
    $file = 'plan-' + (ConvertTo-MigrationSafeNameInternal ([string]$Data.id)) + '.json'
    Write-MigrationJsonInternal (Join-Path (Join-Path $Context.ProjectDir 'test-plans') $file) @{
        plan = $plan; listedPlan = $Data; suites = $suites; testCasesBySuite = $cases; exportOnly = $true
    }
}

function Invoke-MigrationVariableGroupsPhaseInternal {
    param($Context, $Summary)
    $path = (ConvertTo-AzDoSegment $Context.Source.Project) + '/_apis/distributedtask/variablegroups'
    $groups = @(Invoke-AzDoPagedRequest -Path $path -Session $Context.Source.Session)
    $items = @($groups | ForEach-Object { @{ Key = [string]$_.id; Data = $_ } })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationVariableGroupItemInternal'
}

function Invoke-MigrationVariableGroupItemInternal {
    param($Context, $Data, $Tracker)
    foreach ($variable in $Data.variables.PSObject.Properties) {
        if ($variable.Value.isSecret) { $Tracker.Warnings += "Blanked secret '$($variable.Name)' in variable group '$($Data.name)'; set it manually on the target" }
    }
    $group = Protect-PipelinesGroupInternal $Data -SecretValue ''
    $name = (ConvertTo-MigrationSafeNameInternal ([string]$Data.id)) + '.json'
    Write-MigrationJsonInternal (Join-Path (Join-Path $Context.ProjectDir 'variable-groups') $name) $group
    if ($group.type -ne 'Vsts') {
        $note = "Variable group '$($group.name)' uses linked provider '$($group.type)'; manual provider reconfiguration is required before recreation"
        $Tracker.Warnings += $note
        if (-not $Context.DryRun) { throw $note }
    }
    if ($Context.DryRun) { return }
    $body = @{
        name = $group.name; description = $group.description; type = $group.type; variables = $group.variables
        variableGroupProjectReferences = @(@{
            name = $group.name; description = $group.description
            projectReference = @{ id = $Context.TargetProject.id; name = $Context.Target.Project }
        })
    }
    $created = Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'POST'; Path = '_apis/distributedtask/variablegroups'; Body = $body }
    Add-MigrationMapInternal $Tracker variable_groups ([string]$group.id) ([string]$created.id)
}

function Invoke-MigrationServiceConnectionsPhaseInternal {
    param($Context, $Summary)
    $path = (ConvertTo-AzDoSegment $Context.Source.Project) + '/_apis/serviceendpoint/endpoints'
    $connections = @(Invoke-AzDoPagedRequest -Path $path -Query @{ includeFailed = $true; includeDetails = $true } -Session $Context.Source.Session)
    $items = @($connections | ForEach-Object { @{ Key = [string]$_.id; Data = $_ } })
    if ($items.Count) {
        $note = 'Service connections are exported only; manual recreation and authorization are required on the target'
        $Summary.warnings += $note
        Write-Warning $note
    }
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationServiceConnectionItemInternal'
}

function Invoke-MigrationServiceConnectionItemInternal {
    param($Context, $Data, $Tracker)
    $connection = Protect-PipelinesEndpointInternal $Data
    $name = (ConvertTo-MigrationSafeNameInternal $Data.id) + '.json'
    Write-MigrationJsonInternal (Join-Path (Join-Path $Context.ProjectDir 'service-connections') $name) $connection
}

function Invoke-MigrationTeamConfigureItemInternal {
    param($Context, $Data, $Tracker)
    $source = Get-BoardsTeamPathInternal $Context.Source.Project $Data.SourceTeam '/_apis/work'
    $target = Get-BoardsTeamPathInternal $Context.Target.Project $Data.TargetTeam '/_apis/work'
    switch ($Data.Kind) {
        field_values {
            $settings = Invoke-AzDoRequest -Path ($source + '/teamsettings/teamfieldvalues') -Session $Context.Source.Session
            $values = @($settings.values | ForEach-Object {
                @{ value = Resolve-MigrationLogicalPathInternal $Context $_.value areas; includeChildren = [bool]$_.includeChildren }
            })
            $body = @{ defaultValue = Resolve-MigrationLogicalPathInternal $Context $settings.defaultValue areas; values = $values }
            if (-not $Context.DryRun) { Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'PATCH'; Path = $target + '/teamsettings/teamfieldvalues'; Body = $body } | Out-Null }
        }
        iterations {
            $wanted = @(Invoke-AzDoPagedRequest -Path ($source + '/teamsettings/iterations') -Session $Context.Source.Session |
                ForEach-Object { Resolve-MigrationIterationReferenceInternal $Context $Data $_ $Tracker } | Where-Object { $_ } | Select-Object -Unique)
            if ($Context.DryRun) { return }
            $existing = @(Invoke-AzDoPagedRequest -Path ($target + '/teamsettings/iterations') -Session $Context.Target.Session | ForEach-Object id)
            foreach ($id in $wanted) {
                if ($existing -notcontains $id) { Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'POST'; Path = $target + '/teamsettings/iterations'; Body = @{ id = $id } } | Out-Null }
            }
        }

        settings {
            $settings = Invoke-AzDoRequest -Path ($source + '/teamsettings') -Session $Context.Source.Session
            $body = @{}
            foreach ($key in @('backlogVisibilities','bugsBehavior','defaultIterationMacro','workingDays')) {
                if ($null -ne $settings.$key) { $body[$key] = $settings.$key }
            }
            foreach ($key in @('backlogIteration','defaultIteration')) {
                if (-not $settings.$key) { continue }
                $id = Resolve-MigrationIterationReferenceInternal $Context $Data $settings.$key $Tracker
                if ($id) { $body[$key] = $id }
            }
            if (-not $Context.DryRun -and $body.Count) { Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'PATCH'; Path = $target + '/teamsettings'; Body = $body } | Out-Null }
        }
        board {
            $suffix = '/boards/' + (ConvertTo-AzDoSegment $Data.SourceBoard.id) + '/' + $Data.Part
            $entries = @(Invoke-AzDoPagedRequest -Path ($source + $suffix) -Session $Context.Source.Session)
            if ($Context.DryRun) { return }
            $suffix = '/boards/' + (ConvertTo-AzDoSegment $Data.TargetBoard.id) + '/' + $Data.Part
            $existing = @(Invoke-AzDoPagedRequest -Path ($target + $suffix) -Session $Context.Target.Session)
            $body = @(foreach ($entry in $entries) {
                $copy = ConvertTo-AzDoHashtable $entry
                $copy.Remove('id')
                $matching = @($existing | Where-Object { $_.name -eq $entry.name })
                if ($matching.Count -gt 1) { throw "Ambiguous target board $($Data.Part) name '$($entry.name)'" }
                if ($matching.Count) { $copy.id = $matching[0].id }
                $copy
            })
            Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'PUT'; Path = $target + $suffix; Body = $body } | Out-Null
        }
    }
}
