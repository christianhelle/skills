function Get-ReposRepositoryListInternal {
    param([string] $Project)
    $data = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $Project) + '/_apis/git/repositories')
    , @($data.value | Where-Object { $null -ne $_ })
}

function Resolve-ReposRepositoryInternal {
    param([string] $Project, [string] $Repository)
    $repos = Get-ReposRepositoryListInternal $Project
    foreach ($repo in $repos) {
        if ($repo.name -ceq $Repository -or $repo.id -ceq $Repository) { return $repo }
    }
    if ($repos.Count -eq 0) { throw "No repositories found in project '$Project'" }
    throw "Repository '$Repository' not found in project '$Project'. Available repositories: $(@($repos | ForEach-Object { $_.name }) -join ', ')"
}

function Get-ReposRepositoryPathInternal {
    param([string] $Project, $Repository)
    (ConvertTo-AzDoSegment $Project) + '/_apis/git/repositories/' + (ConvertTo-AzDoSegment $Repository.id)
}

function Get-ReposShortBranchInternal {
    param([string] $RefName)
    if ($RefName -and $RefName.StartsWith('refs/heads/')) { return $RefName.Substring(11) }
    $RefName
}

function Get-ReposPropertyInternal {
    param($InputObject, [string] $Name)
    if ($null -ne $InputObject -and $InputObject.PSObject.Properties[$Name]) { return $InputObject.$Name }
    $null
}

function New-AzDoRepository {
    <# .SYNOPSIS
    Equivalent of: azdocli repos create
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Name, [string] $Project)
    $Project = Resolve-AzDoProject $Project
    Invoke-AzDoRequest -Method POST -Path ((ConvertTo-AzDoSegment $Project) + '/_apis/git/repositories') -Body @{ name = $Name }
}

function Get-AzDoRepository {
    <# .SYNOPSIS
    Equivalent of: azdocli repos list / azdocli repos show
    #>
    [CmdletBinding()]
    param([string] $Id, [string] $Project)
    $Project = Resolve-AzDoProject $Project
    if ($PSBoundParameters.ContainsKey('Id')) { return Resolve-ReposRepositoryInternal $Project $Id }
    Get-ReposRepositoryListInternal $Project | ForEach-Object { $_ }
}

function Remove-AzDoRepository {
    <# .SYNOPSIS
    Equivalent of: azdocli repos delete
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [switch] $Hard, [switch] $Yes)
    $Project = Resolve-AzDoProject $Project
    $action = "soft delete repository '$Id' in project '$Project'"
    if ($Hard) { $action = "permanently delete repository '$Id' in project '$Project' (purge from the recycle bin)" }
    Assert-AzDoConfirmed -Yes:$Yes -Action $action
    $repo = Resolve-ReposRepositoryInternal $Project $Id
    [void](Invoke-AzDoRequest -Method DELETE -Path (Get-ReposRepositoryPathInternal $Project $repo))
    $type = 'Soft'
    if ($Hard) {
        try {
            [void](Invoke-AzDoRequest -Method DELETE -Path ((ConvertTo-AzDoSegment $Project) + '/_apis/git/recycleBin/repositories/' + (ConvertTo-AzDoSegment $repo.id)))
        } catch { throw "Repository '$($repo.name)' was soft deleted but could not be purged: $($_.Exception.Message)" }
        $type = 'Hard'
    }
    [pscustomobject]@{ Id = $repo.id; Name = $repo.name; Project = $Project; DeleteType = $type }
}

function Get-AzDoRepositoryBranch {
    <# .SYNOPSIS
    Equivalent of: azdocli repos branches
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [string] $Filter, [ValidateRange(1, 2147483647)] [int] $Top)
    $Project = Resolve-AzDoProject $Project
    $repo = Resolve-ReposRepositoryInternal $Project $Id
    $query = [ordered]@{ filter = 'heads/'; filterContains = $Filter }
    if ($PSBoundParameters.ContainsKey('Top')) { $query['$top'] = $Top }
    $data = Invoke-AzDoRequest -Path ((Get-ReposRepositoryPathInternal $Project $repo) + '/refs') -Query $query
    foreach ($ref in @($data.value)) {
        if ($null -eq $ref) { continue }
        [pscustomobject]@{
            Name = Get-ReposShortBranchInternal $ref.name
            RefName = $ref.name; ObjectId = $ref.objectId
            IsDefault = ($ref.name -eq $repo.defaultBranch)
            IsLocked = [bool]$ref.isLocked
        }
    }
}

function Get-AzDoRepositoryCommit {
    <# .SYNOPSIS
    Equivalent of: azdocli repos commits
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Id, [string] $Project, [string] $Branch,
        [string] $Author, [string] $Path, [ValidateRange(1, 2147483647)] [int] $Top = 25
    )
    $Project = Resolve-AzDoProject $Project
    $repo = Resolve-ReposRepositoryInternal $Project $Id
    $query = [ordered]@{ 'searchCriteria.$top' = $Top; 'searchCriteria.author' = $Author; 'searchCriteria.itemPath' = $Path }
    if ($Branch) {
        $query['searchCriteria.itemVersion.version'] = Get-ReposShortBranchInternal $Branch
        $query['searchCriteria.itemVersion.versionType'] = 'branch'
    }
    $data = Invoke-AzDoRequest -Path ((Get-ReposRepositoryPathInternal $Project $repo) + '/commits') -Query $query
    foreach ($commit in @($data.value)) {
        if ($null -eq $commit) { continue }
        $comment = [string]$commit.comment
        $subject = ($comment -split "`r?`n")[0].Trim()
        if ($subject.Length -gt 60) { $subject = $subject.Substring(0, 57) + '...' }
        $date = $null
        if ($commit.author.date) { $date = [datetime]$commit.author.date }
        $commitId = [string]$commit.commitId
        [pscustomobject]@{
            CommitId = $commitId; ShortId = $commitId.Substring(0, [Math]::Min(8, $commitId.Length))
            Author = $commit.author.name; Email = $commit.author.email
            Date = $date; Subject = $subject; Comment = $comment
        }
    }
}

function Get-AzDoRepositoryItem {
    <# .SYNOPSIS
    Equivalent of: azdocli repos files
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [string] $Path = '/', [string] $Branch, [switch] $Recursive)
    $Project = Resolve-AzDoProject $Project
    $repo = Resolve-ReposRepositoryInternal $Project $Id
    $level = 'oneLevel'
    if ($Recursive) { $level = 'full' }
    $query = [ordered]@{ scopePath = $Path; recursionLevel = $level }
    if ($Branch) {
        $query['versionDescriptor.version'] = Get-ReposShortBranchInternal $Branch
        $query['versionDescriptor.versionType'] = 'branch'
    }
    $data = Invoke-AzDoRequest -Path ((Get-ReposRepositoryPathInternal $Project $repo) + '/items') -Query $query
    foreach ($item in @($data.value)) {
        if ($null -eq $item -or -not $item.path -or $item.path.Trim('/') -eq $Path.Trim('/')) { continue }
        [pscustomobject]@{ Path = $item.path; IsFolder = [bool]$item.isFolder; ObjectId = $item.objectId; GitObjectType = $item.gitObjectType }
    }
}

function Get-AzDoRepositoryFile {
    <# .SYNOPSIS
    Equivalent of: azdocli repos file
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Id, [string] $Project, [Parameter(Mandatory)] [string] $Path, [string] $Branch)
    $Project = Resolve-AzDoProject $Project
    $repo = Resolve-ReposRepositoryInternal $Project $Id
    $query = [ordered]@{ path = $Path; includeContent = $true }
    if ($Branch) {
        $query['versionDescriptor.version'] = Get-ReposShortBranchInternal $Branch
        $query['versionDescriptor.versionType'] = 'branch'
    }
    $item = Invoke-AzDoRequest -Path ((Get-ReposRepositoryPathInternal $Project $repo) + '/items') -Query $query
    if ($null -eq $item.content) { throw "'$Path' has no text content; it may be a folder or binary file" }
    [string]$item.content
}

function ConvertTo-ReposProcessArgumentInternal {
    param([string] $Value)
    if ($Value -and $Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append('"')
    $slashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $slashes++; continue }
        if ($ch -eq '"') { [void]$sb.Append('\', 2 * $slashes + 1) }
        elseif ($slashes) { [void]$sb.Append('\', $slashes) }
        [void]$sb.Append($ch)
        $slashes = 0
    }
    if ($slashes) { [void]$sb.Append('\', 2 * $slashes) }
    [void]$sb.Append('"')
    $sb.ToString()
}

function Start-ReposGitCloneInternal {
    param([string] $GitPath, $Entry)
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $GitPath
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $arguments = @('clone', '--', $Entry.Url, $Entry.Path)
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($arg in $arguments) { $psi.ArgumentList.Add($arg) }
    } else { $psi.Arguments = @($arguments | ForEach-Object { ConvertTo-ReposProcessArgumentInternal $_ }) -join ' ' }
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    if ($Entry.Header) {
        $index = 0
        if ($psi.EnvironmentVariables['GIT_CONFIG_COUNT'] -match '^\d+$') { $index = [int]$psi.EnvironmentVariables['GIT_CONFIG_COUNT'] }
        $psi.EnvironmentVariables["GIT_CONFIG_KEY_$index"] = 'http.extraHeader'
        $psi.EnvironmentVariables["GIT_CONFIG_VALUE_$index"] = $Entry.Header
        $index++
        $psi.EnvironmentVariables["GIT_CONFIG_KEY_$index"] = 'http.followRedirects'
        $psi.EnvironmentVariables["GIT_CONFIG_VALUE_$index"] = 'false'
        $psi.EnvironmentVariables['GIT_CONFIG_COUNT'] = [string]($index + 1)
    }
    $process = [Diagnostics.Process]::Start($psi)
    $process.StandardInput.Close()
    [pscustomobject]@{ Process = $process; Stdout = $process.StandardOutput.ReadToEndAsync(); Stderr = $process.StandardError.ReadToEndAsync(); Entry = $Entry }
}

function Copy-AzDoRepository {
    <# .SYNOPSIS
    Equivalent of: azdocli repos clone
    .DESCRIPTION
    Uses existing Git. Requires -Yes; skips occupied destinations. -Parallel runs
    up to -Concurrency (default 4, clamped to 1-8) child processes.
    #>
    [CmdletBinding()]
    param([string] $Project, [string] $TargetDir = '.', [switch] $Yes, [switch] $Parallel, [int] $Concurrency = 4)
    $Project = Resolve-AzDoProject $Project
    $repos = Get-ReposRepositoryListInternal $Project
    if (-not $repos.Count) { Write-Warning "No repositories found in project '$Project'"; return }
    Assert-AzDoConfirmed -Yes:$Yes -Action "clone $($repos.Count) repositories from project '$Project' into '$TargetDir'"
    foreach ($repo in $repos) {
        if (-not $repo.name -or $repo.name -match '[/\\:]' -or $repo.name -in @('.', '..') -or
            $repo.name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { throw "Unsafe repository name '$($repo.name)'" }
    }
    $limit = 1
    if ($Parallel) {
        $limit = [Math]::Max(1, [Math]::Min(8, $Concurrency))
        if ($Concurrency -ne $limit) { Write-Warning "Concurrency $Concurrency is outside 1-8; using $limit." }
    } elseif ($PSBoundParameters.ContainsKey('Concurrency')) { Write-Warning '-Concurrency requires -Parallel; cloning serially.' }
    $git = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TargetDir)
    if (-not (Test-Path -LiteralPath $root)) { [void](New-Item -ItemType Directory -Path $root -Force) }
    $context = Get-AzDoContext
    $orgUri = [uri]$context.Organization
    $auth = 'Authorization: Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':' + (ConvertFrom-AzDoSecureString $context.Session.Pat)))
    $pending = New-Object Collections.ArrayList
    $results = New-Object object[] $repos.Count
    for ($i = 0; $i -lt $repos.Count; $i++) {
        $repo = $repos[$i]
        $target = Join-Path $root $repo.name
        $reason = $null
        if (-not $repo.remoteUrl) { $reason = 'No clone URL available' }
        elseif ((Test-Path -LiteralPath $target) -and (
            (Test-Path -LiteralPath $target -PathType Leaf) -or
            ($null -ne (Get-ChildItem -LiteralPath $target -Force -ErrorAction Stop | Select-Object -First 1)))) { $reason = 'Destination already exists and is not empty' }
        if ($reason) {
            Write-Warning "Skipping $($repo.name): $reason"
            $results[$i] = [pscustomobject]@{ Name = $repo.name; Path = $target; Status = 'Skipped'; Error = $reason }
            continue
        }
        $remote = $null
        $header = $null
        if ([uri]::TryCreate($repo.remoteUrl, [UriKind]::Absolute, [ref]$remote) -and
            $remote.Scheme -in @('http', 'https') -and $remote.Authority -eq $orgUri.Authority -and $remote.Scheme -eq $orgUri.Scheme) { $header = $auth }
        [void]$pending.Add([pscustomobject]@{ Index = $i; Name = $repo.name; Url = $repo.remoteUrl; Path = $target; Header = $header })
    }
    $running = New-Object Collections.ArrayList
    $next = 0
    try {
        while ($next -lt $pending.Count -or $running.Count) {
            while ($next -lt $pending.Count -and $running.Count -lt $limit) {
                [void]$running.Add((Start-ReposGitCloneInternal -GitPath $git.Path -Entry $pending[$next]))
                $next++
            }
            foreach ($job in @($running | Where-Object { $_.Process.WaitForExit(50) })) {
                $errorText = $job.Stderr.GetAwaiter().GetResult().Trim()
                [void]$job.Stdout.GetAwaiter().GetResult()
                $status = 'Cloned'
                if ($job.Process.ExitCode -ne 0) { $status = 'Failed'; Write-Warning "Failed to clone $($job.Entry.Name): $errorText" }
                $results[$job.Entry.Index] = [pscustomobject]@{ Name = $job.Entry.Name; Path = $job.Entry.Path; Status = $status; Error = $errorText }
                $job.Process.Dispose()
                $running.Remove($job)
            }
        }
    } finally {
        foreach ($job in $running) {
            if (-not $job.Process.HasExited) { Stop-Process -Id $job.Process.Id; $job.Process.WaitForExit() }
            $job.Process.Dispose()
        }
    }
    $results
}
