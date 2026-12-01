function ConvertTo-PrIdInternal {
    param([string] $Id)
    if ($Id -notmatch '^\d+$') { throw "Invalid pull request ID, must be a number: '$Id'" }
    [int]$Id
}

function Get-PrBranchRefInternal {
    param([string] $Branch)
    if ($Branch.StartsWith('refs/heads/')) { return $Branch }
    'refs/heads/' + $Branch
}

function Get-PrDescriptionInternal {
    param([string] $Description, [string] $DescriptionFile)
    if ($DescriptionFile) {
        try { return [IO.File]::ReadAllText((Resolve-Path -LiteralPath $DescriptionFile -ErrorAction Stop).ProviderPath) }
        catch { throw "Failed to read description file '$DescriptionFile': $($_.Exception.Message)" }
    }
    $Description
}

function New-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr create
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Source,
        [string] $Target = 'main', [string] $Title = 'Pull Request',
        [string] $Description, [string] $DescriptionFile, [switch] $Draft,
        [string[]] $Reviewer, [int[]] $WorkItem, [string[]] $Label,
        [switch] $AutoComplete, [switch] $DeleteSourceBranch, [string] $Project
    )
    $text = Get-PrDescriptionInternal $Description $DescriptionFile
    $Project = Resolve-AzDoProject $Project
    $repoObject = Resolve-ReposRepositoryInternal $Project $Repo
    $path = (Get-ReposRepositoryPathInternal $Project $repoObject) + '/pullRequests'
    $body = [ordered]@{
        sourceRefName = Get-PrBranchRefInternal $Source; targetRefName = Get-PrBranchRefInternal $Target
        title = $Title; isDraft = [bool]$Draft
    }
    if ($PSBoundParameters.ContainsKey('Description') -or $DescriptionFile) { $body.description = $text }
    if ($Label) { $body.labels = @($Label | ForEach-Object { @{ name = $_ } }) }
    if ($WorkItem) { $body.workItemRefs = @($WorkItem | ForEach-Object { @{ id = [string]$_ } }) }
    if ($Reviewer) { $body.reviewers = @($Reviewer | ForEach-Object { @{ id = (Resolve-AzDoIdentity $_).Id } }) }
    if ($DeleteSourceBranch) { $body.completionOptions = @{ deleteSourceBranch = $true } }
    $pr = Invoke-AzDoRequest -Method POST -Path $path -Body $body
    if ($AutoComplete) {
        $options = @{}
        if ($DeleteSourceBranch) { $options.deleteSourceBranch = $true }
        try {
            $pr = Invoke-AzDoRequest -Method PATCH -Path ($path + '/' + $pr.pullRequestId) -Body @{
                autoCompleteSetBy = @{ id = (Get-AzDoCurrentUser).Id }; completionOptions = $options
            }
        } catch { throw "Pull request $($pr.pullRequestId) was created, but enabling auto-complete failed. Do not recreate it. $($_.Exception.Message)" }
    }
    $pr
}

function Update-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr update
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [string] $Title, [string] $Description, [string] $DescriptionFile, [string] $Project
    )
    $hasDescription = $PSBoundParameters.ContainsKey('Description') -or $PSBoundParameters.ContainsKey('DescriptionFile')
    if (-not $PSBoundParameters.ContainsKey('Title') -and -not $hasDescription) { throw 'At least one of -Title or -Description/-DescriptionFile must be provided' }
    [void](ConvertTo-PrIdInternal $Id)
    $body = [ordered]@{}
    if ($PSBoundParameters.ContainsKey('Title')) { $body.title = $Title }
    if ($hasDescription) { $body.description = [string](Get-PrDescriptionInternal $Description $DescriptionFile) }
    $ctx = New-PrContextInternal $Project $Repo $Id
    Invoke-AzDoRequest -Method PATCH -Path $ctx.Path -Body $body
}

function Complete-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr complete
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [ValidateSet('no-fast-forward', 'squash', 'rebase', 'rebase-merge')] [string] $MergeStrategy,
        [switch] $DeleteSourceBranch, [string] $MergeCommitMessage, [switch] $AutoComplete,
        [switch] $BypassPolicy, [string] $BypassReason, [switch] $Yes, [string] $Project
    )
    if ($PSBoundParameters.ContainsKey('BypassReason') -and -not $BypassPolicy) { throw '-BypassReason requires -BypassPolicy' }
    $ctx = New-PrContextInternal $Project $Repo $Id
    $pr = Invoke-AzDoRequest -Path $ctx.Path
    $options = [ordered]@{}
    if ($MergeStrategy) { $options.mergeStrategy = @{ 'no-fast-forward' = 'noFastForward'; squash = 'squash'; rebase = 'rebase'; 'rebase-merge' = 'rebaseMerge' }[$MergeStrategy] }
    if ($DeleteSourceBranch) { $options.deleteSourceBranch = $true }
    if ($PSBoundParameters.ContainsKey('MergeCommitMessage')) { $options.mergeCommitMessage = $MergeCommitMessage }
    if ($BypassPolicy) { $options.bypassPolicy = $true }
    if ($PSBoundParameters.ContainsKey('BypassReason')) { $options.bypassReason = $BypassReason }
    if ($AutoComplete) {
        $body = @{ autoCompleteSetBy = @{ id = (Get-AzDoCurrentUser).Id }; completionOptions = $options }
    } else {
        if ($pr.status -ne 'active') { throw "Only active pull requests can be completed; status is $($pr.status)" }
        if ($pr.isDraft) { throw 'Pull request is a draft; publish it before completing' }
        switch ($pr.mergeStatus) {
            conflicts { throw 'Pull request has merge conflicts' }
            rejectedByPolicy { if (-not $BypassPolicy) { throw 'Pull request rejected by branch policy; pass -BypassPolicy to override' } }
            failure { throw "Pull request could not be merged: $($pr.mergeFailureMessage)" }
        }
        if (-not $pr.lastMergeSourceCommit.commitId) { throw 'Pull request has no merge source commit yet' }
        $body = @{ status = 'completed'; lastMergeSourceCommit = @{ commitId = $pr.lastMergeSourceCommit.commitId }; completionOptions = $options }
    }
    Assert-AzDoConfirmed -Yes:$Yes -Action "change completion settings or complete pull request #$($ctx.Id) '$($pr.title)' in '$Repo'"
    Invoke-AzDoRequest -Method PATCH -Path $ctx.Path -Body $body
}

function Close-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr abandon
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [switch] $Yes, [string] $Project)
    [void](ConvertTo-PrIdInternal $Id)
    Assert-AzDoConfirmed -Yes:$Yes -Action "abandon pull request #$Id in '$Repo'"
    $ctx = New-PrContextInternal $Project $Repo $Id
    Invoke-AzDoRequest -Method PATCH -Path $ctx.Path -Body @{ status = 'abandoned' }
}

function Open-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr reactivate
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [string] $Project)
    $ctx = New-PrContextInternal $Project $Repo $Id
    Invoke-AzDoRequest -Method PATCH -Path $ctx.Path -Body @{ status = 'active' }
}

function Get-PrVoteLabelInternal {
    param($Vote)
    switch ([int]$Vote) {
        10 { return 'approved' }
        5 { return 'approved with suggestions' }
        -5 { return 'waiting for author' }
        -10 { return 'rejected' }
    }
    'no vote'
}

function Get-AzDoPullRequestReviewer {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr reviewers list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [string] $Project)
    $ctx = New-PrContextInternal $Project $Repo $Id
    foreach ($reviewer in (Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/reviewers')))) {
        $name = $reviewer.displayName
        if (-not $name) { $name = $reviewer.uniqueName }
        if (-not $name) { $name = $reviewer.id }
        [pscustomobject]@{ Id = $reviewer.id; Name = $name; Vote = Get-PrVoteLabelInternal $reviewer.vote; IsRequired = [bool]$reviewer.isRequired }
    }
}

function Add-AzDoPullRequestReviewer {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr reviewers add
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string[]] $Reviewer, [switch] $Required, [string] $Project
    )
    $ctx = New-PrContextInternal $Project $Repo $Id
    foreach ($entry in $Reviewer) {
        $identity = (Resolve-AzDoIdentity $entry).Id
        Invoke-AzDoRequest -Method PUT -Path ($ctx.Path + '/reviewers/' + (ConvertTo-AzDoSegment $identity)) -Body @{ id = $identity; isRequired = [bool]$Required }
    }
}

function Remove-AzDoPullRequestReviewer {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr reviewers remove
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Reviewer, [string] $Project
    )
    $ctx = New-PrContextInternal $Project $Repo $Id
    $identity = (Resolve-AzDoIdentity $Reviewer).Id
    Invoke-AzDoRequest -Method DELETE -Path ($ctx.Path + '/reviewers/' + (ConvertTo-AzDoSegment $identity))
}

function Set-AzDoPullRequestVote {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr reviewers vote
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [ValidateSet('approve', 'approve-with-suggestions', 'reset', 'wait-for-author', 'reject')] [string] $Vote,
        [string] $Project
    )
    $ctx = New-PrContextInternal $Project $Repo $Id
    $me = (Get-AzDoCurrentUser).Id
    $votes = @{ approve = 10; 'approve-with-suggestions' = 5; reset = 0; 'wait-for-author' = -5; reject = -10 }
    Invoke-AzDoRequest -Method PUT -Path ($ctx.Path + '/reviewers/' + (ConvertTo-AzDoSegment $me)) -Body @{ id = $me; vote = $votes[$Vote] }
}

function Get-AzDoPullRequestThread {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr threads
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [switch] $All, [string] $Project)
    $ctx = New-PrContextInternal $Project $Repo $Id
    $statuses = @{ active = 'active'; fixed = 'fixed'; wontFix = "won't fix"; closed = 'closed'; byDesign = 'by design'; pending = 'pending' }
    foreach ($thread in (Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/threads')))) {
        if (-not $All -and -not (Test-PrVisibleThreadInternal $thread)) { continue }
        $location = $null
        if ($thread.threadContext.filePath) {
            $location = $thread.threadContext.filePath
            $position = $thread.threadContext.rightFileStart
            if (-not $position) { $position = $thread.threadContext.leftFileStart }
            if ($position.line) { $location += ':' + $position.line }
        }
        $status = $statuses[[string]$thread.status]
        if (-not $status) { $status = 'unknown' }
        [pscustomobject]@{ Id = $thread.id; Status = $status; Location = $location; Comments = @($thread.comments); Thread = $thread }
    }
}

function Add-AzDoPullRequestComment {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr comment add
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Message, [string] $File, [int] $Line, [string] $Project
    )
    $hasFile = $PSBoundParameters.ContainsKey('File')
    $hasLine = $PSBoundParameters.ContainsKey('Line')
    if ($hasFile -ne $hasLine) { throw '-File and -Line must be provided together' }
    if ($hasLine -and $Line -lt 1) { throw '-Line must be 1 or greater' }
    $body = @{ comments = @(@{ content = $Message; commentType = 'text' }); status = 'active' }
    if ($hasFile) { $body.threadContext = @{ filePath = $File; rightFileStart = @{ line = $Line; offset = 1 }; rightFileEnd = @{ line = $Line; offset = 1 } } }
    $ctx = New-PrContextInternal $Project $Repo $Id
    Invoke-AzDoRequest -Method POST -Path ($ctx.Path + '/threads') -Body $body
}

function Add-AzDoPullRequestReply {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr comment reply
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [int] $Thread, [Parameter(Mandatory)] [string] $Message, [string] $Project
    )
    $ctx = New-PrContextInternal $Project $Repo $Id
    Invoke-AzDoRequest -Method POST -Path ($ctx.Path + '/threads/' + $Thread + '/comments') -Body @{ content = $Message; commentType = 'text'; parentCommentId = 1 }
}

function Set-AzDoPullRequestThreadStatus {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr comment resolve
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [int] $Thread,
        [ValidateSet('fixed', 'wont-fix', 'closed', 'by-design', 'active', 'pending')] [string] $Status = 'fixed',
        [string] $Project
    )
    $ctx = New-PrContextInternal $Project $Repo $Id
    $statuses = @{ fixed = 'fixed'; 'wont-fix' = 'wontFix'; closed = 'closed'; 'by-design' = 'byDesign'; active = 'active'; pending = 'pending' }
    Invoke-AzDoRequest -Method PATCH -Path ($ctx.Path + '/threads/' + $Thread) -Body @{ status = $statuses[$Status] }
}

function Get-PrValuesInternal {
    param($Data)
    if ($null -ne $Data -and $Data.PSObject.Properties['value']) { $Data.value }
}

function Get-AzDoPullRequestCommit {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr commits
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [string] $Project)
    $ctx = New-PrContextInternal $Project $Repo $Id
    Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/commits'))
}

function Get-AzDoPullRequestWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr work-item list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id, [string] $Project)
    $ctx = New-PrContextInternal $Project $Repo $Id
    foreach ($ref in (Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/workitems')))) {
        try { $item = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $ctx.Project) + '/_apis/wit/workitems/' + (ConvertTo-AzDoSegment $ref.id)) }
        catch { Write-Warning "Failed to get details for work item $($ref.id): $($_.Exception.Message)"; continue }
        [pscustomobject]@{
            Id = $item.id; Type = $item.fields.'System.WorkItemType'
            State = $item.fields.'System.State'; Title = $item.fields.'System.Title'
        }
    }
}

function ConvertTo-PrWorkItemIdsInternal {
    param([string[]] $WorkItem)
    $ids = New-Object Collections.ArrayList
    foreach ($entry in $WorkItem) {
        foreach ($part in $entry.Split(',')) {
            $part = $part.Trim()
            if (-not $part) { continue }
            if ($part -notmatch '^\d+$') { throw "Invalid work item ID '$part', must be a number" }
            [void]$ids.Add([int]$part)
        }
    }
    if (-not $ids.Count) { throw 'At least one -WorkItem must be provided' }
    $ids.ToArray()
}

function Get-PrArtifactUrlInternal {
    param($Context)
    if (-not $Context.ProjectId) { throw 'Repository response did not include its project ID; cannot construct a work-item artifact link' }
    'vstfs:///Git/PullRequestId/' + $Context.ProjectId + '%2F' + $Context.RepositoryId + '%2F' + $Context.Id
}

function Find-PrArtifactRelationInternal {
    param($WorkItem, [string] $ArtifactUrl)
    $wanted = $ArtifactUrl.ToLowerInvariant().Replace('%2f', '/')
    $relations = @($WorkItem.relations)
    for ($i = 0; $i -lt $relations.Count; $i++) {
        if ($relations[$i].rel -eq 'ArtifactLink' -and ([string]$relations[$i].url).ToLowerInvariant().Replace('%2f', '/') -eq $wanted) { return $i }
    }
    -1
}

function Add-AzDoPullRequestWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr work-item add
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string[]] $WorkItem, [string] $Project
    )
    $ids = @(ConvertTo-PrWorkItemIdsInternal $WorkItem)
    $ctx = New-PrContextInternal $Project $Repo $Id
    $url = Get-PrArtifactUrlInternal $ctx
    foreach ($wi in $ids) {
        $path = (ConvertTo-AzDoSegment $ctx.Project) + '/_apis/wit/workitems/' + $wi
        $existing = Invoke-AzDoRequest -Path $path -Query @{ '$expand' = 'Relations' }
        if ((Find-PrArtifactRelationInternal $existing $url) -ge 0) { Write-Warning "Work item $wi is already linked to pull request $($ctx.Id)"; continue }
        Invoke-AzDoRequest -Method PATCH -Path $path -JsonPatch -Body @(
            @{ op = 'add'; path = '/relations/-'; value = @{ rel = 'ArtifactLink'; url = $url; attributes = @{ name = 'Pull Request' } } }
        )
    }
}

function Remove-AzDoPullRequestWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr work-item remove
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Repo, [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string[]] $WorkItem, [string] $Project
    )
    $ids = @(ConvertTo-PrWorkItemIdsInternal $WorkItem)
    $ctx = New-PrContextInternal $Project $Repo $Id
    $url = Get-PrArtifactUrlInternal $ctx
    $unlinked = New-Object Collections.ArrayList
    foreach ($wi in $ids) {
        $path = (ConvertTo-AzDoSegment $ctx.Project) + '/_apis/wit/workitems/' + $wi
        $existing = Invoke-AzDoRequest -Path $path -Query @{ '$expand' = 'Relations' }
        $index = Find-PrArtifactRelationInternal $existing $url
        if ($index -lt 0) { [void]$unlinked.Add($wi); continue }
        $ops = @()
        if ($null -ne $existing.rev) { $ops += @{ op = 'test'; path = '/rev'; value = $existing.rev } }
        $ops += @{ op = 'remove'; path = "/relations/$index" }
        Invoke-AzDoRequest -Method PATCH -Path $path -Body $ops -JsonPatch
    }
    if ($unlinked.Count -eq 1) { throw "Work item $($unlinked[0]) is not linked to pull request $($ctx.Id)" }
    if ($unlinked.Count -gt 1) { throw "Work items $($unlinked -join ', ') are not linked to pull request $($ctx.Id)" }
}

function New-PrContextInternal {
    param([string] $Project, [string] $Repo, [string] $Id)
    $number = ConvertTo-PrIdInternal $Id
    $Project = Resolve-AzDoProject $Project
    $repository = Resolve-ReposRepositoryInternal $Project $Repo
    [pscustomobject]@{
        Project = $Project; ProjectId = $repository.project.id; Repository = $repository
        RepositoryId = $repository.id; Id = $number
        Path = (Get-ReposRepositoryPathInternal $Project $repository) + '/pullRequests/' + $number
    }
}

function Test-PrVisibleThreadInternal {
    param($Thread)
    if ($Thread.isDeleted) { return $false }
    $comments = @($Thread.comments | Where-Object { $null -ne $_ })
    if ($comments.Count -eq 0) { return $true }
    @($comments | Where-Object { $_.commentType -notin @('system', 'unknown') }).Count -gt 0
}

function ConvertTo-PrRowInternal {
    param($PullRequest, [string] $Section, [string] $Me)
    $row = [ordered]@{
        Id = $PullRequest.pullRequestId; Status = $PullRequest.status; IsDraft = [bool]$PullRequest.isDraft
        Title = $PullRequest.title; Repository = $PullRequest.repository.name; Author = $PullRequest.createdBy.displayName
        SourceBranch = Get-ReposShortBranchInternal $PullRequest.sourceRefName
        TargetBranch = Get-ReposShortBranchInternal $PullRequest.targetRefName
        PullRequest = $PullRequest
    }
    if ($PullRequest.creationDate) { $row.CreationDate = ([datetime]$PullRequest.creationDate).ToString('yyyy-MM-dd') }
    if ($Section) { $row.Section = $Section }
    if ($Section -eq 'Assigned') {
        $vote = @($PullRequest.reviewers | Where-Object { $_.id -eq $Me } | Select-Object -First 1)
        $row.MyVote = Get-PrVoteLabelInternal ($vote | ForEach-Object { $_.vote })
    }
    [pscustomobject]$row
}

function Get-AzDoPullRequest {
    <# .SYNOPSIS
    Equivalent of: azdocli repos pr list / azdocli repos pr show
    #>
    [CmdletBinding()]
    param(
        [string] $Repo, [string] $Id,
        [ValidateSet('active', 'completed', 'abandoned', 'all')] [string] $Status = 'active',
        [switch] $Mine, [string] $Creator, [string] $Reviewer, [string] $Source, [string] $Target,
        [ValidateRange(1, 2147483647)] [int] $Top, [string] $Project, [switch] $Web
    )
    if ($PSBoundParameters.ContainsKey('Id')) {
        if (-not $Repo) { throw '-Repo is required with -Id' }
        $number = ConvertTo-PrIdInternal $Id
        $Project = Resolve-AzDoProject $Project
        if ($Web) {
            $url = (Get-AzDoContext).Organization + '/' + (ConvertTo-AzDoSegment $Project) + '/_git/' + (ConvertTo-AzDoSegment $Repo) + '/pullrequest/' + $number
            Start-Process $url
            return $url
        }
        $ctx = New-PrContextInternal $Project $Repo $Id
        $pr = Invoke-AzDoRequest -Path $ctx.Path
        $workItems = @(Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/workitems')) | ForEach-Object { $_.id })
        $threads = @(Get-PrValuesInternal (Invoke-AzDoRequest -Path ($ctx.Path + '/threads')))
        $count = @($threads | Where-Object { $_.status -eq 'active' -and (Test-PrVisibleThreadInternal $_) }).Count
        $pr | Add-Member -NotePropertyName WorkItemIds -NotePropertyValue $workItems -Force
        $pr | Add-Member -NotePropertyName OpenCommentThreads -NotePropertyValue $count -Force
        return $pr
    }
    if ($Web) { throw '-Web requires -Repo and -Id' }
    if ($Mine -and $Creator) { throw '-Mine cannot be used with -Creator' }
    if ($Mine -and $Reviewer) { throw '-Mine cannot be used with -Reviewer' }
    $Project = Resolve-AzDoProject $Project
    $path = (ConvertTo-AzDoSegment $Project) + '/_apis/git/pullrequests'
    $base = [ordered]@{ 'searchCriteria.status' = $Status }
    if ($Repo) { $base['searchCriteria.repositoryId'] = (Resolve-ReposRepositoryInternal $Project $Repo).id }
    if ($Source) { $base['searchCriteria.sourceRefName'] = Get-PrBranchRefInternal $Source }
    if ($Target) { $base['searchCriteria.targetRefName'] = Get-PrBranchRefInternal $Target }
    $effectiveTop = $null
    if ($PSBoundParameters.ContainsKey('Top')) { $effectiveTop = $Top }
    elseif ($Status -ne 'active') { $effectiveTop = 50 }
    $rows = New-Object Collections.ArrayList
    if ($Mine) {
        $me = (Get-AzDoCurrentUser).Id
        $query = [ordered]@{}
        foreach ($key in $base.Keys) { $query[$key] = $base[$key] }
        $query['searchCriteria.creatorId'] = $me
        $query['$top'] = $effectiveTop
        foreach ($pr in (Get-PrValuesInternal (Invoke-AzDoRequest -Path $path -Query $query))) {
            [void]$rows.Add((ConvertTo-PrRowInternal $pr Created $me))
        }
        $assigned = New-Object Collections.ArrayList
        $skip = 0
        while ($true) {
            $query = [ordered]@{}
            foreach ($key in $base.Keys) { $query[$key] = $base[$key] }
            $query['searchCriteria.reviewerId'] = $me
            if ($null -ne $effectiveTop) { $query['$top'] = $effectiveTop; $query['$skip'] = $skip }
            $page = @(Get-PrValuesInternal (Invoke-AzDoRequest -Path $path -Query $query))
            foreach ($pr in $page) {
                if ($pr.createdBy.id -ne $me) { [void]$assigned.Add($pr) }
            }
            if ($null -eq $effectiveTop -or $assigned.Count -ge $effectiveTop -or $page.Count -lt $effectiveTop) { break }
            $skip += $effectiveTop
        }
        $kept = @($assigned)
        if ($null -ne $effectiveTop) { $kept = @($kept | Select-Object -First $effectiveTop) }
        foreach ($pr in $kept) { [void]$rows.Add((ConvertTo-PrRowInternal $pr Assigned $me)) }
    } else {
        if ($Creator) { $base['searchCriteria.creatorId'] = (Resolve-AzDoIdentity $Creator).Id }
        if ($Reviewer) { $base['searchCriteria.reviewerId'] = (Resolve-AzDoIdentity $Reviewer).Id }
        $base['$top'] = $effectiveTop
        foreach ($pr in (Get-PrValuesInternal (Invoke-AzDoRequest -Path $path -Query $base))) {
            [void]$rows.Add((ConvertTo-PrRowInternal $pr))
        }
    }
    if ($rows.Count -eq 0) { Write-Warning "No pull requests found in project '$Project'"; return }
    $rows.ToArray()
}
