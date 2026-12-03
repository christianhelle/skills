function Get-MigrationGitUrlInternal {
    param($Connection, [string] $Name)
    $Connection.Organization.TrimEnd('/') + '/' + (ConvertTo-AzDoSegment $Connection.Project) + '/_git/' + (ConvertTo-AzDoSegment $Name)
}

function Protect-MigrationGitOutputInternal {
    param($Context, [string] $Text)
    foreach ($connection in @($Context.Source, $Context.Target)) {
        $secret = ConvertFrom-AzDoSecureString $connection.Session.Pat
        if ($secret) {
            $encoded = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':' + $secret))
            $Text = $Text.Replace($secret, '[REDACTED]').Replace([uri]::EscapeDataString($secret), '[REDACTED]').Replace($encoded, '[REDACTED]')
        }
    }
    $Text
}

function Invoke-MigrationGitInternal {
    param($Context, $Connection, [string[]] $Arguments, [string] $Url, [string] $WorkingDirectory)
    $git = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $git.Path
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($argument in $Arguments) { $psi.ArgumentList.Add($argument) }
    } else { $psi.Arguments = @($Arguments | ForEach-Object { ConvertTo-ReposProcessArgumentInternal $_ }) -join ' ' }
    foreach ($name in @('GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY','GIT_ALTERNATE_OBJECT_DIRECTORIES','GIT_NAMESPACE')) {
        $psi.EnvironmentVariables.Remove($name)
    }
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $count = 0
    $existingCount = $psi.EnvironmentVariables['GIT_CONFIG_COUNT']
    if ($existingCount -and (-not [int]::TryParse($existingCount, [ref]$count) -or $count -lt 0)) { throw 'Invalid inherited GIT_CONFIG_COUNT; refusing to discard existing Git configuration' }
    $config = @(
        @{ Key = 'credential.helper'; Value = '' }
        @{ Key = 'http.extraHeader'; Value = '' }
        @{ Key = 'http.followRedirects'; Value = 'false' }
        @{ Key = 'push.followTags'; Value = 'false' }
    )
    if ($Url) {
        $secret = ConvertFrom-AzDoSecureString $Connection.Session.Pat
        $header = 'Authorization: Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':' + $secret))
        $config += @{ Key = "http.$Url.extraHeader"; Value = $header }
        $secret = $null
    }
    foreach ($entry in $config) {
        $psi.EnvironmentVariables["GIT_CONFIG_KEY_$count"] = $entry.Key
        $psi.EnvironmentVariables["GIT_CONFIG_VALUE_$count"] = $entry.Value
        $count++
    }
    $psi.EnvironmentVariables['GIT_CONFIG_COUNT'] = [string]$count
    $process = [Diagnostics.Process]::Start($psi)
    try {
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $out = $stdout.GetAwaiter().GetResult()
        $err = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            $detail = $err.Trim()
            if (-not $detail) { $detail = $out.Trim() }
            throw ('Git migration command failed: ' + (Protect-MigrationGitOutputInternal $Context $detail))
        }
        $out
    } finally { $process.Dispose() }
}

function Invoke-MigrationGitTransferInternal {
    param($Context, $Tracker, [string] $SourceUrl, [string] $TargetUrl)
    $existing = Invoke-MigrationGitInternal $Context $Context.Target @('ls-remote', '--', $TargetUrl) -Url $TargetUrl
    if ($existing.Trim()) { throw 'Target repository is not empty; refusing to push' }
    $temporary = Join-Path $Context.ProjectDir ('mirror-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $temporary -ErrorAction Stop)
    try {
        $clone = Join-Path $temporary 'source.git'
        [void](Invoke-MigrationGitInternal $Context $Context.Source @('clone', '--mirror', '--', $SourceUrl, $clone) -Url $SourceUrl)
        $output = Invoke-MigrationGitInternal $Context $Context.Source @('--git-dir', $clone, 'for-each-ref', '--format=%(refname)') -WorkingDirectory $clone
        $refs = @($output -split "`r?`n" | Where-Object { $_ })
        if (-not $refs.Count) { return }
        $args = @('--git-dir', $clone, 'push', '--atomic', '--no-follow-tags')
        foreach ($ref in $refs) {
            if ($ref -notmatch '^refs/[^:\s]+$') { throw "Git returned an invalid reference '$ref'" }
            $args += '--force-with-lease=' + $ref + ':'
        }
        $args += @('--', $TargetUrl)
        foreach ($ref in $refs) { $args += $ref + ':' + $ref }
        $Tracker.Attempted = $true
        [void](Invoke-MigrationGitInternal $Context $Context.Target $args -Url $TargetUrl -WorkingDirectory $clone)
    } finally { Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction Stop }
}

function Get-MigrationRepositoriesInternal {
    param($Connection)
    Invoke-AzDoPagedRequest -Path ((ConvertTo-AzDoSegment $Connection.Project) + '/_apis/git/repositories') -Session $Connection.Session
}

function Invoke-MigrationReposPhaseInternal {
    param($Context, $Summary)
    $source = @(Get-MigrationRepositoriesInternal $Context.Source)
    $targets = @{}
    if ($Context.TargetProject) {
        foreach ($repo in @(Get-MigrationRepositoriesInternal $Context.Target)) {
            if (-not $repo.id -or -not $repo.name -or $targets.ContainsKey($repo.name)) { throw 'Target repository list contains an invalid or ambiguous name' }
            $targets[$repo.name] = $repo
        }
    }
    $seen = @{}
    $items = @(foreach ($repo in $source) {
        if (-not $repo.id -or -not $repo.name -or $seen.ContainsKey($repo.name)) { throw 'Source repository list contains an invalid or ambiguous name' }
        $seen[$repo.name] = $true
        @{ Key = 'create:' + $repo.id; Data = @{ Repo = $repo; Existing = $targets[$repo.name] } }
    })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationRepositoryCreateItemInternal'
    if ($Summary.items_failed) { return }
    if (-not $Context.DryRun) {
        $targetsById = @{}
        foreach ($repo in @(Get-MigrationRepositoriesInternal $Context.Target)) { $targetsById[[string]$repo.id] = $repo }
    }
    $items = @(foreach ($repo in $source) {
        $id = $Context.State.id_maps.repos[[string]$repo.id]
        if (-not $id) { throw "Repository '$($repo.name)' has no target mapping" }
        $name = $repo.name
        if (-not $Context.DryRun) {
            $target = $targetsById[$id]
            if (-not $target -or -not $target.name) { throw "Mapped target repository '$id' is not available" }
            $name = $target.name
        }
        @{ Key = 'transfer:' + $repo.id; Data = @{ SourceName = $repo.name; TargetName = $name } }
    })
    Invoke-MigrationItemsInternal $Context $Summary $items 'Invoke-MigrationRepositoryTransferItemInternal'
}

function Invoke-MigrationRepositoryCreateItemInternal {
    param($Context, $Data, $Tracker)
    $target = $Data.Existing
    if (-not $target -and $Context.DryRun) {
        Add-MigrationMapInternal $Tracker repos $Data.Repo.id ('planned:' + $Data.Repo.id)
        return
    }
    if (-not $target) {
        $target = Invoke-MigrationWriteInternal $Context $Tracker @{
            Method = 'POST'; Path = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/git/repositories'
            Body = @{ name = $Data.Repo.name; project = @{ id = $Context.TargetProject.id } }
        }
    }
    Add-MigrationMapInternal $Tracker repos $Data.Repo.id $target.id
}

function Invoke-MigrationRepositoryTransferItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.DryRun) { return }
    $source = Get-MigrationGitUrlInternal $Context.Source $Data.SourceName
    $target = Get-MigrationGitUrlInternal $Context.Target $Data.TargetName
    Invoke-MigrationGitTransferInternal $Context $Tracker $source $target
}

function Get-MigrationWikisInternal {
    param($Connection)
    Invoke-AzDoPagedRequest -Path ((ConvertTo-AzDoSegment $Connection.Project) + '/_apis/wiki/wikis') -Session $Connection.Session
}

function Get-MigrationWikiRepositoryInternal {
    param($Connection, [string] $Id)
    $path = (ConvertTo-AzDoSegment $Connection.Project) + '/_apis/git/repositories/' + (ConvertTo-AzDoSegment $Id)
    $repo = Invoke-AzDoRequest -Path $path -Session $Connection.Session
    if (-not $repo.id -or $repo.id -ne $Id -or -not $repo.name) { throw "Wiki repository '$Id' could not be resolved" }
    $repo
}

function Invoke-MigrationWikisPhaseInternal {
    param($Context, $Summary)
    $all = @(Get-MigrationWikisInternal $Context.Source)
    $source = @($all | Where-Object type -eq projectWiki)
    if (@($all | Where-Object type -eq codeWiki).Count) { $Summary.warnings += 'Published code wikis are not migrated' }
    if ($source.Count -gt 1) { throw 'The source has multiple project wikis; refusing to choose one' }
    if (-not $source.Count) { return }
    $wiki = $source[0]
    if (-not $wiki.id -or -not $wiki.repositoryId) { throw 'The source project wiki is missing its wiki or repository ID' }
    $existing = @()
    if ($Context.TargetProject) { $existing = @(Get-MigrationWikisInternal $Context.Target | Where-Object type -eq projectWiki) }
    if ($existing.Count -gt 1) { throw 'The target has multiple project wikis; refusing to choose one' }
    $target = $null
    if ($existing.Count) { $target = $existing[0] }
    Invoke-MigrationItemsInternal $Context $Summary @(@{
        Key = 'create:' + $wiki.id; Data = @{ Wiki = $wiki; Existing = $target }
    }) 'Invoke-MigrationWikiCreateItemInternal'
    if ($Summary.items_failed) { return }
    $targetWikiId = $Context.State.id_maps.wikis[[string]$wiki.id]
    $targetRepoId = $Context.State.id_maps.wiki_repos[[string]$wiki.repositoryId]
    if (-not $targetWikiId -or -not $targetRepoId) { throw 'The project wiki has no saved target mapping' }
    if (-not $Context.DryRun) {
        $matches = @(Get-MigrationWikisInternal $Context.Target | Where-Object { $_.id -eq $targetWikiId -and $_.repositoryId -eq $targetRepoId -and $_.type -eq 'projectWiki' })
        if ($matches.Count -ne 1) { throw "Mapped target project wiki '$targetWikiId' is not available" }
    }
    Invoke-MigrationItemsInternal $Context $Summary @(@{
        Key = 'transfer:' + $wiki.id; Data = @{ SourceRepoId = $wiki.repositoryId; TargetRepoId = $targetRepoId }
    }) 'Invoke-MigrationWikiTransferItemInternal'
}

function Invoke-MigrationWikiCreateItemInternal {
    param($Context, $Data, $Tracker)
    $target = $Data.Existing
    if (-not $target -and $Context.DryRun) {
        Add-MigrationMapInternal $Tracker wikis $Data.Wiki.id ('planned:' + $Data.Wiki.id)
        Add-MigrationMapInternal $Tracker wiki_repos $Data.Wiki.repositoryId ('planned:' + $Data.Wiki.repositoryId)
        return
    }
    if (-not $target) {
        $target = Invoke-MigrationWriteInternal $Context $Tracker @{
            Method = 'POST'; Path = (ConvertTo-AzDoSegment $Context.Target.Project) + '/_apis/wiki/wikis'
            Body = @{ name = $Context.Target.Project; projectId = $Context.TargetProject.id; type = 'projectWiki' }
        }
    }
    if ($target.type -ne 'projectWiki' -or -not $target.id -or -not $target.repositoryId) { throw 'Target project wiki is missing its wiki or repository ID' }
    Add-MigrationMapInternal $Tracker wikis $Data.Wiki.id $target.id
    Add-MigrationMapInternal $Tracker wiki_repos $Data.Wiki.repositoryId $target.repositoryId
}

function Invoke-MigrationWikiTransferItemInternal {
    param($Context, $Data, $Tracker)
    if ($Context.DryRun) { return }
    $sourceRepo = Get-MigrationWikiRepositoryInternal $Context.Source $Data.SourceRepoId
    $targetRepo = Get-MigrationWikiRepositoryInternal $Context.Target $Data.TargetRepoId
    $source = Get-MigrationGitUrlInternal $Context.Source $sourceRepo.name
    $target = Get-MigrationGitUrlInternal $Context.Target $targetRepo.name
    Invoke-MigrationGitTransferInternal $Context $Tracker $source $target
}
