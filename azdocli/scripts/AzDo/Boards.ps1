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
