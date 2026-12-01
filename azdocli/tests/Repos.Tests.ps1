function Add-ReposTestRepositories {
    param([object[]] $Repositories, [string] $Project = 'proj')
    if (-not $PSBoundParameters.ContainsKey('Repositories')) {
        $Repositories = @(
            @{ id = 'r1'; name = 'api'; defaultBranch = 'refs/heads/main'; project = @{ id = 'p1'; name = $Project } },
            @{ id = 'r2'; name = 'web'; project = @{ id = 'p1'; name = $Project } }
        )
    }
    Add-Route $Server -Pattern ('^/org/' + [regex]::Escape($Project) + '/_apis/git/repositories\?') -Body @{ value = @($Repositories) }
}

Describe 'Repositories' {
    It 'creates a repository in the default project' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/repositories\?' -Body @{ id = 'new' }
        Assert-Equal 'new' (New-AzDoRepository -Name NewRepo).id
        $request = @(Get-Requests $Server -Method POST)[0]
        Assert-Equal '/org/proj/_apis/git/repositories' $request.Path
        Assert-Equal 'NewRepo' (Get-RequestJson $request).name
    }

    It 'lists repositories in an encoded project and resolves exact names or IDs' {
        Reset-Test
        Add-ReposTestRepositories -Project 'My Project'
        Assert-Equal 2 @(Get-AzDoRepository -Project 'My Project').Count
        Assert-Equal 'r2' (Get-AzDoRepository -Id web -Project 'My Project').id
        Assert-Equal 'api' (Get-AzDoRepository -Id r1 -Project 'My Project').name
        Assert-True ((Get-Requests $Server -Pattern repositories)[0].RawUrl -like '/org/My%20Project/*')
        Assert-Throws { Get-AzDoRepository -Id API -Project 'My Project' } -Like '*Available repositories: api, web'
    }

    It 'requires a project and explains missing repositories' {
        Reset-Test -Project ''
        Assert-Throws { Get-AzDoRepository } -Like '*project*'
        Add-ReposTestRepositories -Repositories @()
        Assert-Throws { Get-AzDoRepository -Id api -Project proj } -Like '*No repositories found*'
    }

    It 'requires confirmation before soft deletion and purges only for hard deletion' {
        Reset-Test
        Add-ReposTestRepositories
        Add-Route $Server -Method DELETE -Pattern '/repositories/r1\?' -Status 204
        Assert-Throws { Remove-AzDoRepository -Id api } -Like '*Confirmation required*'
        Assert-Equal 0 @(Get-Requests $Server).Count
        Assert-Equal 'Soft' (Remove-AzDoRepository -Id api -Yes).DeleteType
        Assert-Equal 1 @(Get-Requests $Server -Method DELETE).Count
        Add-Route $Server -Method DELETE -Pattern '/recycleBin/repositories/r1\?' -Status 204
        Assert-Equal 'Hard' (Remove-AzDoRepository -Id api -Hard -Yes).DeleteType
        $deletes = @(Get-Requests $Server -Method DELETE)
        Assert-Equal 3 $deletes.Count
        Assert-Equal '/org/proj/_apis/git/recycleBin/repositories/r1' $deletes[2].Path
    }

    It 'marks default and locked branches while preserving filters' {
        Reset-Test
        Add-ReposTestRepositories
        Add-Route $Server -Pattern '/r1/refs\?' -Body @{ value = @(
            @{ name = 'refs/heads/feature/a'; isLocked = $true },
            @{ name = 'refs/heads/main' }
        ) }
        $branches = @(Get-AzDoRepositoryBranch -Id api -Filter a -Top 20)
        Assert-Equal 'feature/a' $branches[0].Name
        Assert-True $branches[0].IsLocked
        Assert-True $branches[1].IsDefault
        $query = (Get-Requests $Server -Pattern '/refs')[0].PathAndQuery
        Assert-True ($query -like '*filter=heads/*')
        Assert-True ($query -like '*filterContains=a*')
        Assert-True ($query -like '*$top=20*')
    }

    It 'filters commit history by branch author and path' {
        Reset-Test
        Add-ReposTestRepositories
        Add-Route $Server -Pattern '/r1/commits\?' -Body @{ value = @(
            @{ commitId = '0123456789abcdef'; comment = "Fix login`nDetails"; author = @{ name = 'Alex'; date = '2026-01-02T03:04:05Z' } }
        ) }
        $commit = @(Get-AzDoRepositoryCommit -Id api -Branch refs/heads/develop -Author 'Alex Smith' -Path src)[0]
        Assert-Equal '01234567' $commit.ShortId
        Assert-Equal 'Fix login' $commit.Subject
        Assert-Equal 2026 $commit.Date.Year
        $query = (Get-Requests $Server -Pattern '/commits')[0].PathAndQuery
        foreach ($part in @('searchCriteria.$top=25', 'searchCriteria.itemVersion.version=develop', 'searchCriteria.author=Alex Smith', 'searchCriteria.itemPath=src')) {
            Assert-True ($query.Contains($part)) $query
        }
    }

    It 'lists immediate or recursive files without returning the scope folder' {
        Reset-Test
        Add-ReposTestRepositories
        Add-Route $Server -Pattern '/r1/items\?' -Body @{ value = @(
            @{ path = '/src'; isFolder = $true }, @{ path = '/src/main.rs' }
        ) }
        $items = @(Get-AzDoRepositoryItem -Id api -Path /src/ -Branch develop -Recursive)
        Assert-Equal 1 $items.Count
        Assert-Equal '/src/main.rs' $items[0].Path
        $query = (Get-Requests $Server -Pattern '/items')[0].PathAndQuery
        Assert-True ($query -like '*recursionLevel=full*')
        Assert-True ($query -like '*versionDescriptor.version=develop*')
    }

    It 'reads text content and rejects folders without text' {
        Reset-Test
        Add-ReposTestRepositories
        Add-Route $Server -Pattern '/r1/items\?' -Body @{ content = "# Hello`nWorld" }
        Assert-Equal "# Hello`nWorld" (Get-AzDoRepositoryFile -Id api -Path /README.md -Branch develop)
        $query = (Get-Requests $Server -Pattern '/items')[0].PathAndQuery
        Assert-True ($query -like '*includeContent=true*')
        Add-Route $Server -Pattern '/r1/items\?' -Body @{ isFolder = $true }
        Assert-Throws { Get-AzDoRepositoryFile -Id api -Path /src } -Like '*has no text content*'
    }
}

Describe 'Repository clone' {
    It 'requires confirmation before creating the destination' {
        Reset-Test
        Add-ReposTestRepositories
        $target = Join-Path $env:AZDO_PWSH_HOME 'unconfirmed'
        Assert-Throws { Copy-AzDoRepository -TargetDir $target } -Like '*Confirmation required*'
        Assert-True (-not (Test-Path -LiteralPath $target))
    }

    It 'clones local git repositories in parallel without overwriting existing targets' {
        Reset-Test
        $source = Join-Path $env:AZDO_PWSH_HOME 'source'
        & git init -q $source
        if ($LASTEXITCODE) { throw 'git init failed' }
        [IO.File]::WriteAllText((Join-Path $source 'README.md'), 'hello')
        & git -C $source add README.md
        & git -C $source -c user.name=Test -c user.email=test@example.com commit -q -m init
        if ($LASTEXITCODE) { throw 'git commit failed' }
        Add-ReposTestRepositories -Repositories @(
            @{ name = 'one'; remoteUrl = $source },
            @{ name = 'two'; remoteUrl = $source },
            @{ name = 'existing'; remoteUrl = $source }
        )
        $target = Join-Path $env:AZDO_PWSH_HOME 'clones'
        $existing = Join-Path $target 'existing'
        [void](New-Item -ItemType Directory -Path $existing -Force)
        [IO.File]::WriteAllText((Join-Path $existing 'keep.txt'), 'mine')
        $results = @(Copy-AzDoRepository -TargetDir $target -Yes -Parallel -Concurrency 2 -WarningAction SilentlyContinue)
        Assert-Equal 2 @($results | Where-Object { $_.Status -eq 'Cloned' }).Count
        Assert-Equal 'hello' ([IO.File]::ReadAllText((Join-Path (Join-Path $target 'one') 'README.md')))
        Assert-True (Test-Path -LiteralPath (Join-Path $existing 'keep.txt'))
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $existing 'README.md')))
    }

    It 'keeps git credentials in the child process without changing parent configuration' {
        Reset-Test
        Add-ReposTestRepositories -Repositories @(@{ name = 'api'; remoteUrl = "$($Server.BaseUrl)/org/proj/_git/api" })
        $originalConfigCount = $env:GIT_CONFIG_COUNT
        $results = @(Copy-AzDoRepository -TargetDir (Join-Path $env:AZDO_PWSH_HOME 'auth') -Yes -WarningAction SilentlyContinue)
        Assert-Equal 'Failed' $results[0].Status
        $requests = @(Get-Requests $Server -Pattern '/_git/api/info/refs')
        Assert-True ($requests.Count -gt 0) $results[0].Error
        Assert-Equal ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':test-pat'))) $requests[0].Headers['Authorization']
        Assert-Equal $originalConfigCount $env:GIT_CONFIG_COUNT
    }

    It 'refuses authenticated git redirects to another server' {
        Reset-Test
        $other = Start-FixtureServer
        try {
            Add-Route $Server -Pattern '/_git/api/info/refs' -Status 302 -Headers @{ Location = "$($other.BaseUrl)/refs" }
            Add-Route $other -Pattern '/refs' -Body 'not a git repository'
            Add-ReposTestRepositories -Repositories @(@{ name = 'api'; remoteUrl = "$($Server.BaseUrl)/org/proj/_git/api" })
            $results = @(Copy-AzDoRepository -TargetDir (Join-Path $env:AZDO_PWSH_HOME 'redirect-clone') -Yes -WarningAction SilentlyContinue)
            Assert-Equal 'Failed' $results[0].Status
            Assert-True (@(Get-Requests $Server -Pattern '/info/refs').Count -gt 0)
            Assert-Equal 0 @(Get-Requests $other).Count
        } finally { Stop-FixtureServer $other }
    }

    It 'rejects unsafe repository destination names before starting git' {
        Reset-Test
        Add-ReposTestRepositories -Repositories @(@{ name = '..\outside'; remoteUrl = "$($Server.BaseUrl)/org/_git/x" })
        Assert-Throws { Copy-AzDoRepository -TargetDir (Join-Path $env:AZDO_PWSH_HOME 'safe') -Yes } -Like '*Unsafe repository name*'
        Assert-Equal 0 @(Get-Requests $Server -Pattern '/_git/').Count
    }
}
