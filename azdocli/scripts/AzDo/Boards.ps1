$script:BoardsTypeAliases = @{
    bug = 'Bug'; task = 'Task'; 'user-story' = 'User Story'; feature = 'Feature'; epic = 'Epic'
    pbi = 'Product Backlog Item'; 'product-backlog-item' = 'Product Backlog Item'; issue = 'Issue'
    impediment = 'Impediment'; requirement = 'Requirement'; 'test-case' = 'Test Case'
}
$script:BoardsEffortFields = @('Microsoft.VSTS.Scheduling.Effort', 'Microsoft.VSTS.Scheduling.StoryPoints', 'Microsoft.VSTS.Scheduling.Size')

function ConvertTo-BoardsIdInternal {
    param($Value)
    $number = 0
    if (-not [int]::TryParse([string]$Value, [ref]$number) -or $number -lt 1) { throw "Invalid work item ID '$Value', must be a positive number" }
    $number
}

function Get-BoardsProjectPathInternal {
    param([string] $Project, [string] $Suffix)
    (ConvertTo-AzDoSegment $Project) + $Suffix
}

function Get-BoardsWorkItemRawInternal {
    param([string] $Project, [int] $Id, [switch] $Relations)
    $query = @{}
    if ($Relations) { $query['$expand'] = 'relations' }
    Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $Project "/_apis/wit/workitems/$Id") -Query $query
}

function ConvertTo-BoardsWorkItemInternal {
    param($Item)
    if ($null -eq $Item) { return }
    $names = [ordered]@{
        Title = 'System.Title'; WorkItemType = 'System.WorkItemType'; State = 'System.State'
        IterationPath = 'System.IterationPath'; AreaPath = 'System.AreaPath'; Tags = 'System.Tags'
        OriginalEstimate = 'Microsoft.VSTS.Scheduling.OriginalEstimate'; RemainingWork = 'Microsoft.VSTS.Scheduling.RemainingWork'
        CompletedWork = 'Microsoft.VSTS.Scheduling.CompletedWork'; AcceptanceCriteria = 'Microsoft.VSTS.Common.AcceptanceCriteria'
    }
    foreach ($name in $names.Keys) { $Item | Add-Member -NotePropertyName $name -NotePropertyValue $Item.fields.($names[$name]) -Force }
    $assigned = $Item.fields.'System.AssignedTo'
    if ($assigned.displayName) { $assigned = $assigned.displayName }
    $Item | Add-Member -NotePropertyName AssignedTo -NotePropertyValue $assigned -Force
    $effort = $null
    foreach ($field in $script:BoardsEffortFields) {
        if ($null -ne $Item.fields.$field) { $effort = $Item.fields.$field; break }
    }
    $Item | Add-Member -NotePropertyName Effort -NotePropertyValue $effort -Force
    $Item
}

function ConvertTo-BoardsWiqlLiteralInternal {
    param([string] $Value)
    "'" + $Value.Replace("'", "''") + "'"
}

function Invoke-BoardsWiqlInternal {
    param([string] $Project, [string] $Wiql, [int] $Limit)
    $result = Invoke-AzDoRequest -Method POST -Path (Get-BoardsProjectPathInternal $Project '/_apis/wit/wiql') -Query @{ '$top' = $Limit } -Body @{ query = $Wiql }
    if ($result.queryType -and $result.queryType -ne 'flat') { throw 'Only flat work item queries are supported' }
    foreach ($reference in @($result.workItems | Select-Object -First $Limit)) {
        try { ConvertTo-BoardsWorkItemInternal (Get-BoardsWorkItemRawInternal $Project $reference.id) }
        catch { Write-Warning "Failed to get details for work item $($reference.id): $($_.Exception.Message)" }
    }
}

function Get-AzDoWorkItemList {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item list
    #>
    [CmdletBinding()]
    param(
        [string] $Project, [AllowEmptyString()] [string] $AssignedTo, [switch] $All,
        [string] $State, [string] $WorkItemType, [ValidateRange(1, 2147483647)] [int] $Limit = 50
    )
    if ($All -and $PSBoundParameters.ContainsKey('AssignedTo')) { throw '-AssignedTo cannot be used with -All' }
    $proj = Resolve-AzDoProject $Project
    $query = 'SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = ' + (ConvertTo-BoardsWiqlLiteralInternal $proj)
    if (-not $All) {
        if (-not $PSBoundParameters.ContainsKey('AssignedTo') -or $AssignedTo -eq '@me') { $query += ' AND [System.AssignedTo] = @Me' }
        else { $query += ' AND [System.AssignedTo] = ' + (ConvertTo-BoardsWiqlLiteralInternal $AssignedTo) }
    }
    if ($PSBoundParameters.ContainsKey('State')) { $query += ' AND [System.State] = ' + (ConvertTo-BoardsWiqlLiteralInternal $State) }
    if ($PSBoundParameters.ContainsKey('WorkItemType')) { $query += ' AND [System.WorkItemType] = ' + (ConvertTo-BoardsWiqlLiteralInternal $WorkItemType) }
    $query += ' ORDER BY [System.CreatedDate] DESC'
    Invoke-BoardsWiqlInternal $proj $query $Limit
}

function Get-AzDoWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [switch] $Web)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    if ($Web) {
        $url = (Get-AzDoContext).Organization + '/' + (ConvertTo-AzDoSegment $proj) + "/_workitems/edit/$number"
        Start-Process -FilePath $url
        return $url
    }
    ConvertTo-BoardsWorkItemInternal (Get-BoardsWorkItemRawInternal $proj $number)
}

function Resolve-BoardsTypeInternal {
    param([string] $Type)
    if ($script:BoardsTypeAliases.ContainsKey($Type)) { return $script:BoardsTypeAliases[$Type] }
    $Type
}

function Get-BoardsStatesInternal {
    param([string] $Project, [string] $Type)
    Invoke-AzDoPagedRequest -Path (Get-BoardsProjectPathInternal $Project ('/_apis/wit/workitemtypes/' + (ConvertTo-AzDoSegment $Type) + '/states'))
}

function Get-AzDoWorkItemType {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item types
    #>
    [CmdletBinding()]
    param([string] $Project)
    Invoke-AzDoPagedRequest -Path (Get-BoardsProjectPathInternal (Resolve-AzDoProject $Project) '/_apis/wit/workitemtypes')
}

function Get-AzDoWorkItemState {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item states
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string] $WorkItemType, [string] $Project)
    $type = Resolve-BoardsTypeInternal $WorkItemType
    $states = @(Get-BoardsStatesInternal (Resolve-AzDoProject $Project) $type)
    if (-not $states.Count) { throw "Work item type '$type' was not found; Get-AzDoWorkItemType lists them" }
    $states
}

function Get-AzDoWorkItemComment {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item comment list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [ValidateRange(1, 2147483647)] [int] $Top, [string] $Project)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    $query = @{}
    $count = 0
    while ($true) {
        if ($Top) { $query['$top'] = $Top - $count }
        $page = Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $proj "/_apis/wit/workItems/$number/comments") -Query $query -ApiVersion '7.1-preview.4'
        $comments = @($page.comments | Where-Object { $null -ne $_ })
        foreach ($comment in $comments) {
            if ($Top -and $count -ge $Top) { return }
            $count++
            $comment
        }
        if (-not $page.continuationToken -or -not $comments.Count -or ($Top -and $count -ge $Top)) { return }
        $query.continuationToken = $page.continuationToken
    }
}

function Add-AzDoWorkItemComment {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item comment add
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [Parameter(Mandatory)] [string] $Message, [string] $Project)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    Invoke-AzDoRequest -Method POST -Path (Get-BoardsProjectPathInternal $proj "/_apis/wit/workItems/$number/comments") -Body @{ text = $Message } -ApiVersion '7.1-preview.4'
}

function Invoke-AzDoWorkItemQuery {
    <# .SYNOPSIS
    Equivalent of: azdocli boards query
    #>
    [CmdletBinding()]
    param([string] $Wiql, [string] $Saved, [string] $Project, [ValidateRange(1, 2147483647)] [int] $Limit = 50)
    $hasWiql = $PSBoundParameters.ContainsKey('Wiql')
    $hasSaved = $PSBoundParameters.ContainsKey('Saved')
    if ($hasWiql -and $hasSaved) { throw '-Wiql cannot be used with -Saved' }
    if (-not $hasWiql -and -not $hasSaved) { throw 'Provide -Wiql or -Saved' }
    $proj = Resolve-AzDoProject $Project
    if ($hasSaved) {
        $path = ($Saved.Split('/') | Where-Object { $_ } | ForEach-Object { ConvertTo-AzDoSegment $_ }) -join '/'
        $query = Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $proj "/_apis/wit/queries/$path") -Query @{ '$expand' = 'wiql' }
        if ($query.isFolder) { throw "'$Saved' is a query folder, not a query. Use Get-AzDoSavedQuery" }
        if ($query.queryType -and $query.queryType -ne 'flat') { throw "'$Saved' is a $($query.queryType) query; only flat queries can be run with -Saved" }
        $Wiql = $query.wiql
    }
    if (-not $Wiql.Trim()) { throw 'The query has no WIQL to run' }
    Invoke-BoardsWiqlInternal $proj $Wiql $Limit
}

function ConvertTo-BoardsQueryTreeInternal {
    param($Items, [int] $Depth)
    foreach ($item in $Items) {
        [pscustomobject]@{ depth = $Depth; name = $item.name; path = $item.path; id = $item.id; isFolder = [bool]$item.isFolder; queryType = $item.queryType }
        ConvertTo-BoardsQueryTreeInternal $item.children ($Depth + 1)
    }
}

function Get-AzDoSavedQuery {
    <# .SYNOPSIS
    Equivalent of: azdocli boards queries
    #>
    [CmdletBinding()]
    param([string] $Project, [ValidateRange(1, 2)] [int] $Depth = 2)
    $proj = Resolve-AzDoProject $Project
    $result = Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $proj '/_apis/wit/queries') -Query @{ '$depth' = $Depth }
    ConvertTo-BoardsQueryTreeInternal $result.value 0
}

function Get-BoardsDefaultTeamInternal {
    param([string] $Project)
    $projectInfo = Invoke-AzDoRequest -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $Project))
    if (-not $projectInfo.defaultTeam.name) { throw "Project '$Project' has no default team; pass -Team" }
    $projectInfo.defaultTeam.name
}

function Resolve-BoardsTeamInternal {
    param([string] $Project, [string] $Team)
    if ($Team) { return $Team }
    Get-BoardsDefaultTeamInternal $Project
}

function Get-BoardsTeamPathInternal {
    param([string] $Project, [string] $Team, [string] $Suffix)
    (ConvertTo-AzDoSegment $Project) + '/' + (ConvertTo-AzDoSegment $Team) + $Suffix
}

function Get-BoardsTeamIterationsInternal {
    param([string] $Project, [string] $Team, [string] $Timeframe)
    Invoke-AzDoPagedRequest -Path (Get-BoardsTeamPathInternal $Project $Team '/_apis/work/teamsettings/iterations') -Query @{ '$timeframe' = $Timeframe }
}

function Get-BoardsCurrentIterationInternal {
    param([string] $Project, [string] $Team)
    $teamName = Resolve-BoardsTeamInternal $Project $Team
    $current = @(Get-BoardsTeamIterationsInternal $Project $teamName current | Where-Object { $_.path } | Select-Object -First 1)
    if (-not $current.Count) { throw "Team '$teamName' has no current iteration" }
    [pscustomobject]@{ Team = $teamName; Iteration = $current[0] }
}

function New-BoardsFieldOpInternal {
    param([string] $Field, $Value)
    @{ op = 'add'; path = '/fields/' + $Field.Replace('~', '~0').Replace('/', '~1'); value = $Value }
}

function New-BoardsRelationOpInternal {
    param([string] $Rel, [string] $Url, $Attributes)
    $value = @{ rel = $Rel; url = $Url }
    if ($null -ne $Attributes) { $value.attributes = $Attributes }
    @{ op = 'add'; path = '/relations/-'; value = $value }
}

function Get-BoardsWorkItemApiUrlInternal {
    param([int] $Id)
    (Get-AzDoContext).Organization + "/_apis/wit/workItems/$Id"
}

function Get-BoardsContentInternal {
    param([hashtable] $Bound)
    foreach ($pair in @(@('Description', 'DescriptionFile'), @('AcceptanceCriteria', 'AcceptanceCriteriaFile'))) {
        if ($Bound.ContainsKey($pair[0]) -and $Bound.ContainsKey($pair[1])) { throw "-$($pair[0]) cannot be used with -$($pair[1])" }
    }
    $fields = [ordered]@{}
    $names = [ordered]@{
        Title = 'System.Title'; Description = 'System.Description'; AcceptanceCriteria = 'Microsoft.VSTS.Common.AcceptanceCriteria'
        State = 'System.State'; AssignedTo = 'System.AssignedTo'; Priority = 'Microsoft.VSTS.Common.Priority'
        OriginalEstimate = 'Microsoft.VSTS.Scheduling.OriginalEstimate'; RemainingWork = 'Microsoft.VSTS.Scheduling.RemainingWork'; CompletedWork = 'Microsoft.VSTS.Scheduling.CompletedWork'
        Iteration = 'System.IterationPath'; Area = 'System.AreaPath'
    }
    foreach ($name in $names.Keys) {
        if ($Bound.ContainsKey($name)) { $fields[$names[$name]] = $Bound[$name] }
    }
    foreach ($name in @('Effort', 'OriginalEstimate', 'RemainingWork', 'CompletedWork')) {
        if (-not $Bound.ContainsKey($name)) { continue }
        $number = 0.0
        $valid = [double]::TryParse([string]$Bound[$name], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)
        if (-not $valid -or $number -lt 0 -or [double]::IsInfinity($number) -or [double]::IsNaN($number)) { throw "Expected a non-negative number for -$name" }
        if ($name -ne 'Effort') { $fields[$names[$name]] = $number }
    }
    foreach ($pair in @(@('DescriptionFile', 'System.Description'), @('AcceptanceCriteriaFile', 'Microsoft.VSTS.Common.AcceptanceCriteria'))) {
        if ($Bound.ContainsKey($pair[0])) {
            $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Bound[$pair[0]])
            try { $fields[$pair[1]] = [IO.File]::ReadAllText($path) }
            catch { throw "Failed to read '$path': $($_.Exception.Message)" }
        }
    }
    $extra = @(
        foreach ($assignment in $Bound.Field) {
            $index = $assignment.IndexOf('=')
            if ($index -lt 1 -or -not $assignment.Substring(0, $index).Trim()) { throw "Expected REFERENCE_NAME=VALUE, got '$assignment'" }
            [pscustomobject]@{ Name = $assignment.Substring(0, $index).Trim(); Value = $assignment.Substring($index + 1) }
        }
    )
    $attachments = @(
        foreach ($path in $Bound.Attachment) {
            $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path)
            try { $bytes = [IO.File]::ReadAllBytes($full) }
            catch { throw "Failed to read '$path': $($_.Exception.Message)" }
            [pscustomobject]@{ Name = [IO.Path]::GetFileName($full); Bytes = $bytes }
        }
    )
    @{ Fields = $fields; Extra = $extra; Attachments = $attachments; AttachmentOps = @() }
}

function Resolve-BoardsContentInternal {
    param([hashtable] $Bound, [hashtable] $Content, [string] $Project)
    if ($Bound.AssignedTo -eq '@me') {
        $user = (Invoke-AzDoRequest -Path '_apis/connectionData' -ApiVersion '').authenticatedUser
        $account = $user.properties.Account.'$value'
        if (-not $account) { throw 'Could not tell which account the PAT belongs to' }
        $Content.Fields['System.AssignedTo'] = $account
    }
    if ($Bound.Iteration -eq '@current') { $Content.Fields['System.IterationPath'] = (Get-BoardsCurrentIterationInternal $Project $Bound.Team).Iteration.path }
    $Content.AttachmentOps = @(
        foreach ($attachment in $Content.Attachments) {
            $uploaded = Invoke-AzDoRequest -Method POST -Path (Get-BoardsProjectPathInternal $Project '/_apis/wit/attachments') -Query @{ fileName = $attachment.Name } -RawBody $attachment.Bytes
            if (-not $uploaded.url) { throw "Attachment upload '$($attachment.Name)' returned no URL" }
            New-BoardsRelationOpInternal AttachedFile $uploaded.url @{ name = $attachment.Name }
        }
    )
}

function Get-BoardsEffortFieldInternal {
    param([string] $Project, [string] $Type)
    $fields = @(Invoke-AzDoPagedRequest -Path (Get-BoardsProjectPathInternal $Project ('/_apis/wit/workitemtypes/' + (ConvertTo-AzDoSegment $Type) + '/fields')))
    foreach ($candidate in $script:BoardsEffortFields) {
        if ($fields.referenceName -ccontains $candidate) { return $candidate }
    }
    throw "Work item type '$Type' has no Effort, Story Points or Size field; set one with -Field"
}

function Get-BoardsFieldOpsInternal {
    param([hashtable] $Content, [hashtable] $Bound, [string] $Project, [string] $Type)
    foreach ($extra in $Content.Extra) {
        if ($extra.Name -eq 'System.WorkItemType') { New-BoardsFieldOpInternal $extra.Name $extra.Value; $Type = $extra.Value }
    }
    foreach ($name in $Content.Fields.Keys) { New-BoardsFieldOpInternal $name $Content.Fields[$name] }
    if ($Bound.ContainsKey('Effort')) {
        New-BoardsFieldOpInternal (Get-BoardsEffortFieldInternal $Project $Type) ([double]$Bound.Effort)
    }
    foreach ($extra in $Content.Extra) {
        if ($extra.Name -ne 'System.WorkItemType') { New-BoardsFieldOpInternal $extra.Name $extra.Value }
    }
}

function Edit-BoardsTagsInternal {
    param([string] $Existing, [string[]] $Added, [string[]] $Removed)
    $tags = New-Object Collections.Generic.List[string]
    $remove = @($Removed | Where-Object { $null -ne $_ } | ForEach-Object { $_.Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    foreach ($tag in @($Existing.Split(';')) + @($Added | Where-Object { $null -ne $_ } | ForEach-Object { $_.Split(',') })) {
        $tag = $tag.Trim()
        if ($tag -and $remove -notcontains $tag -and @($tags.ToArray()) -notcontains $tag) { $tags.Add($tag) }
    }
    $tags.ToArray() -join '; '
}

function New-AzDoWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item create
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string] $Type, [Parameter(Mandatory)] [string] $Title, [string] $Project,
        [ValidateRange(1, 2147483647)] [int] $Parent, [string[]] $Task, [string] $Iteration, [string] $Area, [string] $Team,
        [AllowEmptyString()] [string] $AssignedTo, $Effort, $OriginalEstimate, $RemainingWork, $CompletedWork,
        [AllowEmptyString()] [string] $Description, [string] $DescriptionFile,
        [AllowEmptyString()] [string] $AcceptanceCriteria, [string] $AcceptanceCriteriaFile,
        [string[]] $Tag, [ValidateRange(1, 4)] [int] $Priority, [string[]] $Field, [string[]] $Attachment
    )
    $bound = @{} + $PSBoundParameters
    $content = Get-BoardsContentInternal $bound
    $proj = Resolve-AzDoProject $Project
    $typeName = Resolve-BoardsTypeInternal $Type
    Resolve-BoardsContentInternal $bound $content $proj
    $ops = @(Get-BoardsFieldOpsInternal $content $bound $proj $typeName)
    if ($Tag) { $ops += New-BoardsFieldOpInternal System.Tags (Edit-BoardsTagsInternal '' $Tag @()) }
    if ($Parent) { $ops += New-BoardsRelationOpInternal System.LinkTypes.Hierarchy-Reverse (Get-BoardsWorkItemApiUrlInternal $Parent) $null }
    $ops += $content.AttachmentOps
    $created = Invoke-AzDoRequest -Method POST -Path (Get-BoardsProjectPathInternal $proj ('/_apis/wit/workitems/$' + (ConvertTo-AzDoSegment $typeName))) -Body $ops -JsonPatch
    foreach ($taskTitle in $Task) {
        $taskOps = @(New-BoardsFieldOpInternal System.Title $taskTitle)
        foreach ($fieldName in @('System.IterationPath', 'System.AreaPath')) {
            if ($null -ne $created.fields.$fieldName) { $taskOps += New-BoardsFieldOpInternal $fieldName $created.fields.$fieldName }
        }
        $taskOps += New-BoardsRelationOpInternal System.LinkTypes.Hierarchy-Reverse (Get-BoardsWorkItemApiUrlInternal $created.id) $null
        try { Invoke-AzDoRequest -Method POST -Path (Get-BoardsProjectPathInternal $proj '/_apis/wit/workitems/$Task') -Body $taskOps -JsonPatch | Out-Null }
        catch { throw "Created #$($created.id) but not its task '$taskTitle': $($_.Exception.Message)" }
    }
    if ($Task) {
        try { $created = Get-BoardsWorkItemRawInternal $proj $created.id -Relations }
        catch { throw "Created #$($created.id) and its tasks but could not read them back: $($_.Exception.Message)" }
    }
    ConvertTo-BoardsWorkItemInternal $created
}

function Update-BoardsWorkItemInternal {
    param([string] $Project, [int] $Id, [object[]] $Patch)
    Invoke-AzDoRequest -Method PATCH -Path (Get-BoardsProjectPathInternal $Project "/_apis/wit/workitems/$Id") -Body $Patch -JsonPatch
}

function Get-BoardsSetParentOpsInternal {
    param($Item, [int] $ParentId)
    if ($Item.id -eq $ParentId) { throw "Work item $ParentId cannot be its own parent" }
    $relations = @($Item.relations)
    $indices = @(
        for ($i = 0; $i -lt $relations.Count; $i++) {
            if ($relations[$i].rel -eq 'System.LinkTypes.Hierarchy-Reverse') { $i }
        }
    )
    if ($indices.Count -eq 1 -and $relations[$indices[0]].url.TrimEnd('/') -match "/workitems/$ParentId$") { return }
    foreach ($index in @($indices | Sort-Object -Descending)) { @{ op = 'remove'; path = "/relations/$index" } }
    New-BoardsRelationOpInternal System.LinkTypes.Hierarchy-Reverse (Get-BoardsWorkItemApiUrlInternal $ParentId) $null
}

function Update-AzDoWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item update
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string[]] $Id, [string] $Project, [string] $Title, [string] $State,
        [string] $Iteration, [string] $Area, [string] $Team, [AllowEmptyString()] [string] $AssignedTo,
        $Effort, $OriginalEstimate, $RemainingWork, $CompletedWork, [ValidateRange(1, 4)] [int] $Priority,
        [AllowEmptyString()] [string] $Description, [string] $DescriptionFile,
        [AllowEmptyString()] [string] $AcceptanceCriteria, [string] $AcceptanceCriteriaFile,
        [string[]] $Tag, [string[]] $RemoveTag, [ValidateRange(1, 2147483647)] [int] $Parent, [string[]] $Field, [string[]] $Attachment
    )
    $ids = @($Id | ForEach-Object { $_.Split(',') } | ForEach-Object { ConvertTo-BoardsIdInternal $_ })
    $bound = @{} + $PSBoundParameters
    $content = Get-BoardsContentInternal $bound
    $proj = Resolve-AzDoProject $Project
    Resolve-BoardsContentInternal $bound $content $proj
    $updateOne = {
        param([int] $ItemId)
        $current = $null
        if ($Parent -or $Tag -or $RemoveTag -or $bound.ContainsKey('Effort')) {
            $current = Get-BoardsWorkItemRawInternal $proj $ItemId -Relations:([bool]$Parent)
        }
        $ops = @()
        if ($null -ne $current.rev) { $ops += @{ op = 'test'; path = '/rev'; value = $current.rev } }
        $ops += @(Get-BoardsFieldOpsInternal $content $bound $proj $current.fields.'System.WorkItemType')
        if ($Tag -or $RemoveTag) {
            $tags = Edit-BoardsTagsInternal $current.fields.'System.Tags' $Tag $RemoveTag
            $tagOp = New-BoardsFieldOpInternal System.Tags $tags
            if ($RemoveTag -and $current.fields.'System.Tags') {
                if ($tags) { $tagOp.op = 'replace' } else { $tagOp = @{ op = 'remove'; path = '/fields/System.Tags' } }
            }
            $ops += $tagOp
        }
        if ($Parent) { $ops += @(Get-BoardsSetParentOpsInternal $current $Parent) }
        $ops += $content.AttachmentOps
        ConvertTo-BoardsWorkItemInternal (Update-BoardsWorkItemInternal $proj $ItemId $ops)
    }
    if ($ids.Count -eq 1) { return & $updateOne $ids[0] }
    $failed = New-Object Collections.Generic.List[string]
    foreach ($itemId in $ids) {
        try { & $updateOne $itemId }
        catch {
            Write-Warning "Failed to update work item ${itemId}: $($_.Exception.Message)"
            $failed.Add("#$itemId")
        }
    }
    if ($failed.Count) { throw "$($failed.Count) of $($ids.Count) work items failed to update: $($failed -join ', ')" }
}

function Remove-AzDoWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item delete
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [switch] $SoftDelete)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    if ($SoftDelete) {
        $type = (Get-BoardsWorkItemRawInternal $proj $number).fields.'System.WorkItemType'
        $state = 'Closed'
        if (@('Task', 'User Story', 'Product Backlog Item', 'Feature', 'Epic') -ccontains $type) { $state = 'Removed' }
        Update-BoardsWorkItemInternal $proj $number @(New-BoardsFieldOpInternal System.State $state) | Out-Null
        return [pscustomobject]@{ Id = $number; Deleted = 'Soft'; State = $state }
    }
    Invoke-AzDoRequest -Method DELETE -Path (Get-BoardsProjectPathInternal $proj "/_apis/wit/workitems/$number") | Out-Null
    [pscustomobject]@{ Id = $number; Deleted = 'RecycleBin'; State = $null }
}

function Get-AzDoWorkItemAttachment {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item attachment list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    $item = Get-BoardsWorkItemRawInternal $proj $number -Relations
    foreach ($relation in $item.relations) {
        if ($relation.rel -ne 'AttachedFile') { continue }
        if ($relation.url -notmatch '/_apis/wit/attachments/([^/?&]+)') { throw "Work item $number contains an invalid attachment URL" }
        $attachmentId = $Matches[1]
        $name = $relation.attributes.name
        if (-not $name) { $name = $attachmentId }
        [pscustomobject]@{ id = $attachmentId; name = $name; size = $relation.attributes.resourceSize }
    }
}

function Save-AzDoWorkItemAttachment {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item attachment download
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [string] $Name, [string] $Dir = '.')
    $attachments = @(Get-AzDoWorkItemAttachment -Id $Id -Project $Project)
    if ($PSBoundParameters.ContainsKey('Name')) {
        $attachments = @($attachments | Where-Object { $_.name -eq $Name })
        if (-not $attachments.Count) { throw "No attachment named '$Name'" }
    }
    $root = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Dir)
    [void][IO.Directory]::CreateDirectory($root)
    $proj = Resolve-AzDoProject $Project
    foreach ($attachment in $attachments) {
        $fileName = $attachment.name.Split([char[]]@('/', '\'))[-1]
        if (-not $fileName -or $fileName -eq '.' -or $fileName -eq '..' -or $fileName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { throw "Invalid attachment file name '$fileName'" }
        $target = [IO.Path]::Combine($root, $fileName)
        if (Test-Path -LiteralPath $target) { throw "'$target' already exists; remove it or pick another -Dir" }
        [byte[]]$bytes = Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $proj ('/_apis/wit/attachments/' + (ConvertTo-AzDoSegment $attachment.id))) -Query @{ download = $true } -AsBytes
        if ($null -eq $bytes) { $bytes = New-Object byte[] 0 }
        $stream = [IO.File]::Open($target, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        Get-Item -LiteralPath $target
    }
}

$script:BoardsLinkTypes = [ordered]@{
    parent = 'System.LinkTypes.Hierarchy-Reverse'; child = 'System.LinkTypes.Hierarchy-Forward'; related = 'System.LinkTypes.Related'
    predecessor = 'System.LinkTypes.Dependency-Reverse'; successor = 'System.LinkTypes.Dependency-Forward'
    duplicate = 'System.LinkTypes.Duplicate-Forward'; 'duplicate-of' = 'System.LinkTypes.Duplicate-Reverse'
}

function Get-BoardsLinksInternal {
    param($Relations)
    $index = 0
    foreach ($relation in $Relations) {
        $type = @($script:BoardsLinkTypes.Keys | Where-Object { $script:BoardsLinkTypes[$_] -eq $relation.rel } | Select-Object -First 1)
        if ($type.Count -and $relation.url -match '/_apis/wit/workitems/(\d+)(?:$|[/?&])') {
            [pscustomobject]@{ Index = $index; linkType = $type[0]; id = [int]$Matches[1]; comment = $relation.attributes.comment }
        }
        $index++
    }
}

function Get-BoardsWorkItemBatchInternal {
    param([string] $Project, [int[]] $Ids, [string[]] $Fields, [switch] $OmitErrors)
    for ($offset = 0; $offset -lt $Ids.Count; $offset += 200) {
        $last = [Math]::Min($offset + 199, $Ids.Count - 1)
        $query = @{ ids = $Ids[$offset..$last] -join ',' }
        if ($Fields) { $query.fields = $Fields -join ',' }
        if ($OmitErrors) { $query.errorPolicy = 'omit' }
        (Invoke-AzDoRequest -Path (Get-BoardsProjectPathInternal $Project '/_apis/wit/workitems') -Query $query).value
    }
}

function Add-BoardsLinkDetailsInternal {
    param([string] $Project, [object[]] $Links)
    if (-not $Links.Count) { return }
    $items = @{}
    try {
        Get-BoardsWorkItemBatchInternal $Project @($Links.id | Sort-Object -Unique) -Fields System.Title,System.State,System.WorkItemType -OmitErrors |
            ForEach-Object { $items[[int]$_.id] = $_ }
    } catch { Write-Warning "Could not read some linked work items: $($_.Exception.Message)" }
    foreach ($link in $Links) {
        $item = $items[[int]$link.id]
        if (-not $item) { Write-Warning "Linked work item $($link.id) is unavailable" }
        [pscustomobject]@{
            linkType = $link.linkType; id = $link.id; comment = $link.comment
            workItemType = $item.fields.'System.WorkItemType'; state = $item.fields.'System.State'; title = $item.fields.'System.Title'
        }
    }
}

function Get-AzDoWorkItemLink {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item link list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    $item = Get-BoardsWorkItemRawInternal $proj $number -Relations
    Add-BoardsLinkDetailsInternal $proj @(Get-BoardsLinksInternal $item.relations)
}

function Add-AzDoWorkItemLink {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item link add
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [ValidateSet('parent','child','related','predecessor','successor','duplicate','duplicate-of')] [string] $Type,
        [Parameter(Mandatory)] [string[]] $Target, [string] $Comment, [string] $Project
    )
    $number = ConvertTo-BoardsIdInternal $Id
    $targets = @($Target | ForEach-Object { $_.Split(',') } | ForEach-Object { ConvertTo-BoardsIdInternal $_ })
    if ($targets -contains $number) { throw "Work item $number cannot be linked to itself" }
    $proj = Resolve-AzDoProject $Project
    $ops = @(foreach ($targetId in $targets) { New-BoardsRelationOpInternal $script:BoardsLinkTypes[$Type] (Get-BoardsWorkItemApiUrlInternal $targetId) @{ comment = $Comment } })
    $updated = Update-BoardsWorkItemInternal $proj $number $ops
    if (-not $updated.PSObject.Properties['relations']) { $updated = Get-BoardsWorkItemRawInternal $proj $number -Relations }
    $added = @(Get-BoardsLinksInternal $updated.relations | Where-Object { $_.linkType -eq $Type -and $targets -contains $_.id })
    foreach ($targetId in $targets) {
        if (@($added.id) -notcontains $targetId) { throw "Link update for work item $number succeeded but link to #$targetId could not be verified; inspect before retrying" }
    }
    Add-BoardsLinkDetailsInternal $proj $added
}

function Remove-AzDoWorkItemLink {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item link remove
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Id, [Parameter(Mandatory)] [string[]] $Target,
        [ValidateSet('parent','child','related','predecessor','successor','duplicate','duplicate-of')] [string] $Type, [string] $Project
    )
    $number = ConvertTo-BoardsIdInternal $Id
    $targets = @($Target | ForEach-Object { $_.Split(',') } | ForEach-Object { ConvertTo-BoardsIdInternal $_ })
    $proj = Resolve-AzDoProject $Project
    $item = Get-BoardsWorkItemRawInternal $proj $number -Relations
    $removed = @(Get-BoardsLinksInternal $item.relations | Where-Object { $targets -contains $_.id -and (-not $Type -or $_.linkType -eq $Type) })
    foreach ($targetId in $targets) {
        if (@($removed.id) -notcontains $targetId) { throw "Work item $number has no $Type link to #$targetId" }
    }
    $ops = @()
    if ($null -ne $item.rev) { $ops += @{ op = 'test'; path = '/rev'; value = $item.rev } }
    $ops += @($removed | Sort-Object Index -Descending | ForEach-Object { @{ op = 'remove'; path = "/relations/$($_.Index)" } })
    Update-BoardsWorkItemInternal $proj $number $ops | Out-Null
    Add-BoardsLinkDetailsInternal $proj $removed
}

function ConvertTo-BoardsHistoryLinksInternal {
    param($Relations)
    foreach ($relation in $Relations) {
        $name = $relation.attributes.name
        if (-not $name) { $name = $relation.rel }
        $target = $relation.url
        if ($relation.rel -ne 'Hyperlink' -and $target -match '/_apis/wit/workItems/(\d+)$') { $target = '#' + $Matches[1] }
        [pscustomobject]@{ rel = $relation.rel; name = $name; target = $target }
    }
}

function Get-AzDoWorkItemHistory {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item history
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [string[]] $Field, [ValidateRange(1, 2147483647)] [int] $Top)
    $number = ConvertTo-BoardsIdInternal $Id
    $proj = Resolve-AzDoProject $Project
    $noise = @('System.Rev','System.ChangedDate','System.ChangedBy','System.AuthorizedDate','System.RevisedDate','System.Watermark','System.AuthorizedAs','System.PersonId','System.CommentCount')
    $raw = @(Invoke-AzDoSkipPagedRequest -Path (Get-BoardsProjectPathInternal $proj "/_apis/wit/workItems/$number/updates") -PageSize 200)
    $updates = @(
        foreach ($update in $raw) {
            $changes = @(
                foreach ($property in $update.fields.PSObject.Properties) {
                    if ($noise -contains $property.Name) { continue }
                    $last = $property.Name.Split('.')[-1]
                    $name = [regex]::Replace($last, '(?<=[a-z0-9])(?=[A-Z])', ' ')
                    if ($Field -and -not @($Field | Where-Object { $_ -eq $property.Name -or $_.Replace(' ', '') -eq $last }).Count) { continue }
                    $old = $property.Value.oldValue
                    $new = $property.Value.newValue
                    if (($null -eq $old -or $old -ceq '') -and ($null -eq $new -or $new -ceq '')) { continue }
                    [pscustomobject]@{ field = $property.Name; name = $name; oldValue = $old; newValue = $new }
                }
            )
            $added = @()
            $removed = @()
            if (-not $Field) {
                $added = @(ConvertTo-BoardsHistoryLinksInternal $update.relations.added)
                $removed = @(ConvertTo-BoardsHistoryLinksInternal $update.relations.removed)
            }
            if (-not $changes.Count -and -not $added.Count -and -not $removed.Count) { continue }
            $date = $update.fields.'System.ChangedDate'.newValue
            if (-not $date -and $update.revisedDate -and ([datetime]$update.revisedDate).Year -lt 9000) { $date = $update.revisedDate }
            $author = $update.revisedBy.displayName
            if (-not $author) {
                $author = $update.fields.'System.ChangedBy'.newValue
                if ($author.displayName) { $author = $author.displayName }
            }
            [pscustomobject]@{ rev = $update.rev; date = $date; changedBy = $author; changes = $changes; linksAdded = $added; linksRemoved = $removed }
        }
    )
    $updates = @($updates | Sort-Object rev -Descending)
    if ($Top) { $updates = @($updates | Select-Object -First $Top) }
    [pscustomobject]@{ workItemId = $number; updates = $updates }
}

function Get-BoardsBacklogItemsInternal {
    param([string] $Project, [string] $Team)
    $response = Invoke-AzDoRequest -Path (Get-BoardsTeamPathInternal $Project $Team '/_apis/work/backlogs/Microsoft.RequirementCategory/workItems') -ApiVersion '7.1-preview.1'
    $order = @($response.workItems | ForEach-Object { $_.target.id } | Where-Object { $null -ne $_ })
    $items = @(Get-BoardsWorkItemBatchInternal $Project $order)
    $finished = @{}
    foreach ($type in @($items | ForEach-Object { $_.fields.'System.WorkItemType' } | Sort-Object -Unique)) {
        foreach ($state in @(Get-BoardsStatesInternal $Project $type)) {
            if ($state.category -in @('Completed', 'Removed')) { $finished["$type|$($state.name)"] = $true }
        }
    }
    $byId = @{}
    foreach ($item in $items) { $byId[[int]$item.id] = $item }
    foreach ($id in $order) {
        $item = $byId[[int]$id]
        if (-not $item) { throw "Work item $id from the backlog is unavailable; cannot determine backlog order reliably" }
        if (-not $finished["$($item.fields.'System.WorkItemType')|$($item.fields.'System.State')"]) { $item }
    }
}

function Get-AzDoBacklog {
    <# .SYNOPSIS
    Equivalent of: azdocli boards backlog list
    #>
    [CmdletBinding()]
    param([string] $Project, [string] $Team, [ValidateRange(1, 2147483647)] [int] $Top)
    $proj = Resolve-AzDoProject $Project
    $teamName = Resolve-BoardsTeamInternal $proj $Team
    $items = @(Get-BoardsBacklogItemsInternal $proj $teamName)
    if ($Top) { $items = @($items | Select-Object -First $Top) }
    $position = 0
    $rows = @(
        foreach ($item in $items) {
            $position++
            $details = ConvertTo-BoardsWorkItemInternal $item
            [pscustomobject]@{ position = $position; id = $details.id; type = $details.WorkItemType; state = $details.State; effort = $details.Effort; assignedTo = $details.AssignedTo; title = $details.Title; workItem = $details }
        }
    )
    [pscustomobject]@{ team = $teamName; workItems = $rows }
}

function Move-AzDoWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards work-item move
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $Id, [switch] $Top,
        [ValidateRange(1, 2147483647)] [int] $Before, [ValidateRange(1, 2147483647)] [int] $After,
        [string] $Team, [string] $Project
    )
    $chosen = @(@($Top.IsPresent, $PSBoundParameters.ContainsKey('Before'), $PSBoundParameters.ContainsKey('After')) | Where-Object { $_ })
    if ($chosen.Count -ne 1) { throw 'Exactly one of -Top, -Before or -After is required' }
    $target = $Before
    if ($After) { $target = $After }
    if ($target -eq $Id) { throw "Cannot move work item $Id relative to itself" }
    $proj = Resolve-AzDoProject $Project
    $teamName = Resolve-BoardsTeamInternal $proj $Team
    $order = @((Get-BoardsBacklogItemsInternal $proj $teamName).id)
    foreach ($itemId in @($Id, $target)) {
        if ($itemId -and $order -notcontains $itemId) { throw "Work item $itemId is not on the backlog" }
    }
    $others = @($order | Where-Object { $_ -ne $Id })
    $index = 0
    if ($target) {
        $index = [array]::IndexOf($others, $target)
        if ($After) { $index++ }
    }
    $previous = 0
    $next = 0
    if ($index -gt 0) { $previous = $others[$index - 1] }
    if ($index -lt $others.Count) { $next = $others[$index] }
    $body = @{ ids = @($Id); previousId = $previous; nextId = $next; parentId = 0 }
    Invoke-AzDoRequest -Method PATCH -Path (Get-BoardsTeamPathInternal $proj $teamName '/_apis/work/workitemsorder') -Body $body -ApiVersion '7.1-preview.1' | Out-Null
    $observed = @(Get-BoardsBacklogItemsInternal $proj $teamName)
    for ($i = 0; $i -lt $observed.Count; $i++) {
        if ($observed[$i].id -eq $Id) { return [pscustomobject]@{ team = $teamName; position = $i + 1; total = $observed.Count; workItem = ConvertTo-BoardsWorkItemInternal $observed[$i] } }
    }
    throw "Work item $Id was reordered but is no longer on the backlog; inspect before retrying"
}
