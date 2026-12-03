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

function Invoke-MigrationYamlPipelinesPhaseInternal {
    param($Context, $Summary)
    $project = ConvertTo-AzDoSegment $Context.Source.Project
    $pipelines = @(Invoke-AzDoPagedRequest -Path "$project/_apis/pipelines" -ApiVersion '7.1-preview.1' -Session $Context.Source.Session)
    $createItems = New-Object 'Collections.Generic.List[object]'
    $groupItems = New-Object 'Collections.Generic.List[object]'
    $seen = @{}
    foreach ($listed in $pipelines) {
        [int]$id = 0
        if (-not [int]::TryParse([string]$listed.id, [ref]$id) -or $id -lt 1 -or $seen.ContainsKey([string]$id)) { throw 'Source pipeline list contains an invalid or duplicate ID' }
        $seen[[string]$id] = $true
        $pipeline = Invoke-AzDoRequest -Path "$project/_apis/pipelines/$id" -ApiVersion '7.1-preview.1' -Session $Context.Source.Session
        if ([string]$pipeline.id -ne [string]$id) { throw "Source pipeline '$id' returned a different ID" }
        if ($pipeline.configuration.type -ne 'yaml') { continue }
        $definition = Invoke-AzDoRequest -Path "$project/_apis/build/definitions/$id" -Session $Context.Source.Session
        if ((ConvertTo-Json -InputObject $definition -Depth 50 -Compress) -match '"[^"]*(serviceconnection|serviceendpoint|connectedservice)[^"]*"\s*:') {
            $Summary.warnings += "YAML pipeline '$($pipeline.name)' may reference service connections; verify authorization on the target"
        }
        $groups = New-Object 'Collections.Generic.List[object]'
        foreach ($group in @($definition.variableGroups)) {
            if (-not $group) { continue }
            $mapped = $null
            if ($Context.State.id_maps.variable_groups) { $mapped = $Context.State.id_maps.variable_groups[[string]$group.id] }
            [int]$targetId = 0
            if (-not $mapped -or -not [int]::TryParse([string]$mapped, [ref]$targetId) -or $targetId -lt 1) {
                $Summary.warnings += "YAML pipeline '$($pipeline.name)' variable group '$($group.id)' was not mapped; attach it manually"
                continue
            }
            $groups.Add(@{ id = $targetId })
        }
        $createItems.Add(@{ Key = "create:$id"; Data = $pipeline })
        if ($groups.Count) { $groupItems.Add(@{ Key = "groups:$id"; Data = @{ PipelineId = [string]$id; Groups = $groups.ToArray() } }) }
    }
    Invoke-MigrationItemsInternal $Context $Summary $createItems.ToArray() 'Invoke-MigrationYamlPipelineCreateItemInternal'
    if ($Summary.items_failed) { return }
    Invoke-MigrationItemsInternal $Context $Summary $groupItems.ToArray() 'Invoke-MigrationYamlPipelineGroupsItemInternal'
}

function Invoke-MigrationYamlPipelineCreateItemInternal {
    param($Context, $Data, $Tracker)
    $id = [string]$Data.id
    if (-not $Data.name -or -not $Data.configuration.path -or $Data.configuration.repository.type -ne 'azureReposGit') {
        throw "YAML pipeline '$id' needs a name, YAML path and Azure Repos Git repository"
    }
    $sourceRepo = [string]$Data.configuration.repository.id
    $targetRepo = $null
    if ($sourceRepo -and $Context.State.id_maps.repos) { $targetRepo = $Context.State.id_maps.repos[$sourceRepo] }
    if (-not $sourceRepo -or -not $targetRepo) { throw "YAML pipeline '$id' repository '$sourceRepo' has no target mapping" }
    if ($Context.DryRun) { Add-MigrationMapInternal $Tracker pipelines $id ('planned:' + $id); return }
    $created = Invoke-MigrationWriteInternal $Context $Tracker @{
        Method = 'POST'; Path = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/pipelines'; ApiVersion = '7.1-preview.1'
        Body = @{ name = $Data.name; folder = $Data.folder; configuration = @{
            type = 'yaml'; path = $Data.configuration.path; repository = @{ id = $targetRepo; type = 'azureReposGit' }
        } }
    }
    [int]$targetId = 0
    if (-not [int]::TryParse([string]$created.id, [ref]$targetId) -or $targetId -lt 1) { throw "Created YAML pipeline '$id' returned no valid ID" }
    Add-MigrationMapInternal $Tracker pipelines $id ([string]$targetId)
}

function Invoke-MigrationYamlPipelineGroupsItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.DryRun) { return }
    $id = $Context.State.id_maps.pipelines[$Data.PipelineId]
    if (-not $id) { throw "YAML pipeline '$($Data.PipelineId)' has no target mapping" }
    $path = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/build/definitions/$id"
    $definition = ConvertTo-AzDoHashtable (Invoke-AzDoRequest -Path $path -Session $Context.Target.Session)
    if ([string]$definition.id -ne [string]$id -or -not $definition.revision) { throw "Target pipeline '$id' has no valid ID or revision" }
    $groups = New-Object 'Collections.Generic.List[object]'
    $seen = @{}
    foreach ($group in @($definition.variableGroups)) {
        if (-not $group) { continue }
        if (-not $group.id) { throw "Target pipeline '$id' has a variable group without an ID" }
        $groups.Add($group); $seen[[string]$group.id] = $true
    }
    $changed = $false
    foreach ($group in $Data.Groups) {
        if (-not $seen.ContainsKey([string]$group.id)) { $groups.Add($group); $seen[[string]$group.id] = $true; $changed = $true }
    }
    if (-not $changed) { return }
    $definition.variableGroups = $groups.ToArray()
    Invoke-MigrationWriteInternal $Context $Tracker @{ Method = 'PUT'; Path = $path; Body = $definition } | Out-Null
}

function Clear-MigrationDefinitionSecretsInternal {
    param($Value, $Tracker)
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.isSecret -eq $true) {
            $Value.value = ''
            $Tracker.Warnings += 'A secret pipeline variable was blanked; set it manually on the target'
        }
        if ($Value.authorization -and $Value.authorization.parameters -is [System.Collections.IDictionary]) {
            foreach ($parameter in @($Value.authorization.parameters.Keys)) { $Value.authorization.parameters[$parameter] = '' }
            $Tracker.Warnings += 'Pipeline authorization parameters were blanked; reconfigure them manually'
        }
        foreach ($key in @($Value.Keys)) {
            if ($key -match '^(password|token|accessToken|clientSecret|privateKey|servicePrincipalKey)$' -and $Value[$key]) {
                $Value[$key] = ''
                $Tracker.Warnings += "A pipeline '$key' value was blanked; reconfigure it manually"
            } else { Clear-MigrationDefinitionSecretsInternal $Value[$key] $Tracker }
        }
    } elseif ($Value -is [array]) {
        foreach ($item in $Value) { Clear-MigrationDefinitionSecretsInternal $item $Tracker }
    }
}

function Update-MigrationDefinitionRepositoriesInternal {
    param($Value, $Context, $TargetRepos)
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.type -eq 'TfsGit' -and $Value.id) {
            $sourceId = [string]$Value.id
            $targetId = $null
            if ($Context.State.id_maps.repos) { $targetId = $Context.State.id_maps.repos[$sourceId] }
            if (-not $targetId) { throw "Classic pipeline repository '$sourceId' has no target mapping" }
            $target = @($TargetRepos | Where-Object { $_.id -eq $targetId })
            if ($target.Count -ne 1 -or -not $target[0].name) { throw "Mapped target repository '$targetId' is not available" }
            $Value.id = $targetId
            if ($Value.Contains('name')) { $Value.name = $target[0].name }
            if ($Value.Contains('url')) { $Value.url = Get-MigrationGitUrlInternal $Context.Target $target[0].name }
        }
        foreach ($key in @($Value.Keys)) { Update-MigrationDefinitionRepositoriesInternal $Value[$key] $Context $TargetRepos }
    } elseif ($Value -is [array]) {
        foreach ($item in $Value) { Update-MigrationDefinitionRepositoriesInternal $item $Context $TargetRepos }
    }
}

function Invoke-MigrationClassicPipelinesPhaseInternal {
    param($Context, $Summary)
    $project = ConvertTo-AzDoSegment $Context.Source.Project
    $items = New-Object 'Collections.Generic.List[object]'
    foreach ($kind in @('build','release')) {
        $options = @{ Session = $Context.Source.Session }
        if ($kind -eq 'release') { $options.Service = 'vsrm'; $options.ApiVersion = '7.1-preview' }
        $listed = @(Invoke-AzDoPagedRequest -Path "$project/_apis/$kind/definitions" @options)
        $seen = @{}
        foreach ($entry in $listed) {
            [int]$id = 0
            if (-not [int]::TryParse([string]$entry.id, [ref]$id) -or $id -lt 1 -or $seen.ContainsKey([string]$id)) { throw "Source classic $kind list contains an invalid or duplicate ID" }
            $seen[[string]$id] = $true
            $definition = Invoke-AzDoRequest -Path "$project/_apis/$kind/definitions/$id" @options
            if ([string]$definition.id -ne [string]$id -or -not $definition.name) { throw "Source classic $kind definition '$id' has an invalid ID or name" }
            if ($kind -eq 'build' -and ($definition.process.type -eq 2 -or $definition.process.yamlFilename)) { continue }
            $items.Add(@{ Key = "$kind`:$id"; Data = @{ Kind = $kind; Definition = $definition } })
        }
    }
    Invoke-MigrationItemsInternal $Context $Summary $items.ToArray() 'Invoke-MigrationClassicPipelineItemInternal'
}

function Invoke-MigrationClassicPipelineItemInternal {
    param($Context, $Data, $Tracker)
    $kind = $Data.Kind
    $definition = ConvertTo-AzDoHashtable $Data.Definition
    $id = [string]$definition.id
    Clear-MigrationDefinitionSecretsInternal $definition $Tracker
    $json = ConvertTo-Json -InputObject $definition -Depth 50 -Compress
    if ($json -match '"(queue|pool|agentpool)"\s*:') { $Tracker.Warnings += "Classic $kind '$($definition.name)' references a pool or queue; verify it on the target" }
    if ($json -match '"[^"]*(serviceconnection|serviceendpoint|connectedservice)[^"]*"\s*:') { $Tracker.Warnings += "Classic $kind '$($definition.name)' may reference service connections; verify them on the target" }
    if ($json -match '"(task|taskId)"\s*:') { $Tracker.Warnings += "Classic $kind '$($definition.name)' references tasks or extensions; verify them on the target" }
    if ($definition.triggers) { $Tracker.Warnings += "Classic $kind '$($definition.name)' retains triggers that may start runs on the target" }
    if ($kind -eq 'release') { $Tracker.Warnings += "Classic release '$($definition.name)' may reference source artifacts; verify them on the target" }
    $Tracker.Warnings += "Review classic $kind export '$($definition.name)' for unmarked sensitive values"
    $file = "$kind-$id-" + (ConvertTo-MigrationSafeNameInternal $definition.name) + '.json'
    Write-MigrationJsonInternal (Join-Path (Join-Path $Context.ProjectDir 'pipelines-classic') $file) $definition
    if ($Context.DryRun) { return }
    $targets = @(Get-MigrationRepositoriesInternal $Context.Target)
    Update-MigrationDefinitionRepositoriesInternal $definition $Context $targets
    $strip = @('_links','authoredBy','createdDate','draftOf','drafts','id','latestBuild','latestCompletedBuild','metrics','project','revision','uri','url')
    if ($kind -eq 'release') { $strip = @('_links','createdBy','createdOn','id','isDeleted','lastRelease','modifiedBy','modifiedOn','projectReference','revision','url') }
    foreach ($key in $strip) { $definition.Remove($key) }
    $request = @{ Method = 'POST'; Path = (ConvertTo-AzDoSegment $Context.Target.Project) + "/_apis/$kind/definitions"; Body = $definition }
    if ($kind -eq 'release') { $request.Service = 'vsrm'; $request.ApiVersion = '7.1-preview' }
    $created = Invoke-MigrationWriteInternal $Context $Tracker $request
    [int]$targetId = 0
    if (-not [int]::TryParse([string]$created.id, [ref]$targetId) -or $targetId -lt 1) { throw "Created classic $kind '$id' returned no valid ID" }
    Add-MigrationMapInternal $Tracker pipelines_classic "$kind`:$id" "$kind`:$targetId"
}
