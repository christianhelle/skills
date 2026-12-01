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
    param([ValidateRange(1, 2147483647)] [int] $Id, [string] $Name, [string] $FolderPath, [string] $Project, [switch] $Web)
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
        [string] $Branch, [string] $CommitId, [string[]] $Variables, [string[]] $Parameters, [switch] $Web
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
