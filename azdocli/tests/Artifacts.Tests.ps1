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
