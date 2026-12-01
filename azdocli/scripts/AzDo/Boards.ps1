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
