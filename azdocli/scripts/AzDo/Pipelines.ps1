$script:PipelinesApiVersion = '7.1-preview'
$script:PipelinesDefinitionOrders = @{ ModifiedAsc = 'lastModifiedAscending'; ModifiedDesc = 'lastModifiedDescending'; NameAsc = 'definitionNameAscending'; NameDesc = 'definitionNameDescending'; None = 'none' }

function ConvertTo-PipelinesFolderInternal {
    param([string] $Path)
    '\' + $Path.Replace('/', '\').Trim('\')
}

function ConvertTo-PipelinesBranchInternal {
    param([string] $Branch)
    if (-not $Branch) { return $null }
    if ($Branch.StartsWith('refs/')) { return $Branch }
    'refs/heads/' + $Branch
}

function ConvertFrom-PipelinesAssignmentInternal {
    param([string[]] $Pairs, [string] $Kind)
    $result = [ordered]@{}
    foreach ($pair in $Pairs) {
        $index = $pair.IndexOf('=')
        if ($index -lt 1) { throw "Invalid $Kind '$pair', expected NAME=VALUE" }
        $result[$pair.Substring(0, $index)] = $pair.Substring($index + 1)
    }
    $result
}

function Invoke-PipelinesPagedInternal {
    param([string] $Path, [System.Collections.IDictionary] $Query, [int] $Top, [switch] $FirstPageOnly)
    $queryCopy = [ordered]@{}
    foreach ($key in $Query.Keys) { $queryCopy[$key] = $Query[$key] }
    $count = 0
    while ($true) {
        if ($Top -gt 0) { $queryCopy['$top'] = $Top - $count }
        $page = Invoke-AzDoRequest -Path $Path -Query $queryCopy -ApiVersion $script:PipelinesApiVersion -IncludeHeaders
        $items = @($page.Data.value | Where-Object { $null -ne $_ })
        foreach ($item in $items) {
            if ($Top -gt 0 -and $count -ge $Top) { break }
            $count++
            $item
        }
        $token = $page.Headers['x-ms-continuationtoken']
        if (-not $token -or $items.Count -eq 0 -or ($Top -gt 0 -and $count -ge $Top)) { return }
        if ($FirstPageOnly -and -not $Top) { Write-Warning 'More runs exist; use -Top to list more of them.'; return }
        $queryCopy['continuationToken'] = $token
    }
}

function Resolve-PipelinesDefinitionInternal {
    param([string] $Project, [string] $Name, [string] $FolderPath, [string] $Hint = '-FolderPath or -Id')
    $query = [ordered]@{ name = $Name }
    $folder = $null
    if ($FolderPath) { $folder = ConvertTo-PipelinesFolderInternal $FolderPath; $query.path = $folder }
    $matched = @(Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $Project) + '/_apis/build/definitions') -Query $query |
        Where-Object { $_.name -eq $Name -and (-not $folder -or $_.path -eq $folder) })
    if ($matched.Count -eq 0) { throw "Pipeline '$Name' not found in project '$Project'" }
    if ($matched.Count -gt 1) { throw "More than one pipeline is named '$Name'; use $Hint" }
    [int]$matched[0].id
}

function Open-PipelinesWebInternal {
    param($Item)
    $url = $Item._links.web.href
    if (-not $url) { throw 'Azure DevOps returned no web link' }
    Start-Process $url
    $url
}

function Get-AzDoPipeline {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines list
    #>
    [CmdletBinding()]
    param(
        [string] $Project, [string] $Name, [string] $FolderPath,
        [ValidateRange(1, 2147483647)] [int] $Top,
        [ValidateSet('ModifiedAsc', 'ModifiedDesc', 'NameAsc', 'NameDesc', 'None')] [string] $QueryOrder,
        [string] $Repository,
        [ValidateSet('Bitbucket', 'Git', 'GitHub', 'GitHubEnterprise', 'Svn', 'TfsGit', 'TfsVersionControl')] [string] $RepositoryType
    )
    if ($RepositoryType -and -not $Repository) { throw '-RepositoryType requires -Repository' }
    $proj = Resolve-AzDoProject $Project
    $query = [ordered]@{ name = $Name }
    if ($FolderPath) { $query.path = ConvertTo-PipelinesFolderInternal $FolderPath }
    if ($QueryOrder) { $query.queryOrder = $script:PipelinesDefinitionOrders[$QueryOrder] }
    if ($Repository) {
        $type = 'TfsGit'
        if ($RepositoryType) {
            $type = @('Bitbucket', 'Git', 'GitHub', 'GitHubEnterprise', 'Svn', 'TfsGit', 'TfsVersionControl') |
                Where-Object { $_ -eq $RepositoryType } | Select-Object -First 1
        }
        $repositoryId = $Repository
        $guid = [guid]::Empty
        if ($type -eq 'TfsGit' -and -not [guid]::TryParse($Repository, [ref]$guid)) {
            $repoObject = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/git/repositories/' + (ConvertTo-AzDoSegment $Repository)) -ApiVersion $script:PipelinesApiVersion
            $repositoryId = $repoObject.id
        }
        $query.repositoryId = $repositoryId
        $query.repositoryType = $type
    }
    Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/build/definitions') -Query $query -Top $Top
}

function Show-AzDoPipeline {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines show
    #>
    [CmdletBinding()]
    param([ValidateRange(1, 2147483647)] [int] $Id, [string] $Name, [string] $FolderPath, [string] $Project, [Alias('Open')] [switch] $Web)
    if (-not $Id -and -not $Name) { throw 'Either -Id or -Name is required' }
    $proj = Resolve-AzDoProject $Project
    if (-not $Id) { $Id = Resolve-PipelinesDefinitionInternal $proj $Name $FolderPath }
    $definition = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $proj) + "/_apis/build/definitions/$Id") -ApiVersion $script:PipelinesApiVersion
    if ($Web) { return Open-PipelinesWebInternal $definition }
    $definition
}

function Start-AzDoPipeline {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines run
    #>
    [CmdletBinding()]
    param(
        [ValidateRange(1, 2147483647)] [int] $Id, [string] $Name, [string] $FolderPath, [string] $Project,
        [string] $Branch, [string] $CommitId, [string[]] $Variables, [string[]] $Parameters, [Alias('Open')] [switch] $Web
    )
    if (-not $Id -and -not $Name) { throw 'Either -Id or -Name is required' }
    $variableMap = ConvertFrom-PipelinesAssignmentInternal $Variables variable
    $parameterMap = ConvertFrom-PipelinesAssignmentInternal $Parameters parameter
    $proj = Resolve-AzDoProject $Project
    if (-not $Id) { $Id = Resolve-PipelinesDefinitionInternal $proj $Name $FolderPath }
    $body = [ordered]@{}
    if ($Branch -or $CommitId) {
        $self = [ordered]@{}
        if ($Branch) { $self.refName = ConvertTo-PipelinesBranchInternal $Branch }
        if ($CommitId) { $self.version = $CommitId }
        $body.resources = @{ repositories = @{ self = $self } }
    }
    if ($variableMap.Count) {
        $vars = [ordered]@{}
        foreach ($key in $variableMap.Keys) { $vars[$key] = @{ value = $variableMap[$key] } }
        $body.variables = $vars
    }
    if ($parameterMap.Count) { $body.templateParameters = $parameterMap }
    $run = Invoke-AzDoRequest -Method POST -Path ((ConvertTo-AzDoSegment $proj) + "/_apis/pipelines/$Id/runs") -Body $body -ApiVersion $script:PipelinesApiVersion
    if ($Web) {
        try { Open-PipelinesWebInternal $run | Out-Null }
        catch { Write-Warning "Run $($run.id) was queued, but opening its web page failed: $($_.Exception.Message)" }
    }
    $run
}

function Get-AzDoPipelineRun {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines runs list
    #>
    [CmdletBinding()]
    param(
        [string] $Project, [int[]] $PipelineIds, [string] $Branch,
        [ValidateRange(1, 2147483647)] [int] $Top,
        [ValidateSet('FinishTimeAsc', 'FinishTimeDesc', 'QueueTimeAsc', 'QueueTimeDesc', 'StartTimeAsc', 'StartTimeDesc')] [string] $QueryOrder,
        [ValidateSet('All', 'BatchedCI', 'BuildCompletion', 'CheckInShelveset', 'IndividualCI', 'Manual', 'PullRequest', 'ResourceTrigger', 'Schedule', 'ScheduleForced', 'Triggered', 'UserCreated', 'ValidateShelveset')] [string] $Reason,
        [ValidateSet('Canceled', 'Failed', 'None', 'PartiallySucceeded', 'Succeeded')] [string] $Result,
        [ValidateSet('All', 'Cancelling', 'Completed', 'InProgress', 'None', 'NotStarted', 'Postponed')] [string] $Status,
        [string] $RequestedFor, [string[]] $Tags
    )
    $proj = Resolve-AzDoProject $Project
    $query = [ordered]@{ requestedFor = $RequestedFor }
    if ($PipelineIds) { $query.definitions = $PipelineIds -join ',' }
    if ($Branch) { $query.branchName = ConvertTo-PipelinesBranchInternal $Branch }
    if ($Tags) { $query.tagFilters = $Tags -join ',' }
    if ($QueryOrder) {
        $orders = @{ FinishTimeAsc = 'finishTimeAscending'; FinishTimeDesc = 'finishTimeDescending'; QueueTimeAsc = 'queueTimeAscending'; QueueTimeDesc = 'queueTimeDescending'; StartTimeAsc = 'startTimeAscending'; StartTimeDesc = 'startTimeDescending' }
        $query.queryOrder = $orders[$QueryOrder]
    }
    $canonical = @{
        All = 'all'; BatchedCI = 'batchedCI'; BuildCompletion = 'buildCompletion'; CheckInShelveset = 'checkInShelveset'
        IndividualCI = 'individualCI'; Manual = 'manual'; PullRequest = 'pullRequest'; ResourceTrigger = 'resourceTrigger'
        Schedule = 'schedule'; ScheduleForced = 'scheduleForced'; Triggered = 'triggered'; UserCreated = 'userCreated'; ValidateShelveset = 'validateShelveset'
        Canceled = 'canceled'; Failed = 'failed'; None = 'none'; PartiallySucceeded = 'partiallySucceeded'; Succeeded = 'succeeded'
        Cancelling = 'cancelling'; Completed = 'completed'; InProgress = 'inProgress'; NotStarted = 'notStarted'; Postponed = 'postponed'
    }
    if ($Reason) { $query.reasonFilter = $canonical[$Reason] }
    if ($Result) { $query.resultFilter = $canonical[$Result] }
    if ($Status) { $query.statusFilter = $canonical[$Status] }
    Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/build/builds') -Query $query -Top $Top -FirstPageOnly
}

function Show-AzDoPipelineRun {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines runs show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $Id, [string] $Project, [Alias('Open')] [switch] $Web)
    $proj = Resolve-AzDoProject $Project
    $run = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $proj) + "/_apis/build/builds/$Id") -ApiVersion $script:PipelinesApiVersion
    if ($Web) { return Open-PipelinesWebInternal $run }
    $run
}

function Get-AzDoPipelineRunArtifact {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines runs artifacts list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $RunId, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $result = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $proj) + "/_apis/build/builds/$RunId/artifacts") -ApiVersion $script:PipelinesApiVersion
    foreach ($artifact in $result.value) {
        [pscustomobject]@{ Name = $artifact.name; Type = $artifact.resource.type; DownloadUrl = $artifact.resource.downloadUrl }
    }
}

function Get-AzDoPipelineRunTag {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines runs tags list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $RunId, [string] $Project)
    (Show-AzDoPipelineRun -Id $RunId -Project $Project).tags
}

function Get-AzDoPipelineRunLog {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines runs logs
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $RunId,
        [ValidateRange(0, 2147483647)] [int] $LogId, [string] $OutFile, [string] $Project
    )
    $hasLog = $PSBoundParameters.ContainsKey('LogId')
    if ($OutFile -and -not $hasLog) { throw '-OutFile requires -LogId' }
    $proj = Resolve-AzDoProject $Project
    $run = Show-AzDoPipelineRun -Id $RunId -Project $proj
    if (-not $run.definition.id) { throw "Run $RunId has no pipeline definition ID" }
    $path = (ConvertTo-AzDoSegment $proj) + "/_apis/pipelines/$($run.definition.id)/runs/$RunId/logs"
    if (-not $hasLog) {
        return (Invoke-AzDoRequest -Path $path -ApiVersion $script:PipelinesApiVersion).logs
    }
    $log = Invoke-AzDoRequest -Path "$path/$LogId" -Query @{ '$expand' = 'signedContent' } -ApiVersion $script:PipelinesApiVersion
    if (-not $log.signedContent.url) { throw "Log $LogId has no download URL" }
    if ($OutFile) {
        return Invoke-AzDoRequest -Url $log.signedContent.url -Anonymous -OutFile $OutFile
    }
    Invoke-AzDoRequest -Url $log.signedContent.url -Anonymous -AsText
}

function Get-AzDoPipelineFolder {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines folders list
    #>
    [CmdletBinding()]
    param([string] $Path = '\', [ValidateSet('Asc', 'Desc', 'None')] [string] $QueryOrder, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $query = [ordered]@{}
    if ($QueryOrder) { $query.queryOrder = @{ Asc = 'folderAscending'; Desc = 'folderDescending'; None = 'none' }[$QueryOrder] }
    $folder = ConvertTo-PipelinesFolderInternal $Path
    Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/build/folders/' + (ConvertTo-AzDoSegment $folder)) -Query $query
}

function Get-AzDoPipelineVariable {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines variables list
    #>
    [CmdletBinding()]
    param([Alias('PipelineId')] [ValidateRange(1, 2147483647)] [int] $Id, [Alias('PipelineName')] [string] $Name, [string] $Project)
    if (-not $Id -and -not $Name) { throw 'Either -Id or -Name is required' }
    $proj = Resolve-AzDoProject $Project
    if (-not $Id) { $Id = Resolve-PipelinesDefinitionInternal $proj $Name $null '-Id' }
    $definition = Show-AzDoPipeline -Id $Id -Project $proj
    foreach ($property in $definition.variables.PSObject.Properties) {
        $variable = $property.Value
        $value = $variable.value
        if ($variable.isSecret) { $value = '<secret>' }
        [pscustomobject]@{ Name = $property.Name; Value = $value; IsSecret = [bool]$variable.isSecret; AllowOverride = [bool]$variable.allowOverride }
    }
}

function Protect-PipelinesGroupInternal {
    param($Group, [string] $SecretValue = '<secret>')
    foreach ($property in $Group.variables.PSObject.Properties) {
        if ($property.Value.isSecret) {
            $property.Value | Add-Member -NotePropertyName value -NotePropertyValue $SecretValue -Force
        }
    }
    $Group
}

function Get-AzDoVariableGroup {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines variable-groups list
    #>
    [CmdletBinding()]
    param(
        [Alias('Name')] [string] $GroupName, [ValidateRange(1, 2147483647)] [int] $Top,
        [ValidateSet('Asc', 'Desc')] [string] $QueryOrder,
        [Alias('Action')] [ValidateSet('Manage', 'None', 'Use')] [string] $ActionFilter, [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    $query = [ordered]@{}
    if ($GroupName) {
        if (-not $GroupName.Contains('*')) { $GroupName = "*$GroupName*" }
        $query.groupName = $GroupName
    }
    if ($QueryOrder) { $query.queryOrder = @{ Asc = 'idAscending'; Desc = 'idDescending' }[$QueryOrder] }
    if ($ActionFilter) { $query.actionFilter = $ActionFilter.ToLowerInvariant() }
    Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/distributedtask/variablegroups') -Query $query -Top $Top |
        ForEach-Object { Protect-PipelinesGroupInternal $_ }
}

function Show-AzDoVariableGroup {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines variable-groups show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [Alias('GroupId')] [ValidateRange(1, 2147483647)] [int] $Id, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $groups = @(Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/distributedtask/variablegroups') -Query @{ groupIds = $Id })
    if (-not $groups.Count) { throw "Variable group $Id not found in project '$proj'" }
    Protect-PipelinesGroupInternal $groups[0]
}

function Protect-PipelinesEndpointInternal {
    param($Endpoint)
    if ($Endpoint.authorization) {
        $Endpoint.authorization = [pscustomobject]@{ scheme = $Endpoint.authorization.scheme }
    }
    $Endpoint
}

function Get-AzDoServiceConnection {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines service-connections list
    #>
    [CmdletBinding()]
    param([string] $Type, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/serviceendpoint/endpoints') -Query @{ type = $Type } |
        ForEach-Object { Protect-PipelinesEndpointInternal $_ }
}

function Show-AzDoServiceConnection {
    <# .SYNOPSIS
    Equivalent of: azdocli pipelines service-connections show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $endpoints = @(Invoke-PipelinesPagedInternal -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/serviceendpoint/endpoints') -Query @{ endpointIds = $Id })
    if (-not $endpoints.Count) { throw "Service connection '$Id' not found in project '$proj'" }
    Protect-PipelinesEndpointInternal $endpoints[0]
}
