$script:ArtifactsApiVersion = '7.1-preview'

function Resolve-ArtifactsScopeInternal {
    param([string] $Scope, [string] $Project)
    if ($Project) { return $Project }
    if ($Scope -eq 'project') { return Resolve-AzDoProject '' }
    ''
}

function Get-ArtifactsFeedPathInternal {
    param([string] $Project, [string] $Feed)
    $prefix = ''
    if ($Project) { $prefix = (ConvertTo-AzDoSegment $Project) + '/' }
    $prefix + '_apis/packaging/Feeds/' + (ConvertTo-AzDoSegment $Feed)
}

function Get-AzDoArtifactFeed {
    <# .SYNOPSIS
    Equivalent of: azdocli artifacts feeds list
    #>
    [CmdletBinding()]
    param([ValidateSet('organization', 'project')] [string] $Scope = 'organization', [string] $Project)
    $proj = Resolve-ArtifactsScopeInternal $Scope $Project
    $prefix = ''
    if ($proj) { $prefix = (ConvertTo-AzDoSegment $proj) + '/' }
    Invoke-AzDoPagedRequest -Service feeds -ApiVersion $script:ArtifactsApiVersion -Path ($prefix + '_apis/packaging/feeds')
}

function Get-AzDoArtifactPackage {
    <# .SYNOPSIS
    Equivalent of: azdocli artifacts packages list
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Feed,
        [ValidateSet('upack', 'nuget', 'npm', 'maven', 'pypi', 'cargo')] [string] $Protocol,
        [string] $Name, [ValidateSet('organization', 'project')] [string] $Scope = 'organization', [string] $Project
    )
    $proj = Resolve-ArtifactsScopeInternal $Scope $Project
    Invoke-AzDoSkipPagedRequest -Service feeds -ApiVersion $script:ArtifactsApiVersion `
        -Path ((Get-ArtifactsFeedPathInternal $proj $Feed) + '/packages') `
        -Query @{ protocolType = $Protocol; packageNameQuery = $Name }
}

function Get-AzDoArtifactPackageVersion {
    <# .SYNOPSIS
    Equivalent of: azdocli artifacts packages versions
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Feed, [Parameter(Mandatory)] [string] $Name,
        [ValidateSet('upack', 'nuget', 'npm', 'maven', 'pypi', 'cargo')] [string] $Protocol,
        [ValidateSet('organization', 'project')] [string] $Scope = 'organization', [string] $Project
    )
    $proj = Resolve-ArtifactsScopeInternal $Scope $Project
    $listParameters = @{ Feed = $Feed; Name = $Name; Project = $proj; Scope = $Scope }
    if ($Protocol) { $listParameters.Protocol = $Protocol }
    $matched = @(Get-AzDoArtifactPackage @listParameters |
        Where-Object { $_.name -eq $Name -and (-not $Protocol -or $_.protocolType -eq $Protocol) })
    if ($matched.Count -eq 0) { throw "No package named '$Name' was found in the feed" }
    if ($matched.Count -gt 1) {
        $protocols = ($matched | ForEach-Object { $_.protocolType }) -join ', '
        throw "Several packages are named '$Name' ($protocols). Pass -Protocol to pick one"
    }
    Invoke-AzDoSkipPagedRequest -Service feeds -ApiVersion $script:ArtifactsApiVersion `
        -Path ((Get-ArtifactsFeedPathInternal $proj $Feed) + '/Packages/' + (ConvertTo-AzDoSegment $matched[0].id) + '/versions')
}
