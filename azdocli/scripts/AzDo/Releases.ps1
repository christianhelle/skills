function Add-ReleasesStagesInternal {
    param($Release)
    $stages = @($Release.environments | Where-Object { $null -ne $_ } | ForEach-Object { [pscustomobject]@{ Name = $_.name; Status = $_.status } })
    $Release | Add-Member -NotePropertyName Stages -NotePropertyValue $stages -Force
    $Release
}

function Get-AzDoReleaseDefinition {
    <# .SYNOPSIS
    Equivalent of: azdocli releases definitions
    #>
    [CmdletBinding()]
    param([string] $Name, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    Invoke-AzDoPagedRequest -Service vsrm -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/release/definitions') -Query @{ searchText = $Name } -ApiVersion '7.1-preview'
}

function Get-AzDoRelease {
    <# .SYNOPSIS
    Equivalent of: azdocli releases list
    #>
    [CmdletBinding()]
    param([ValidateRange(1, 2147483647)] [int] $DefinitionId, [ValidateRange(1, 2147483647)] [int] $Top, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $query = [ordered]@{}
    if ($DefinitionId) { $query.definitionId = $DefinitionId }
    $count = 0
    while ($true) {
        if ($Top) { $query['$top'] = $Top - $count }
        $page = Invoke-AzDoRequest -Service vsrm -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/release/releases') -Query $query -ApiVersion '7.1-preview' -IncludeHeaders
        $items = @($page.Data.value | Where-Object { $null -ne $_ })
        foreach ($item in $items) {
            if ($Top -and $count -ge $Top) { break }
            $count++
            $item
        }
        if ($Top -and $count -ge $Top) { return }
        $token = 0
        if ($items.Count -eq 0 -or -not [int]::TryParse([string]$page.Headers['x-ms-continuationtoken'], [ref]$token)) { return }
        $query.continuationToken = $token
    }
}

function Show-AzDoRelease {
    <# .SYNOPSIS
    Equivalent of: azdocli releases show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $Id, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    Add-ReleasesStagesInternal (Invoke-AzDoRequest -Service vsrm -Path ((ConvertTo-AzDoSegment $proj) + "/_apis/release/releases/$Id") -ApiVersion '7.1-preview')
}

function New-AzDoRelease {
    <# .SYNOPSIS
    Equivalent of: azdocli releases create
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $DefinitionId,
        [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $BuildId,
        [string] $ArtifactAlias, [string] $Description, [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    $base = (ConvertTo-AzDoSegment $proj) + '/_apis/release'
    $definition = Invoke-AzDoRequest -Service vsrm -Path "$base/definitions/$DefinitionId" -ApiVersion '7.1-preview'
    $builds = @($definition.artifacts | Where-Object { $_.type -ceq 'Build' })
    $aliases = ($builds | ForEach-Object { $_.alias }) -join ', '
    if ($ArtifactAlias) {
        if (@($builds | Where-Object { $_.alias -ceq $ArtifactAlias }).Count -eq 0) { throw "The release definition has no build artifact with alias '$ArtifactAlias'. Available build aliases: $aliases" }
    } else {
        $primary = @($builds | Where-Object { $_.isPrimary -and $_.alias })
        if (-not $primary.Count) { throw "The release definition has no primary build artifact. Pass -ArtifactAlias with one of: $aliases" }
        $ArtifactAlias = $primary[0].alias
    }
    $body = [ordered]@{ definitionId = $DefinitionId; artifacts = @(@{ alias = $ArtifactAlias; instanceReference = @{ id = [string]$BuildId } }) }
    if ($Description) { $body.description = $Description }
    Add-ReleasesStagesInternal (Invoke-AzDoRequest -Service vsrm -Method POST -Path "$base/releases" -Body $body -ApiVersion '7.1-preview')
}
