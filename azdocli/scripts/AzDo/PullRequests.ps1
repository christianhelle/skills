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

function Get-PrValuesInternal {
    param($Data)
    if ($null -ne $Data -and $Data.PSObject.Properties['value']) { $Data.value }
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
