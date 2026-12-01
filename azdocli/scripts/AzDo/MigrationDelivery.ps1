function Invoke-MigrationPullRequestsPhaseInternal {
    param($Context, $Summary)
    $repositories = @(Get-MigrationRepositoriesInternal $Context.Source)
    $active = New-Object 'Collections.Generic.List[object]'
    $archive = New-Object 'Collections.Generic.List[object]'
    $archiveKeys = New-Object 'Collections.Generic.List[string]'
    $seen = @{}
    foreach ($repo in $repositories) {
        $targetId = $null
        if ($repo.id -and $Context.State.id_maps.repos) { $targetId = $Context.State.id_maps.repos[[string]$repo.id] }
        if (-not $repo.id -or -not $targetId) { throw "Repository '$($repo.name)' has no target mapping for pull requests" }
        $base = (ConvertTo-AzDoSegment $Context.Source.Project) + '/_apis/git/repositories/' + (ConvertTo-AzDoSegment $repo.id) + '/pullrequests'
        $requests = @(Invoke-AzDoSkipPagedRequest -Path $base -Query @{ 'searchCriteria.status' = 'all' } -Session $Context.Source.Session)
        foreach ($pr in $requests) {
            $id = ConvertTo-PrIdInternal ([string]$pr.pullRequestId)
            $key = "$($repo.id):$id"
            if ($seen.ContainsKey($key)) { throw "The source returned duplicate pull request '$key'" }
            $seen[$key] = $true
            if ($pr.status -eq 'active') {
                $active.Add(@{ Key = $key; Data = @{ PullRequest = $pr; SourceRepoId = $repo.id; TargetRepoId = $targetId } })
            } elseif ($pr.status -in @('completed','abandoned')) {
                $commits = @(Invoke-AzDoSkipPagedRequest -Path "$base/$id/commits" -Session $Context.Source.Session)
                $archive.Add(@{ pullRequest = $pr; sourceRepositoryId = $repo.id; sourceRepositoryName = $repo.name; commitsList = $commits })
                $archiveKeys.Add($key)
            } else { throw "Pull request '$key' has unsupported status '$($pr.status)'" }
        }
    }
    Write-MigrationJsonInternal (Join-Path $Context.ProjectDir 'prs-closed-archive.json') @{
        source_project = $Context.Source.Project; pull_requests = $archive.ToArray()
    }
    if (-not $Context.State.id_maps.ContainsKey('prs')) { $Context.State.id_maps.prs = @{} }
    foreach ($key in $archiveKeys) { $Context.State.id_maps.prs[$key] = 'archived' }
    $Summary.items_total += $archive.Count
    $Summary.items_done += $archive.Count
    if ($active.Count) { $Summary.warnings += 'Pull request reviewers, discussion, labels, links, and completion options are not migrated' }
    Invoke-MigrationItemsInternal $Context $Summary $active.ToArray() 'Invoke-MigrationPullRequestItemInternal'
}

function Invoke-MigrationPullRequestItemInternal {
    param($Context, $Data, $Tracker)
    $pr = $Data.PullRequest
    $key = "$($Data.SourceRepoId):$($pr.pullRequestId)"
    if ($Context.DryRun) { Add-MigrationMapInternal $Tracker prs $key ('planned:' + $key); return }
    if ($pr.forkSource -and $pr.forkSource.repository.id -ne $Data.SourceRepoId) {
        throw "Pull request '$key' comes from a fork and cannot be safely recreated in the target repository"
    }
    if (-not $pr.title) { throw "Pull request '$key' has no title" }
    $base = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/git/repositories/' + (ConvertTo-AzDoSegment $Data.TargetRepoId)
    foreach ($ref in @($pr.sourceRefName, $pr.targetRefName)) {
        if ($ref -notmatch '^refs/heads/[^\s:]+$') { throw "Pull request '$key' has an invalid branch reference '$ref'" }
        $found = @(Invoke-AzDoPagedRequest -Path "$base/refs" -Query @{ filter = $ref.Substring(5) } -Session $Context.Target.Session)
        if (-not @($found | Where-Object { $_.name -ceq $ref }).Count) { throw "Target branch '$ref' does not exist for pull request '$key'" }
    }
    $author = ConvertTo-MigrationIdentityInternal $pr.createdBy
    if (-not $author) { $author = 'unknown' }
    $date = $pr.creationDate
    if (-not $date) { $date = 'unknown date' }
    elseif ($date -is [datetime]) { $date = $date.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
    $description = "$([string]$pr.description)`n`n---`nMigrated from $($Context.Source.Organization)/$($Context.Source.Project) PR $($pr.pullRequestId)`nOriginally created by $author on $date"
    $created = Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'POST'; Path = "$base/pullrequests"
        Body = @{ sourceRefName = $pr.sourceRefName; targetRefName = $pr.targetRefName; title = $pr.title; description = $description; isDraft = [bool]$pr.isDraft }
    }
    Add-MigrationMapInternal $Tracker prs $key ([string](ConvertTo-PrIdInternal ([string]$created.pullRequestId)))
}
