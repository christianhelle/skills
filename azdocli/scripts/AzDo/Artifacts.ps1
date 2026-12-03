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

function Get-ArtifactsServicesInternal {
    $areas = Invoke-AzDoRequest -Path '_apis/ResourceAreas' -ApiVersion '7.1-preview.1'
    $packages = @($areas.value | Where-Object { $_.locationUrl -like '*pkgs.*' } | Select-Object -First 1)
    $packageUrl = Get-AzDoServiceUrl -Organization (Get-AzDoContext).Organization -Service pkgs
    if ($packages.Count) { $packageUrl = $packages[0].locationUrl }
    $dedup = @($areas.value | Where-Object { $_.name -eq 'dedup' } | Select-Object -First 1)
    if (-not $dedup.Count -or -not $dedup[0].locationUrl) { throw "Could not find 'dedup' service in ResourceAreas" }
    $urls = @{ pkgs = [string]$packageUrl; vsblob = [string]$dedup[0].locationUrl }
    foreach ($service in @($urls.Keys)) {
        $expected = [uri](Get-AzDoServiceUrl -Organization (Get-AzDoContext).Organization -Service $service)
        $actual = [uri]$urls[$service]
        if (-not $actual.IsAbsoluteUri -or $actual.GetLeftPart([UriPartial]::Authority) -ne $expected.GetLeftPart([UriPartial]::Authority)) {
            throw "Azure Artifacts $service service is at an unexpected host; expected '$($expected.GetLeftPart([UriPartial]::Authority))'"
        }
        $urls[$service] = $actual.AbsoluteUri.TrimEnd('/')
    }
    $urls
}

function Get-ArtifactsBlobUrlsInternal {
    param([string] $ServiceUrl, [string[]] $Ids)
    $unique = @($Ids | Select-Object -Unique)
    $map = @{}
    for ($offset = 0; $offset -lt $unique.Count; $offset += 500) {
        $last = [Math]::Min($offset + 499, $unique.Count - 1)
        $batch = @($unique[$offset..$last])
        foreach ($id in $batch) {
            if ($id -notmatch '^[0-9a-fA-F]{66}$') { throw "Invalid package blob ID '$id'" }
        }
        $body = ConvertTo-Json -InputObject $batch -Compress
        $result = Invoke-AzDoRequest -Method POST -Url "$ServiceUrl/_apis/dedup/urls?allowEdge=true" -Service vsblob `
            -RawBody ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8; api-version=1.0-preview'
        foreach ($property in $result.PSObject.Properties) { $map[$property.Name] = [string]$property.Value }
    }
    foreach ($id in $unique) {
        if (-not $map[$id]) { throw "The blob store returned no URL for blob $id" }
    }
    $map
}

function Get-ArtifactsBlobInternal {
    param([string] $Url)
    $response = Invoke-AzDoRequest -Url $Url -Anonymous -AsBytes -IncludeHeaders
    [byte[]]$bytes = $response.Data
    if ($null -eq $bytes) { $bytes = New-Object byte[] 0 }
    $encoding = $response.Headers['content-encoding']
    if ($encoding -eq 'xpress') { $bytes = Expand-XpressLz77Internal $bytes }
    elseif ($encoding -and $encoding -ne 'identity') { throw "Unsupported package blob content encoding '$encoding'" }
    , $bytes
}

function Write-ArtifactsContentInternal {
    param([string] $ServiceUrl, [string] $Id, [string] $Url, [IO.Stream] $Stream)
    [byte[]]$bytes = Get-ArtifactsBlobInternal $Url
    if (-not $Id.EndsWith('02')) { $Stream.Write($bytes, 0, $bytes.Length); return }
    if ($bytes.Length -lt 40 -or ($bytes.Length - 4) % 36 -ne 0) { throw "Invalid dedup node size for blob $Id" }
    $chunks = @(
        for ($offset = 4; $offset -lt $bytes.Length; $offset += 36) {
            ([BitConverter]::ToString($bytes, $offset + 4, 32).Replace('-', '')) + '01'
        }
    )
    $urls = Get-ArtifactsBlobUrlsInternal $ServiceUrl $chunks
    foreach ($chunk in $chunks) {
        [byte[]]$content = Get-ArtifactsBlobInternal $urls[$chunk]
        $Stream.Write($content, 0, $content.Length)
    }
}

function Resolve-ArtifactsTargetInternal {
    param([string] $Root, [string] $ItemPath)
    $relative = $ItemPath.TrimStart('/')
    $separators = [char[]]@('/')
    if (Test-AzDoWindows) { $separators = [char[]]@('/', '\') }
    $parts = $relative.Split($separators)
    foreach ($part in $parts) {
        if (-not $part -or $part -eq '.' -or $part -eq '..' -or $part.IndexOf([char]0) -ge 0) { throw "Package contains unsafe path '$ItemPath'" }
        if ((Test-AzDoWindows) -and ($part.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $part -match '[. ]$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)')) {
            throw "Package contains unsafe path '$ItemPath'"
        }
    }
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, ($parts -join [IO.Path]::DirectorySeparatorChar)))
    $prefix = $Root.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $comparison = [StringComparison]::Ordinal
    if (Test-AzDoWindows) { $comparison = [StringComparison]::OrdinalIgnoreCase }
    if (-not $full.StartsWith($prefix, $comparison)) { throw "Package contains unsafe path '$ItemPath'" }
    [pscustomobject]@{ Full = $full; Parts = $parts; Relative = $parts -join '/' }
}

function Assert-ArtifactsTargetInternal {
    param([string] $Root, [string[]] $Parts)
    $current = $Root
    $paths = @($Root)
    foreach ($part in $Parts) { $current = [IO.Path]::Combine($current, $part); $paths += $current }
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Refusing to write through symbolic link or junction '$path'" }
    }
}

function Save-AzDoUniversalPackage {
    <# .SYNOPSIS
    Equivalent of: azdocli artifacts universal download
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Feed, [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Version, [Parameter(Mandatory)] [string] $Path,
        [string] $FileFilter, [ValidateSet('organization', 'project')] [string] $Scope = 'organization', [string] $Project
    )
    Assert-AzDoCloud 'Universal Packages'
    $proj = Resolve-ArtifactsScopeInternal $Scope $Project
    $root = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    $services = Get-ArtifactsServicesInternal
    $metadataUrl = $services.pkgs
    if ($proj) { $metadataUrl += '/' + (ConvertTo-AzDoSegment $proj) }
    $metadataUrl += '/_packaging/' + (ConvertTo-AzDoSegment $Feed) + '/upack/packages/' + (ConvertTo-AzDoSegment $Name) + '/versions/' + (ConvertTo-AzDoSegment $Version)
    $metadata = Invoke-AzDoRequest -Url $metadataUrl -Service pkgs -Query @{ intent = 'Download'; 'api-version' = '7.1-preview.1' }
    if (-not $metadata.manifestId) { throw "The feed returned no manifest for $Name $Version" }
    $manifestId = [string]$metadata.manifestId
    $urls = Get-ArtifactsBlobUrlsInternal $services.vsblob @($manifestId)
    $stream = New-Object IO.MemoryStream
    try {
        Write-ArtifactsContentInternal $services.vsblob $manifestId $urls[$manifestId] $stream
        $manifest = ConvertFrom-Json ([Text.Encoding]::UTF8.GetString($stream.ToArray()).TrimStart([char]0xFEFF))
    } finally { $stream.Dispose() }
    if (@($manifest.manifestReferences | Where-Object { $null -ne $_ }).Count) { throw 'Referenced package manifests are not supported by this backend or upstream azdocli' }
    if (-not $manifest.PSObject.Properties['items']) { throw 'Package manifest contains no item list' }
    $files = New-Object Collections.ArrayList
    $directories = New-Object Collections.ArrayList
    foreach ($item in $manifest.items) {
        $target = Resolve-ArtifactsTargetInternal $root ([string]$item.path)
        Assert-ArtifactsTargetInternal $root $target.Parts
        if ($item.type -eq 'EmptyDirectory') {
            if (-not $FileFilter) { [void]$directories.Add($target) }
            continue
        }
        if ($FileFilter) {
            $pattern = '^' + ([regex]::Escape($FileFilter).Replace('\*', '.*').Replace('\?', '.')) + '$'
            if (-not [regex]::IsMatch($target.Relative, $pattern, [Text.RegularExpressions.RegexOptions]::Singleline)) { continue }
        }
        if (-not $item.blob.id) { throw "Package manifest lists '$($item.path)' without content" }
        [void]$files.Add([pscustomobject]@{ Target = $target; Id = [string]$item.blob.id; Size = $item.blob.size })
    }
    if ($FileFilter -and -not $files.Count) { throw "No files in $Name $Version match the file filter" }
    Assert-ArtifactsTargetInternal $root @()
    [void][IO.Directory]::CreateDirectory($root)
    $urls = Get-ArtifactsBlobUrlsInternal $services.vsblob @($files | ForEach-Object { $_.Id })
    foreach ($file in $files) {
        Assert-ArtifactsTargetInternal $root $file.Target.Parts
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file.Target.Full))
        $temporary = [IO.Path]::Combine([IO.Path]::GetDirectoryName($file.Target.Full), [IO.Path]::GetRandomFileName())
        try {
            $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try {
                Write-ArtifactsContentInternal $services.vsblob $file.Id $urls[$file.Id] $stream
                if ($null -ne $file.Size -and $stream.Length -ne [long]$file.Size) { throw "Package file '$($file.Target.Relative)' size mismatch: expected $($file.Size), received $($stream.Length)" }
            } finally { $stream.Dispose() }
            Assert-ArtifactsTargetInternal $root $file.Target.Parts
            Move-Item -LiteralPath $temporary -Destination $file.Target.Full -Force -ErrorAction Stop
        } finally {
            if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        }
    }
    foreach ($directory in $directories) {
        Assert-ArtifactsTargetInternal $root $directory.Parts
        [void][IO.Directory]::CreateDirectory($directory.Full)
    }
    [pscustomobject]@{ Feed = $Feed; Name = $Name; Version = $Version; Path = $root; FileCount = $files.Count; Files = @($files | ForEach-Object { $_.Target.Relative }) }
}

function Publish-AzDoUniversalPackage {
    <# .SYNOPSIS
    Equivalent of: azdocli artifacts universal publish (not yet supported).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Feed, [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Version, [Parameter(Mandatory)] [string] $Path,
        [string] $Description, [ValidateSet('organization', 'project')] [string] $Scope = 'organization', [string] $Project
    )
    throw 'Universal Package publishing is not yet supported by the PowerShell backend: the upload protocol is unverified. Use azdocli artifacts universal publish on a machine where it is allowed. No upload was attempted.'
}
