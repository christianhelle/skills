function Set-ArtifactsDownloadFixture {
    param([object[]] $Items, [hashtable] $Blobs, [object[]] $References = @())
    $script:ArtifactsManifestId = ('A' * 64) + '01'
    $manifest = ConvertTo-Json -InputObject @{ items = $Items; manifestReferences = $References } -Depth 20 -Compress
    Add-Route $Server -Pattern '/_apis/ResourceAreas' -Body @{ value = @(
        @{ name = 'packaging'; locationUrl = "$($Server.BaseUrl)/org/" },
        @{ name = 'dedup'; locationUrl = "$($Server.BaseUrl)/org/" }
    ) }
    Add-Route $Server -Pattern '/_packaging/tools/upack/packages/cli/versions/1.2.3' -Body @{ manifestId = $script:ArtifactsManifestId }
    $urls = @{}
    $urls[$script:ArtifactsManifestId] = "$($Server.BaseUrl)/blobs/$script:ArtifactsManifestId"
    Add-Route $Server -Pattern "/blobs/$script:ArtifactsManifestId" -Bytes ([Text.Encoding]::UTF8.GetBytes($manifest)) -ContentType application/octet-stream
    foreach ($id in $Blobs.Keys) {
        $urls[$id] = "$($Server.BaseUrl)/blobs/$id" + '?sig=private-signature'
        $headers = @{}
        if ($Blobs[$id].Xpress) { $headers['Content-Encoding'] = 'xpress' }
        Add-Route $Server -Pattern "/blobs/$id" -Bytes $Blobs[$id].Bytes -Headers $headers -ContentType application/octet-stream
    }
    Add-Route $Server -Method POST -Pattern '/_apis/dedup/urls\?allowEdge=true' -Body $urls
}

Describe 'Universal Package native download' {
    It 'decodes an independently Windows-compressed vector with extended lengths and repeated matches' {
        Reset-Test
        $id = ('B' * 64) + '01'
        # RtlCompressBuffer, COMPRESSION_FORMAT_XPRESS; expected SHA-256 is of the original 9010 bytes.
        $vector = 'AAAAAGxpbmUgMCBvZiB0aGUgdW5pdmVyc2FsIHBhY2thZ2Ug27YoAGZpeHR1cmU7IGxBATFHAf8KeHh4WgEyXwENdQEzdwH/EI0BNI8BE6UBNacB/xa9ATa/ARnVAf//v2031wH/HO0BOO8BHwUCOQcC/yIdAjEPEQtgARcA/wL7EQcSDj8C/wKWBP8SEW8C/wv3ExSHAv8L7xQXnwL/C+cVGrcC/wvfFh3PAv8L1xcg5wL/C88YI/8C/wvHGSb//f+/FwP/CjK3GikvA/8LpxssRwP/C5ccL18D/wuHHTJ3A/8Ldx41jwP/C2cfOKcD/wtXIDu/A/8LRyE+1wP/CzciQe8D/wsnI0QHBP8KMxckRx8E/wsHJUo3BP8L9yVNTwT/C+cmUGcE/wvXJ1P//+//fwT/C8coVpcE/wu3KVmvBP8LpypcxwT/C5crX98E/wuHLGL3BP8FWgcA/4QT'
        Set-ArtifactsDownloadFixture -Items @(@{ path = '/native.bin'; blob = @{ id = $id; size = 9010 } }) `
            -Blobs @{ $id = @{ Xpress = $true; Bytes = [Convert]::FromBase64String($vector) } }
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            $dir = Join-Path $env:AZDO_PWSH_HOME native
            Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir | Out-Null
            $hash = (Get-FileHash -LiteralPath (Join-Path $dir native.bin) -Algorithm SHA256).Hash
            Assert-Equal '2716128B9AEFFD09F6E90F0369982457CEE4212DEC605F29ACE9CDCBA2BB2565' $hash
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }

    It 'rejects unexpected discovery hosts without sending the PAT there' {
        Reset-Test
        Add-Route $Server -Pattern '/_apis/ResourceAreas' -Body @{ value = @(@{ name = 'dedup'; locationUrl = 'https://untrusted.invalid/' }) }
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            Assert-Throws { Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path unused } -Like '*unexpected host*'
            Assert-Equal 1 @(Get-Requests $Server).Count
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }

    It 'refuses a dangling destination link instead of following it or reporting generic write failures' {
        Reset-Test
        $id = ('B' * 64) + '01'
        Set-ArtifactsDownloadFixture -Items @(@{ path = '/file'; blob = @{ id = $id; size = 1 } }) -Blobs @{ $id = @{ Bytes = [byte[]]@(1) } }
        $link = Join-Path $env:AZDO_PWSH_HOME linked
        $outside = Join-Path $env:AZDO_PWSH_HOME missing-target
        [void][IO.Directory]::CreateDirectory($outside)
        $kind = 'SymbolicLink'
        if ($env:OS -eq 'Windows_NT') { $kind = 'Junction' }
        New-Item -ItemType $kind -Path $link -Target $outside -ErrorAction Stop | Out-Null
        [IO.Directory]::Delete($outside)
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            Assert-Throws { Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $link } -Like '*symbolic link or junction*'
            Assert-True (-not (Test-Path -LiteralPath $outside))
        } finally {
            Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue
            [IO.Directory]::Delete($link)
        }
    }

    It 'decompresses the published MS-XCA repeating-string vector and writes empty files and directories' {
        Reset-Test
        $id = ('B' * 64) + '01'
        $empty = ('C' * 64) + '01'
        Set-ArtifactsDownloadFixture -Items @(
            @{ path = '/bin/tool.dll'; blob = @{ id = $id; size = 300 } },
            @{ path = '/empty.txt'; blob = @{ id = $empty; size = 0 } },
            @{ path = '/empty-dir'; type = 'EmptyDirectory' }
        ) -Blobs @{
            $id = @{ Xpress = $true; Bytes = [byte[]]@(255,255,255,31,97,98,99,23,0,15,255,38,1) }
            $empty = @{ Bytes = [byte[]]@() }
        }
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            $dir = Join-Path $env:AZDO_PWSH_HOME 'download'
            $result = Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir
            Assert-Equal 2 $result.FileCount
            Assert-Equal ('abc' * 100) ([IO.File]::ReadAllText((Join-Path (Join-Path $dir bin) tool.dll)))
            Assert-Equal 0 (Get-Item -LiteralPath (Join-Path $dir empty.txt)).Length
            Assert-True (Test-Path -LiteralPath (Join-Path $dir empty-dir) -PathType Container)
            foreach ($request in @(Get-Requests $Server -Pattern '/blobs/')) {
                Assert-True (-not $request.Headers.ContainsKey('Authorization'))
                Assert-True (-not $request.PathAndQuery.Contains('api-version'))
            }
            $resolve = (Get-Requests $Server -Method POST)[0]
            Assert-True ($resolve.Headers.Authorization -like 'Basic *')
            Assert-True ($resolve.Body.StartsWith('['))
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }

    It 'reassembles repeated dedup chunks in order and applies filters to relative paths' {
        Reset-Test
        $node = ('D' * 64) + '02'
        $chunk = ('E' * 64) + '01'
        $bytes = New-Object byte[] 76
        $bytes[0] = 1
        for ($entry = 0; $entry -lt 2; $entry++) {
            for ($i = 0; $i -lt 32; $i++) { $bytes[8 + $entry * 36 + $i] = 238 }
        }
        Set-ArtifactsDownloadFixture -Items @(
            @{ path = '/bin/tool.dll'; blob = @{ id = $node; size = 8 } },
            @{ path = '/ignored.txt'; blob = @{ id = $chunk; size = 4 } }
        ) -Blobs @{ $node = @{ Bytes = $bytes }; $chunk = @{ Bytes = [Text.Encoding]::ASCII.GetBytes('data') } }
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            $dir = Join-Path $env:AZDO_PWSH_HOME filtered
            $result = Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir -FileFilter '*.dll'
            Assert-Equal 1 $result.FileCount
            Assert-Equal 'datadata' ([IO.File]::ReadAllText((Join-Path (Join-Path $dir bin) tool.dll)))
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir ignored.txt)))
            Assert-Throws { Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir -FileFilter '*.exe' } -Like '*No files*match*'
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }

    It 'refuses traversal paths before creating the destination' {
        Reset-Test
        Set-ArtifactsDownloadFixture -Items @(@{ path = '/../escape'; blob = @{ id = ('E' * 64) + '01'; size = 1 } }) -Blobs @{}
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            $dir = Join-Path $env:AZDO_PWSH_HOME unsafe
            Assert-Throws { Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir } -Like '*unsafe path*'
            Assert-True (-not (Test-Path -LiteralPath $dir))
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }

    It 'rejects malformed compression without replacing an existing file' {
        Reset-Test
        $id = ('B' * 64) + '01'
        Set-ArtifactsDownloadFixture -Items @(@{ path = '/file'; blob = @{ id = $id; size = 300 } }) `
            -Blobs @{ $id = @{ Xpress = $true; Bytes = [byte[]]@(255,255,255,255,23,0,0) } }
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            $dir = Join-Path $env:AZDO_PWSH_HOME corrupt
            [void][IO.Directory]::CreateDirectory($dir)
            [IO.File]::WriteAllText((Join-Path $dir file), 'original')
            Assert-Throws { Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path $dir } -Like '*offset*'
            Assert-Equal 'original' ([IO.File]::ReadAllText((Join-Path $dir file)))
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }
}

Describe 'Universal Package publish protocol gate' {
    It 'fails explicitly before requests or helper downloads rather than claiming publish support' {
        Reset-Test
        $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
        try {
            Assert-Throws { Publish-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.4 -Path $env:AZDO_PWSH_HOME } -Like '*not yet supported*azdocli artifacts universal publish*'
            Assert-Equal 0 @(Get-Requests $Server).Count
        } finally { Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue }
    }
}

Describe 'Artifacts feed and package browsing' {
    It 'keeps feed scope organization-wide unless a project is requested' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/packaging/feeds' -Body @{ value = @(@{ name = 'tools' }) }
        Add-Route $Server -Pattern '^/org/proj/_apis/packaging/feeds' -Body @{ value = @(@{ name = 'project-feed' }) }
        Add-Route $Server -Pattern '^/org/web/_apis/packaging/feeds' -Body @{ value = @(@{ name = 'web-feed' }) }
        Assert-Equal 'tools' @(Get-AzDoArtifactFeed)[0].name
        Assert-Equal 'project-feed' @(Get-AzDoArtifactFeed -Scope project)[0].name
        Assert-Equal 'web-feed' @(Get-AzDoArtifactFeed -Project web)[0].name
        Reset-Test -Project ''
        Assert-Throws { Get-AzDoArtifactFeed -Scope project } -Like 'No project specified*'
    }

    It 'escapes feed names and pages filtered packages without collapsing result arrays' {
        Reset-Test
        $first = @(1..100 | ForEach-Object { @{ id = $_; name = "cli-$_" } })
        Add-Route $Server -Pattern '/Feeds/my tools/packages\?.*\$skip=100' -Body @{ value = @(@{ id = 101; name = 'cli-101' }) }
        Add-Route $Server -Pattern '/Feeds/my tools/packages\?' -Times 1 -Body @{ value = $first }
        $packages = @(Get-AzDoArtifactPackage -Feed 'my tools' -Protocol upack -Name cli)
        Assert-Equal 101 $packages.Count
        Assert-Equal 'cli-101' $packages[100].name
        $request = (Get-Requests $Server)[0]
        Assert-True ($request.RawUrl.Contains('my%20tools'))
        Assert-True ($request.PathAndQuery.Contains('protocolType=upack'))
        Assert-True ($request.PathAndQuery.Contains('packageNameQuery=cli'))
    }

    It 'resolves a whole package name and reports ambiguous protocols and missing packages' {
        Reset-Test
        Add-Route $Server -Pattern '/Feeds/tools/packages\?' -Body @{ value = @(
            @{ id = 'extras'; name = 'tool-extras'; protocolType = 'UPack' },
            @{ id = 'u'; name = 'Tool'; protocolType = 'UPack' },
            @{ id = 'n'; name = 'tool'; protocolType = 'NuGet' }
        ) }
        Add-Route $Server -Pattern '/Feeds/tools/Packages/n/versions\?' -Body @{ value = @(@{ version = '2.0.0' }) }
        Assert-Throws { Get-AzDoArtifactPackageVersion -Feed tools -Name tool } -Like '*Several packages*-Protocol*'
        Assert-Equal '2.0.0' @(Get-AzDoArtifactPackageVersion -Feed tools -Name tool -Protocol nuget)[0].version
        Assert-Throws { Get-AzDoArtifactPackageVersion -Feed tools -Name missing } -Like '*No package named*'
    }
}
