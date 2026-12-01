function Initialize-MigrationFixture {
    param([switch] $TargetMissing)
    Clear-Fixture $Server
    Disconnect-AzDo -All
    foreach ($org in 'src', 'dst') {
        Add-Route $Server -Pattern "^/$org/_apis/connectionData" -Body @{ authenticatedUser = @{ id = "$org-user"; providerDisplayName = "$org user" } }
        Connect-AzDo -Organization "$($Server.BaseUrl)/$org" -Pat (ConvertTo-SecureString "$org-pat" -AsPlainText -Force) -ProfileName $org -WarningAction SilentlyContinue | Out-Null
    }
    Add-Route $Server -Pattern '^/src/_apis/projects\?' -Body @{ value = @(@{ id = 'sp1'; name = 'Old'; description = 'Source'; visibility = 'private' }) }
    $targets = @(@{ id = 'tp1'; name = 'New' })
    if ($TargetMissing) { $targets = @() }
    Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = $targets }
    $Server.State.Requests.Clear()
    Join-Path $env:AZDO_PWSH_HOME ('migration-' + [guid]::NewGuid().ToString('N'))
}

function Invoke-MigrationFixture {
    param([hashtable] $Options)
    Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile dst -Source Old -Target New -WarningAction SilentlyContinue @Options
}

function Restore-MigrationGitEnvironment {
    param([hashtable] $Saved)
    foreach ($name in $Saved.Keys) {
        if ($null -eq $Saved[$name]) { Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($name, $Saved[$name], 'Process') }
    }
}

function Initialize-MigrationMappedRepositoryFixture {
    $out = Initialize-MigrationFixture
    $directory = Join-Path $env:AZDO_PWSH_HOME ('git-pair-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $directory)
    $source = Join-Path $directory 'src.git'
    $target = Join-Path $directory 'dst.git'
    $config = Join-Path $directory 'config'
    $names = @('GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM','GIT_ALLOW_PROTOCOL','GIT_CONFIG_COUNT')
    $saved = @{}
    foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    try {
        $env:GIT_CONFIG_GLOBAL = $config
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_ALLOW_PROTOCOL = 'file'
        $env:GIT_CONFIG_COUNT = '0'
        & git init -q --bare $source
        & git init -q --bare $target
        & git config --file $config ("url.$(([uri]$source).AbsoluteUri).insteadOf") "$($Server.BaseUrl)/src/Old/_git/Web"
        & git config --file $config ("url.$(([uri]$target).AbsoluteUri).insteadOf") "$($Server.BaseUrl)/dst/New/_git/Web"
        Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories\?' -Body @{ value = @(@{ id = 's-repo'; name = 'Web' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories\?' -Body @{ value = @(@{ id = 't-repo'; name = 'Web' }) }
        Invoke-MigrationFixture @{ Phases = 'repos'; OutputDir = $out; Yes = $true } | Out-Null
    } finally {
        Restore-MigrationGitEnvironment $saved
    }
    $out
}

Describe 'Migration project' {
    It 'dry-runs all phases for empty projects without mutating the target' {
        $out = Initialize-MigrationFixture
        foreach ($group in @('areas','iterations')) {
            Add-Route $Server -Pattern "^/src/Old/_apis/wit/classificationnodes/$group\?" -Body @{ name = 'Old' }
            Add-Route $Server -Pattern "^/dst/New/_apis/wit/classificationnodes/$group\?" -Body @{ name = 'New' }
        }
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/wiki/wikis\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ queryType = 'flat'; workItems = @() }
        foreach ($route in @('distributedtask/variablegroups','serviceendpoint/endpoints','pipelines','build/definitions','release/definitions','testplan/plans')) {
            Add-Route $Server -Pattern "^/src/Old/_apis/$route\?" -Body @{ value = @() }
        }
        $result = Invoke-MigrationFixture @{ OutputDir = $out; DryRun = $true }
        Assert-Equal 19 @($result.Phases | Where-Object status -eq done).Count
        Assert-Equal 0 @(Get-Requests $Server | Where-Object { $_.Method -in @('POST','PATCH','PUT','DELETE') -and $_.Path -like '/dst/*' }).Count
    }
}

Describe 'Migration batch' {
    It 'applies manifest overrides and isolates project reports without target writes in dry-run' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects\?' -Body @{ value = @(
            @{ id = 'sp1'; name = 'Old' }, @{ id = 'sp2'; name = 'Tools' }
        ) }
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @(
            @{ id = 'tp1'; name = 'New' }, @{ id = 'tp2'; name = 'ToolsNew' }
        ) }
        Add-Route $Server -Pattern '^/src/Tools/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'Tools' }
        Add-Route $Server -Pattern '^/dst/ToolsNew/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'ToolsNew' }
        $manifest = @{
            source_profile = 'src'; target_profile = 'dst'; output_dir = $out
            default_options = @{ phases = @('process'); concurrency = 4 }
            projects = @(
                @{ source = 'Old'; target = 'New' },
                @{ source = 'Tools'; target = 'ToolsNew'; options = @{ phases = @('areas'); concurrency = 1 } }
            )
        }
        $file = Join-Path $env:AZDO_PWSH_HOME 'manifest.json'
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $manifest -Depth 10))
        $results = @(Invoke-AzDoMigrateBatch -Config $file -DryRun -WarningAction SilentlyContinue)
        Assert-Equal 2 $results.Count
        $old = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
        $tools = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Tools\report.json')))
        Assert-Equal 'done' @($old.phases | Where-Object name -eq process)[0].status
        Assert-Equal 'skipped' @($old.phases | Where-Object name -eq areas)[0].status
        Assert-Equal 'done' @($tools.phases | Where-Object name -eq areas)[0].status
        Assert-Equal 'skipped' @($tools.phases | Where-Object name -eq process)[0].status
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -in @('POST','PATCH','PUT','DELETE')).Count
    }

    It 'reports project failures while continuing unless fail-fast is requested' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects\?' -Body @{ value = @(
            @{ id = 'sp1'; name = 'Old' }, @{ id = 'sp2'; name = 'Tools' }
        ) }
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @(@{ id = 'tp2'; name = 'ToolsNew' }) }
        $manifest = @{
            source_profile = 'src'; target_profile = 'dst'; output_dir = $out
            default_options = @{ phases = @('process') }
            projects = @(@{ source = 'Old'; target = 'Missing' }, @{ source = 'Tools'; target = 'ToolsNew' })
        }
        $file = Join-Path $env:AZDO_PWSH_HOME 'batch-failures.json'
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $manifest -Depth 10))
        Assert-Throws { Invoke-AzDoMigrateBatch -Config $file -DryRun -WarningAction SilentlyContinue } -Like '*1 project failure*Old*Missing*'
        Assert-True (Test-Path -LiteralPath (Join-Path $out 'Tools\report.json'))
        $fastOut = "$out-fast"
        $manifest.output_dir = $fastOut
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $manifest -Depth 10))
        Assert-Throws { Invoke-AzDoMigrateBatch -Config $file -DryRun -FailFast -WarningAction SilentlyContinue } -Like '*Missing*'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fastOut 'Tools\report.json')))
    }

    It 'rejects unsafe manifest options and colliding output folders before requests' {
        $out = Initialize-MigrationFixture
        $file = Join-Path $env:AZDO_PWSH_HOME 'invalid-batch.json'
        $manifest = @{
            source_profile = 'src'; target_profile = 'dst'; output_dir = $out
            default_options = @{ create_target = 'false'; phases = @('process') }
            projects = @(@{ source = 'Old'; target = 'New' })
        }
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $manifest -Depth 10))
        Assert-Throws { Invoke-AzDoMigrateBatch -Config $file -Yes } -Like '*create_target*boolean*'
        $manifest.default_options.create_target = $false
        $manifest.projects = @(@{ source = 'Old Name'; target = 'One' }, @{ source = 'Old_Name'; target = 'Two' })
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $manifest -Depth 10))
        Assert-Throws { Invoke-AzDoMigrateBatch -Config $file -Yes } -Like '*duplicate output folder*'
        Assert-Equal 0 $Server.State.Requests.Count
    }
}

Describe 'Migration repositories' {
    It 'restores absent Git environment variables after the repository fixture' {
        $names = @('GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM','GIT_ALLOW_PROTOCOL','GIT_CONFIG_COUNT')
        $saved = @{}
        foreach ($name in $names) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
        }
        try {
            Initialize-MigrationMappedRepositoryFixture | Out-Null
            foreach ($name in $names) {
                Assert-True (-not (Test-Path -LiteralPath "Env:\$name")) "$name should remain absent"
            }
        } finally {
            foreach ($name in $names) {
                if ($null -eq $saved[$name]) { Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue }
                else { Set-Item -LiteralPath "Env:\$name" -Value $saved[$name] }
            }
        }
    }

    It 'copies every Git ref to an empty target using only isolated local repositories' {
        $out = Initialize-MigrationFixture
        $source = Join-Path $env:AZDO_PWSH_HOME 'source-repo'
        $target = Join-Path $env:AZDO_PWSH_HOME 'target.git'
        $config = Join-Path $env:AZDO_PWSH_HOME 'git-test-config'
        $names = @('GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM','GIT_ALLOW_PROTOCOL','GIT_CONFIG_COUNT','GIT_CONFIG_KEY_0','GIT_CONFIG_VALUE_0')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            $env:GIT_CONFIG_GLOBAL = $config
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:GIT_ALLOW_PROTOCOL = 'file'
            & git init -q $source
            if ($LASTEXITCODE) { throw 'git init source failed' }
            [IO.File]::WriteAllText((Join-Path $source 'README.md'), 'local fixture')
            & git -C $source add README.md
            & git -C $source -c user.name=Test -c user.email=test@example.com commit -q -m initial
            if ($LASTEXITCODE) { throw 'git commit fixture failed' }
            & git -C $source tag fixture-tag
            & git -C $source update-ref refs/notes/fixture HEAD
            & git init -q --bare $target
            if ($LASTEXITCODE) { throw 'git init target failed' }
            $sourceUrl = "$($Server.BaseUrl)/src/Old/_git/Web"
            $targetUrl = "$($Server.BaseUrl)/dst/New/_git/Web"
            & git config --file $config ("url.$(([uri]$target).AbsoluteUri).insteadOf") $targetUrl
            $env:GIT_CONFIG_COUNT = '1'
            $env:GIT_CONFIG_KEY_0 = "url.$(([uri]$source).AbsoluteUri).insteadOf"
            $env:GIT_CONFIG_VALUE_0 = $sourceUrl
            Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories\?' -Body @{ value = @(@{ id = 's-repo'; name = 'Web' }) }
            Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories\?' -Body @{ value = @(@{ id = 't-repo'; name = 'Web' }) }
            $count = $env:GIT_CONFIG_COUNT
            try { $result = Invoke-MigrationFixture @{ Phases = 'repos'; OutputDir = $out; Yes = $true } }
            catch {
                $report = Join-Path (Join-Path $out 'Old') 'report.md'
                if (Test-Path -LiteralPath $report) { throw ([IO.File]::ReadAllText($report)) }
                throw
            }
            $sourceRefs = @(& git -C $source for-each-ref '--format=%(refname) %(objectname)')
            $targetRefs = @(& git --git-dir $target for-each-ref '--format=%(refname) %(objectname)')
            Assert-Equal ($sourceRefs -join "`n") ($targetRefs -join "`n")
            Assert-Equal $count $env:GIT_CONFIG_COUNT
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $result.OutputDirectory -Filter 'mirror-*').Count
            $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
            Assert-Equal 't-repo' $state.id_maps.repos.'s-repo'
        } finally {
            Restore-MigrationGitEnvironment $saved
        }
    }
}

Describe 'Migration project wiki' {
    It 'copies the project wiki backing repository into an empty target wiki' {
        $out = Initialize-MigrationFixture
        $source = Join-Path $env:AZDO_PWSH_HOME 'wiki-source'
        $target = Join-Path $env:AZDO_PWSH_HOME 'wiki-target.git'
        $config = Join-Path $env:AZDO_PWSH_HOME 'wiki-git-config'
        $names = @('GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM','GIT_ALLOW_PROTOCOL','GIT_CONFIG_COUNT')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            $env:GIT_CONFIG_GLOBAL = $config
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:GIT_ALLOW_PROTOCOL = 'file'
            $env:GIT_CONFIG_COUNT = '0'
            & git init -q --initial-branch=wikiMaster $source
            [IO.File]::WriteAllText((Join-Path $source 'Home.md'), 'wiki fixture')
            & git -C $source add Home.md
            & git -C $source -c user.name=Test -c user.email=test@example.com commit -q -m initial
            if ($LASTEXITCODE) { throw 'git commit wiki fixture failed' }
            & git init -q --bare $target
            $sourceUrl = "$($Server.BaseUrl)/src/Old/_git/Old.wiki"
            $targetUrl = "$($Server.BaseUrl)/dst/New/_git/New.wiki"
            & git config --file $config ("url.$(([uri]$source).AbsoluteUri).insteadOf") $sourceUrl
            & git config --file $config ("url.$(([uri]$target).AbsoluteUri).insteadOf") $targetUrl
            Add-Route $Server -Pattern '^/src/Old/_apis/wiki/wikis\?' -Body @{ value = @(
                @{ id = 'source-wiki'; repositoryId = 'source-wiki-repo'; name = 'Old.wiki'; type = 'projectWiki' },
                @{ id = 'source-code-wiki'; repositoryId = 'code-repo'; name = 'Code'; type = 'codeWiki' }
            ) }
            Add-Route $Server -Pattern '^/dst/New/_apis/wiki/wikis\?' -Body @{ value = @(
                @{ id = 'target-wiki'; repositoryId = 'target-wiki-repo'; name = 'New.wiki'; type = 'projectWiki' }
            ) }
            Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories/source-wiki-repo\?' -Body @{ id = 'source-wiki-repo'; name = 'Old.wiki' }
            Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories/target-wiki-repo\?' -Body @{ id = 'target-wiki-repo'; name = 'New.wiki' }
            $result = Invoke-MigrationFixture @{ Phases = 'wikis'; OutputDir = $out; Yes = $true }
            $sourceRefs = @(& git -C $source for-each-ref '--format=%(refname) %(objectname)')
            $targetRefs = @(& git --git-dir $target for-each-ref '--format=%(refname) %(objectname)')
            Assert-Equal ($sourceRefs -join "`n") ($targetRefs -join "`n")
            $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
            Assert-Equal 'target-wiki' $state.id_maps.wikis.'source-wiki'
            Assert-Equal 0 @(Get-Requests $Server -Method POST -Pattern '/wikis\?').Count
        } finally {
            Restore-MigrationGitEnvironment $saved
        }
    }

    It 'creates a missing project wiki but never overwrites its nonempty repository' {
        $out = Initialize-MigrationFixture
        $seed = Join-Path $env:AZDO_PWSH_HOME 'wiki-seed'
        $target = Join-Path $env:AZDO_PWSH_HOME 'wiki-nonempty.git'
        $config = Join-Path $env:AZDO_PWSH_HOME 'wiki-nonempty-config'
        $names = @('GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM','GIT_ALLOW_PROTOCOL','GIT_CONFIG_COUNT')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            $env:GIT_CONFIG_GLOBAL = $config
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:GIT_ALLOW_PROTOCOL = 'file'
            $env:GIT_CONFIG_COUNT = '0'
            & git init -q $seed
            [IO.File]::WriteAllText((Join-Path $seed 'existing.md'), 'do not overwrite')
            & git -C $seed add existing.md
            & git -C $seed -c user.name=Test -c user.email=test@example.com commit -q -m existing
            & git init -q --bare $target
            & git -C $seed push -q $target HEAD:refs/heads/wikiMaster
            if ($LASTEXITCODE) { throw 'git seed target failed' }
            $before = @(& git --git-dir $target for-each-ref '--format=%(refname) %(objectname)') -join "`n"
            $targetUrl = "$($Server.BaseUrl)/dst/New/_git/New.wiki"
            & git config --file $config ("url.$(([uri]$target).AbsoluteUri).insteadOf") $targetUrl
            $sourceWiki = @{ id = 'source-wiki'; repositoryId = 'source-repo'; name = 'Old.wiki'; type = 'projectWiki' }
            $targetWiki = @{ id = 'target-wiki'; repositoryId = 'target-repo'; name = 'New.wiki'; type = 'projectWiki' }
            Add-Route $Server -Pattern '^/src/Old/_apis/wiki/wikis\?' -Body @{ value = @($sourceWiki) }
            Add-Route $Server -Pattern '^/dst/New/_apis/wiki/wikis\?' -Body @{ value = @($targetWiki) }
            Add-Route $Server -Pattern '^/dst/New/_apis/wiki/wikis\?' -Body @{ value = @() } -Times 1
            Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wiki/wikis\?' -Body $targetWiki
            Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories/source-repo\?' -Body @{ id = 'source-repo'; name = 'Old.wiki' }
            Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories/target-repo\?' -Body @{ id = 'target-repo'; name = 'New.wiki' }
            Assert-Throws { Invoke-MigrationFixture @{ Phases = 'wikis'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
            $after = @(& git --git-dir $target for-each-ref '--format=%(refname) %(objectname)') -join "`n"
            Assert-Equal $before $after
            $creates = @(Get-Requests $Server -Method POST -Pattern '/wikis\?')
            Assert-Equal 1 $creates.Count
            Assert-Equal 'projectWiki' (Get-RequestJson $creates[0]).type
            $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
            Assert-Equal 'target-wiki' $state.id_maps.wikis.'source-wiki'
            Assert-True (@($state.phases | Where-Object name -eq wikis)[0].error -like '*not empty*')
        } finally {
            Restore-MigrationGitEnvironment $saved
        }
    }
}

Describe 'Migration pull requests' {
    It 'recreates active pull requests and archives closed requests with commits' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories/s-repo/pullrequests\?' -Body @{ value = @(
            @{ pullRequestId = 42; status = 'active'; title = 'Improve login'; description = 'Details'
               sourceRefName = 'refs/heads/feature'; targetRefName = 'refs/heads/main'; isDraft = $true
               createdBy = @{ displayName = 'Alex' }; creationDate = '2024-01-02T03:04:05Z' },
            @{ pullRequestId = 43; status = 'completed'; title = 'Earlier change' }
        ) }
        Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories/s-repo/pullrequests/43/commits\?' -Body @{ value = @(@{ commitId = 'abc123'; comment = 'earlier' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories/t-repo/refs\?' -Body @{ value = @(
            @{ name = 'refs/heads/feature' }, @{ name = 'refs/heads/main' }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/git/repositories/t-repo/pullrequests\?' -Body @{ pullRequestId = 242 }
        $result = Invoke-MigrationFixture @{ Phases = 'prs'; OutputDir = $out; Resume = $true; Yes = $true }
        $writes = @(Get-Requests $Server -Method POST -Pattern '/pullrequests\?')
        Assert-Equal 1 $writes.Count
        $body = Get-RequestJson $writes[0]
        Assert-Equal 'Improve login' $body.title
        Assert-Equal 'refs/heads/feature' $body.sourceRefName
        Assert-Equal 'refs/heads/main' $body.targetRefName
        Assert-True $body.isDraft
        Assert-True ($body.description -like '*Details*Alex*2024-01-02*')
        $archive = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'prs-closed-archive.json')))
        Assert-Equal 43 $archive.pull_requests[0].pullRequest.pullRequestId
        Assert-Equal 'abc123' $archive.pull_requests[0].commitsList[0].commitId
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal '242' $state.id_maps.prs.'s-repo:42'
    }

    It 'refuses missing target branches and never replays an uncertain creation' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/git/repositories/s-repo/pullrequests\?' -Body @{ value = @(
            @{ pullRequestId = 42; status = 'active'; title = 'One'
               sourceRefName = 'refs/heads/feature'; targetRefName = 'refs/heads/main' }
        ) }
        Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories/t-repo/refs\?' -Body @{ value = @(@{ name = 'refs/heads/feature' }) }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'prs'; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*finished with errors*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST -Pattern '/pullrequests\?').Count
        $statePath = Join-Path $out 'Old\report.json'
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($statePath))
        Assert-True (@($state.phases | Where-Object name -eq prs)[0].error -like '*branch*does not exist*')
        Add-Route $Server -Pattern '^/dst/New/_apis/git/repositories/t-repo/refs\?' -Body @{ value = @(
            @{ name = 'refs/heads/feature' }, @{ name = 'refs/heads/main' }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/git/repositories/t-repo/pullrequests\?' -Status 500 -Body @{ message = 'unknown outcome' }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'prs'; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*finished with errors*'
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($statePath))
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties['prs:s-repo:42'])
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/git/repositories/t-repo/pullrequests\?' -Body @{ pullRequestId = 242 }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'prs'; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST -Pattern '/pullrequests\?').Count
    }
}

Describe 'Migration YAML pipelines' {
    It 'creates a YAML pipeline with mapped repository and variable groups' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/distributedtask/variablegroups\?' -Body @{ value = @(
            @{ id = 9; name = 'Settings'; type = 'Vsts'; variables = @{ color = @{ value = 'blue' } } }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/distributedtask/variablegroups\?' -Body @{ id = 109 }
        Add-Route $Server -Pattern '^/src/Old/_apis/pipelines\?' -Body @{ value = @(@{ id = 7; name = 'Build' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/pipelines/7\?' -Body @{
            id = 7; name = 'Build'; folder = '\Apps'; configuration = @{
                type = 'yaml'; path = '/azure-pipelines.yml'; repository = @{ id = 's-repo'; type = 'azureReposGit' }
            }
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions/7\?' -Body @{ id = 7; variableGroups = @(@{ id = 9 }) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/pipelines\?' -Body @{ id = 107 }
        Add-Route $Server -Pattern '^/dst/New/_apis/build/definitions/107\?' -Body @{ id = 107; revision = 2; variableGroups = @(@{ id = 777 }) }
        Add-Route $Server -Method PUT -Pattern '^/dst/New/_apis/build/definitions/107\?' -Body @{ id = 107 }
        $result = Invoke-MigrationFixture @{ Phases = 'variable_groups,pipelines_yaml'; OutputDir = $out; Resume = $true; Yes = $true }
        $create = Get-RequestJson @(Get-Requests $Server -Method POST -Pattern '/_apis/pipelines\?')[0]
        Assert-Equal 't-repo' $create.configuration.repository.id
        Assert-Equal '/azure-pipelines.yml' $create.configuration.path
        Assert-Equal '\Apps' $create.folder
        $update = Get-RequestJson @(Get-Requests $Server -Method PUT -Pattern '/build/definitions/107\?')[0]
        Assert-Equal 777 $update.variableGroups[0].id
        Assert-Equal 109 $update.variableGroups[1].id
        Assert-Equal 2 $update.revision
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal '107' $state.id_maps.pipelines.'7'
    }

    It 'does not recreate a pipeline after an uncertain variable-group update' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/distributedtask/variablegroups\?' -Body @{ value = @(
            @{ id = 9; name = 'Settings'; type = 'Vsts'; variables = @{} }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/distributedtask/variablegroups\?' -Body @{ id = 109 }
        Add-Route $Server -Pattern '^/src/Old/_apis/pipelines\?' -Body @{ value = @(@{ id = 7; name = 'Build' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/pipelines/7\?' -Body @{
            id = 7; name = 'Build'; configuration = @{ type = 'yaml'; path = '/pipeline.yml'; repository = @{ id = 's-repo'; type = 'azureReposGit' } }
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions/7\?' -Body @{ id = 7; variableGroups = @(@{ id = 9 }) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/pipelines\?' -Body @{ id = 107 }
        Add-Route $Server -Pattern '^/dst/New/_apis/build/definitions/107\?' -Body @{ id = 107; revision = 2; variableGroups = @() }
        Add-Route $Server -Method PUT -Pattern '^/dst/New/_apis/build/definitions/107\?' -Status 500 -Body @{ message = 'unknown outcome' }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'variable_groups,pipelines_yaml'; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*finished with errors*'
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
        Assert-Equal '107' $state.id_maps.pipelines.'7'
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties['pipelines_yaml:groups:7'])
        Add-Route $Server -Method PUT -Pattern '^/dst/New/_apis/build/definitions/107\?' -Body @{ id = 107 }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'pipelines_yaml'; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST -Pattern '/_apis/pipelines\?').Count
        Assert-Equal 1 @(Get-Requests $Server -Method PUT -Pattern '/build/definitions/107\?').Count
    }
}

Describe 'Migration classic pipelines' {
    It 'exports and recreates classic builds without secrets or source repository IDs' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions\?' -Body @{ value = @(
            @{ id = 7; name = 'Classic' }, @{ id = 8; name = 'YAML' }
        ) }
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions/7\?' -Body @{
            id = 7; revision = 3; name = 'Classic'; process = @{ type = 1 }
            repository = @{ id = 's-repo'; name = 'Web'; type = 'TfsGit'; url = 'http://source.invalid/repo' }
            variables = @{ Secret = @{ isSecret = $true; value = 'do-not-export' }; Color = @{ value = 'blue' } }
            queue = @{ id = 21; name = 'Source pool' }
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions/8\?' -Body @{ id = 8; name = 'YAML'; process = @{ type = 2; yamlFilename = '/pipeline.yml' } }
        Add-Route $Server -Pattern '^/src/Old/_apis/release/definitions\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/build/definitions\?' -Body @{ id = 107 }
        $result = Invoke-MigrationFixture @{ Phases = 'pipelines_classic'; OutputDir = $out; Resume = $true; Yes = $true }
        $writes = @(Get-Requests $Server -Method POST -Pattern '/build/definitions\?')
        Assert-Equal 1 $writes.Count
        $body = Get-RequestJson $writes[0]
        Assert-Equal 't-repo' $body.repository.id
        Assert-Equal "$($Server.BaseUrl)/dst/New/_git/Web" $body.repository.url
        Assert-Equal '' $body.variables.Secret.value
        Assert-Equal 'blue' $body.variables.Color.value
        Assert-True (-not $writes[0].Body.Contains('do-not-export'))
        $file = Join-Path (Join-Path $result.OutputDirectory 'pipelines-classic') 'build-7-Classic.json'
        Assert-True (-not ([IO.File]::ReadAllText($file)).Contains('do-not-export'))
        Assert-True (@($result.Phases | Where-Object name -eq pipelines_classic)[0].warnings -like '*pool*')
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'build:107' $state.id_maps.pipelines_classic.'build:7'
    }

    It 'blanks nested release secrets and authorization parameters in exports and writes' {
        $out = Initialize-MigrationMappedRepositoryFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/build/definitions\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/release/definitions\?' -Body @{ value = @(@{ id = 11; name = 'Release' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/release/definitions/11\?' -Body @{
            id = 11; revision = 2; name = 'Release'
            environments = @(@{ name = 'Production'; variables = @{ Key = @{ isSecret = $true; value = 'release-secret' } } })
            authorization = @{ scheme = 'servicePrincipal'; parameters = @{ servicePrincipalKey = 'authorization-secret'; tenant = 'tenant-secret' } }
        }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/release/definitions\?' -Body @{ id = 111 }
        $result = Invoke-MigrationFixture @{ Phases = 'pipelines_classic'; OutputDir = $out; Resume = $true; Yes = $true }
        $write = @(Get-Requests $Server -Method POST -Pattern '/release/definitions\?')[0]
        Assert-True (-not $write.Body.Contains('release-secret'))
        Assert-True (-not $write.Body.Contains('authorization-secret'))
        Assert-True (-not $write.Body.Contains('tenant-secret'))
        $file = Join-Path (Join-Path $result.OutputDirectory 'pipelines-classic') 'release-11-Release.json'
        $export = [IO.File]::ReadAllText($file)
        Assert-True (-not $export.Contains('release-secret'))
        Assert-True (-not $export.Contains('authorization-secret'))
        Assert-True (-not $export.Contains('tenant-secret'))
    }
}

Describe 'Migration work items' {
    It 'uploads large attachments in bounded chunks and removes the local download' {
        $out = Initialize-MigrationFixture
        $sourceId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $targetId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        $sourceUrl = "$($Server.BaseUrl)/src/_apis/wit/attachments/$sourceId`?fileName=large.bin"
        $targetUrl = "$($Server.BaseUrl)/dst/_apis/wit/attachments/$targetId`?fileName=large.bin"
        $bytes = New-Object byte[] (4MB + 3)
        $bytes[0] = 11; $bytes[4MB - 1] = 22; $bytes[4MB] = 33; $bytes[4MB + 2] = 44
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{
            id = 1; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'One' }
            relations = @(@{ rel = 'AttachedFile'; url = $sourceUrl; attributes = @{ name = 'large.bin' } })
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Pattern "^/src/_apis/wit/attachments/$sourceId\?" -Bytes $bytes -ContentType 'application/octet-stream'
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/attachments\?' -Body @{ id = $targetId; url = $targetUrl }
        Add-Route $Server -Method PUT -Pattern "^/dst/New/_apis/wit/attachments/$targetId\?" -Body @{ id = $targetId; url = $targetUrl }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101; rev = 1; fields = @{}; relations = @() }
        Add-Route $Server -Method PATCH -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101 }
        $result = Invoke-MigrationFixture @{ Phases = 'work_items,wi_attachments'; OutputDir = $out; Yes = $true }
        $start = @(Get-Requests $Server -Method POST -Pattern '/attachments\?')
        Assert-Equal 1 $start.Count
        Assert-True ($start[0].PathAndQuery -match 'uploadType=chunked')
        $chunks = @(Get-Requests $Server -Method PUT -Pattern '/attachments/')
        Assert-Equal 2 $chunks.Count
        Assert-Equal 'bytes 0-4194303/4194307' $chunks[0].Headers['Content-Range']
        Assert-Equal 'bytes 4194304-4194306/4194307' $chunks[1].Headers['Content-Range']
        Assert-Equal 11 $chunks[0].BodyBytes[0]
        Assert-Equal 22 $chunks[0].BodyBytes[4MB - 1]
        Assert-Equal '33,0,44' ($chunks[1].BodyBytes -join ',')
        Assert-Equal 0 @(Get-ChildItem -LiteralPath $result.OutputDirectory -Filter 'attachment-*.tmp').Count
    }

    It 'does not replay an uncertain chunk upload or leave the local download behind' {
        $out = Initialize-MigrationFixture
        $sourceId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $targetId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        $sourceUrl = "$($Server.BaseUrl)/src/_apis/wit/attachments/$sourceId`?fileName=large.bin"
        $targetUrl = "$($Server.BaseUrl)/dst/_apis/wit/attachments/$targetId`?fileName=large.bin"
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{
            id = 1; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'One' }
            relations = @(@{ rel = 'AttachedFile'; url = $sourceUrl; attributes = @{ name = 'large.bin' } })
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Pattern "^/src/_apis/wit/attachments/$sourceId\?" -Bytes (New-Object byte[] (4MB + 1)) -ContentType 'application/octet-stream'
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/attachments\?' -Body @{ id = $targetId; url = $targetUrl }
        Add-Route $Server -Method PUT -Pattern "^/dst/New/_apis/wit/attachments/$targetId\?" -Status 500 -Body @{ message = 'unknown upload outcome' }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'work_items,wi_attachments'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
        $directory = Join-Path $out 'Old'
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $directory 'report.json')))
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties["wi_attachments:upload:$sourceId"])
        Assert-Equal 0 @(Get-ChildItem -LiteralPath $directory -Filter 'attachment-*.tmp').Count
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'wi_attachments'; OutputDir = $out; Yes = $true; Resume = $true } } -Like '*finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST -Pattern '/attachments\?').Count
        Assert-Equal 1 @(Get-Requests $Server -Method PUT -Pattern '/attachments/').Count
        Assert-Equal 0 @(Get-Requests $Server -Method PATCH -Pattern '/workitems/').Count
    }

    It 'does not copy comments after a selected attachment migration fails' {
        $out = Initialize-MigrationFixture
        $attachment = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $url = "$($Server.BaseUrl)/src/_apis/wit/attachments/$attachment`?fileName=photo.png"
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{
            id = 1; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'One' }
            relations = @(@{ rel = 'AttachedFile'; url = $url; attributes = @{ name = 'photo.png' } })
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Pattern "^/src/_apis/wit/attachments/$attachment\?" -Bytes ([byte[]]@(1, 2)) -ContentType 'application/octet-stream'
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/attachments\?' -Status 500 -Body @{ message = 'upload failed' }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/1/comments\?' -Body @{ comments = @(@{ id = 11; text = "See $url" }) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 201 }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'work_items,wi_attachments,wi_comments'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST -Pattern '/comments\?').Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
        Assert-True (@($state.phases | Where-Object name -eq wi_comments)[0].error -like '*wi_attachments*')
        $requests = $Server.State.Requests.Count
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'wi_comments'; OutputDir = $out; Yes = $true; Resume = $true } } -Like '*wi_attachments*'
        Assert-Equal $requests $Server.State.Requests.Count
    }

    It 'uploads attachments once, links them, and rewrites inline references and comments' {
        $out = Initialize-MigrationFixture
        $sourceId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $targetId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        $src = "$($Server.BaseUrl)/src"
        $dst = "$($Server.BaseUrl)/dst"
        $sourceUrl = "$src/_apis/wit/attachments/$sourceId`?fileName=photo.png"
        $targetUrl = "$dst/_apis/wit/attachments/$targetId`?fileName=photo.png"
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{ id = 1; fields = @{
            'System.WorkItemType' = 'Task'; 'System.Title' = 'One'; 'System.Description' = "<img src=`"$sourceUrl`">"
        }; relations = @(@{ rel = 'AttachedFile'; url = $sourceUrl; attributes = @{ name = 'photo.png'; comment = 'screen' } }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Pattern "^/src/_apis/wit/attachments/$sourceId\?" -Bytes ([byte[]]@(0, 1, 128, 255)) -ContentType 'application/octet-stream'
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/attachments\?' -Body @{ id = $targetId; url = $targetUrl }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101; rev = 9; relations = @(); fields = @{
            'System.Description' = "<img src=`"$sourceUrl`">"
        } }
        Add-Route $Server -Method PATCH -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101 }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/1/comments\?' -Body @{ comments = @(
            @{ id = 11; text = "See $sourceUrl"; createdBy = @{ displayName = 'Alex' }; createdDate = '2024-01-01T10:00:00Z' }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 201 }
        $result = Invoke-MigrationFixture @{ Phases = 'work_items,wi_attachments,wi_comments'; OutputDir = $out; Yes = $true }
        $uploads = @(Get-Requests $Server -Method POST -Pattern '^/dst/New/_apis/wit/attachments\?')
        Assert-Equal 1 $uploads.Count
        Assert-Equal '0,1,128,255' ($uploads[0].BodyBytes -join ',')
        Assert-True ($uploads[0].PathAndQuery -match 'fileName=photo.png')
        $patches = @(Get-Requests $Server -Method PATCH -Pattern '^/dst/New/_apis/wit/workitems/101\?')
        Assert-Equal 2 $patches.Count
        $link = Get-RequestJson $patches[0]
        $relation = $link | Where-Object path -eq '/relations/-'
        Assert-Equal 'AttachedFile' $relation.value.rel
        Assert-Equal $targetUrl $relation.value.url
        Assert-Equal 'screen' $relation.value.attributes.comment
        $rewrite = Get-RequestJson $patches[1]
        Assert-Equal 9 ($rewrite | Where-Object path -eq '/rev').value
        Assert-Equal "<img src=`"$targetUrl`">" ($rewrite | Where-Object path -eq '/fields/System.Description').value
        $comment = Get-RequestJson @(Get-Requests $Server -Method POST -Pattern '/comments\?')[0]
        Assert-True ($comment.text.Contains($targetUrl))
        Assert-True (-not $comment.text.Contains($sourceUrl))
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal $targetUrl $state.id_maps.work_item_attachments.$sourceId
    }

    It 'never replays an uncertain comment write when resuming after a partial failure' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{ id = 1; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'One' } }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/1/comments\?' -Body @{ comments = @(
            @{ id = 11; text = 'First'; createdDate = '2024-01-01T10:00:00Z' },
            @{ id = 12; text = 'Second'; createdDate = '2024-01-02T10:00:00Z' }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Status 500 -Body @{ message = 'outcome unknown' }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 201 } -Times 1
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'work_items,wi_comments'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 202 }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'wi_comments'; OutputDir = $out; Yes = $true; Resume = $true } } -Like '*finished with errors*'
        Assert-Equal 2 @(Get-Requests $Server -Method POST -Pattern '/comments\?').Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
        Assert-Equal '201' $state.id_maps.work_item_comments.'1:11'
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties['wi_comments:1:12'])
        Assert-True (@($state.phases | Where-Object name -eq wi_comments)[0].error -like '*outcome*unknown*')
    }

    It 'reposts paged non-deleted comments in order with their original authors' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{ id = 1; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'One' } }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1/updates\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/1/comments\?' -Body @{
            comments = @(@{ id = 11; text = 'First'; createdBy = @{ displayName = 'Alex' }; createdDate = '2024-01-01T10:00:00Z' })
            continuationToken = 'page-2'
        }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/1/comments\?.*continuationToken=page-2' -Body @{ comments = @(
            @{ id = 12; text = 'Second'; createdBy = @{ displayName = 'Bo'; uniqueName = 'bo@example.test' }; createdDate = '2024-01-02T10:00:00Z' },
            @{ id = 13; text = 'Deleted'; isDeleted = $true; createdDate = '2024-01-03T10:00:00Z' }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 202 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workItems/101/comments\?' -Body @{ id = 201 } -Times 1
        $result = Invoke-MigrationFixture @{ Phases = 'work_items,wi_comments'; OutputDir = $out; Yes = $true }
        $writes = @(Get-Requests $Server -Method POST -Pattern '/comments\?')
        Assert-Equal 2 $writes.Count
        Assert-True ((Get-RequestJson $writes[0]).text -like '*Originally by Alex*2024-01-01*First')
        Assert-True ((Get-RequestJson $writes[1]).text -like '*Originally by Bo <bo@example.test>*2024-01-02*Second')
        Assert-Equal 2 @(Get-Requests $Server -Method GET -Pattern '/comments\?').Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal '201' $state.id_maps.work_item_comments.'1:11'
        Assert-Equal '202' $state.id_maps.work_item_comments.'1:12'
        Assert-Equal 2 @($result.Phases | Where-Object name -eq wi_comments)[0].items_done
    }

    It 'does not duplicate a target link returned without its optional project segment' {
        $out = Initialize-MigrationFixture
        $src = "$($Server.BaseUrl)/src"
        $dst = "$($Server.BaseUrl)/dst"
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 1 }, @{ id = 2 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{ id = 1; fields = @{
            'System.WorkItemType' = 'Task'; 'System.Title' = 'One'
        }; relations = @(@{ rel = 'System.LinkTypes.Related'; url = "$src/_apis/wit/workItems/2" }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/2\?' -Body @{ id = 2; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'Two' }; relations = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/\d+/updates\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 102 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 } -Times 1
        Invoke-MigrationFixture @{ Phases = 'work_items'; OutputDir = $out; Yes = $true } | Out-Null
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101; relations = @(
            @{ rel = 'System.LinkTypes.Related'; url = "$dst/_apis/wit/workItems/102" }
        ) }
        $result = Invoke-MigrationFixture @{ Phases = 'wi_links'; OutputDir = $out; Yes = $true; Resume = $true }
        Assert-Equal 'done' @($result.Phases | Where-Object name -eq wi_links)[0].status
        Assert-Equal 0 @(Get-Requests $Server -Method PATCH).Count
    }

    It 'maps internal links once and warns rather than linking external organizations' {
        $out = Initialize-MigrationFixture
        $src = "$($Server.BaseUrl)/src"
        $dst = "$($Server.BaseUrl)/dst"
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ queryType = 'flat'; workItems = @(@{ id = 1 }, @{ id = 2 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/1\?' -Body @{ id = 1; fields = @{
            'System.WorkItemType' = 'Task'; 'System.Title' = 'One'
        }; relations = @(
            @{ rel = 'System.LinkTypes.Related'; url = "$src/_apis/wit/workItems/2"; attributes = @{ comment = 'dependency' } },
            @{ rel = 'System.LinkTypes.Related'; url = "$src/_apis/wit/workItems/2"; attributes = @{ comment = 'dependency' } },
            @{ rel = 'System.LinkTypes.Related'; url = "$($Server.BaseUrl)/different-org/_apis/wit/workItems/2" },
            @{ rel = 'System.LinkTypes.Related'; url = "$src/_apis/wit/workItems/99" }
        ) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/2\?' -Body @{ id = 2; fields = @{ 'System.WorkItemType' = 'Task'; 'System.Title' = 'Two' }; relations = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/\d+/updates\?' -Body @{ value = @() }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 102 }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$Task\?' -Body @{ id = 101 } -Times 1
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101; relations = @(@{ rel = 'Other'; url = "$dst/_apis/wit/workItems/999" }) }
        Add-Route $Server -Method PATCH -Pattern '^/dst/New/_apis/wit/workitems/101\?' -Body @{ id = 101 }
        $result = Invoke-MigrationFixture @{ Phases = 'work_items,wi_links'; OutputDir = $out; Yes = $true }
        $writes = @(Get-Requests $Server -Method PATCH -Pattern '^/dst/New/_apis/wit/workitems/')
        Assert-Equal 1 $writes.Count
        $ops = Get-RequestJson $writes[0]
        Assert-Equal 1 @($ops).Count
        Assert-Equal "$dst/New/_apis/wit/workItems/102" $ops[0].value.url
        Assert-Equal 'dependency' $ops[0].value.attributes.comment
        $phase = @($result.Phases | Where-Object name -eq wi_links)[0]
        Assert-Equal 2 @($phase.warnings | Where-Object { $_ -like '*skipped*' }).Count
        Assert-Equal 2 $phase.items_done
    }

    It 'creates latest work item revisions with mapped paths and escaped history annotations' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'Old'; children = @(@{ name = 'Web' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'New'; children = @(@{ name = 'Web' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'Old'; children = @(@{ name = 'S1'; identifier = 's1' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'New'; identifier = 'root'; children = @(@{ name = 'S1'; identifier = 't1' }) }
        Add-Route $Server -Method POST -Pattern '^/src/Old/_apis/wit/wiql\?' -Body @{ queryType = 'flat'; workItems = @(@{ id = 42 }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workitems/42\?' -Body @{ id = 42; rev = 2; fields = @{
            'System.WorkItemType' = 'User Story'; 'System.Title' = 'Login'; 'System.State' = 'Active'
            'System.AreaPath' = 'Old\Web'; 'System.IterationPath' = 'Old\S1'; 'System.Description' = '<p>Original</p>'
            'System.AssignedTo' = @{ displayName = 'Pat User'; uniqueName = 'pat@example.test' }
            'Custom.Risk' = 'high'; 'System.Id' = 42
        } }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/workItems/42/updates\?' -Body @{ value = @(
            @{ rev = 2; revisedBy = @{ displayName = 'A <B>' }; revisedDate = '2024-01-02T03:04:05Z'; fields = @{ 'System.State' = @{ newValue = 'Active' } } }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/New/_apis/wit/workitems/\$User Story\?' -Body @{ id = 142 }
        $result = Invoke-MigrationFixture @{ Phases = 'areas,iterations,work_items'; OutputDir = $out; Yes = $true }
        $write = @(Get-Requests $Server -Method POST -Pattern '^/dst/.*workitems/')[0]
        Assert-True ($write.PathAndQuery -match 'bypassRules=true')
        Assert-True ($write.PathAndQuery -match 'suppressNotifications=true')
        Assert-Equal 'application/json-patch+json' ($write.Headers['Content-Type'].Split(';')[0])
        $ops = Get-RequestJson $write
        Assert-Equal 'New\Web' ($ops | Where-Object path -eq '/fields/System.AreaPath').value
        Assert-Equal 'New\S1' ($ops | Where-Object path -eq '/fields/System.IterationPath').value
        Assert-Equal 'Pat User <pat@example.test>' ($ops | Where-Object path -eq '/fields/System.AssignedTo').value
        Assert-Equal 'high' ($ops | Where-Object path -eq '/fields/Custom.Risk').value
        Assert-Equal 0 @($ops | Where-Object path -eq '/fields/System.Id').Count
        $description = ($ops | Where-Object path -eq '/fields/System.Description').value
        Assert-True ($description.Contains('<p>Original</p>'))
        Assert-True ($description.Contains('A &lt;B&gt;'))
        Assert-True ($description.Contains('System.State'))
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal '142' $state.id_maps.work_items.'42'
        Assert-Equal 1 @($result.Phases | Where-Object name -eq work_items)[0].items_done
    }
}

Describe 'Migration dashboards' {
    It 'exports every source team dashboard with widget settings and distinct team-scoped files' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(@{ id = 't1'; name = 'Web' }, @{ id = 't2'; name = 'API' }) }
        foreach ($team in 't1','t2') {
            $base = "^/src/Old/$team/_apis/dashboard/dashboards"
            Add-Route $Server -Pattern ($base + '\?') -Body @{ value = @(@{ id = 'd1'; name = 'Overview' }) }
            Add-Route $Server -Pattern ($base + '/d1\?') -Body @{ id = 'd1'; name = "$team overview"; refreshInterval = 5 }
            Add-Route $Server -Pattern ($base + '/d1/widgets\?') -Body @{ value = @(@{ id = 'w1'; name = 'Query'; settings = '{"queryId":"q1"}' }) }
        }
        $result = Invoke-MigrationFixture @{ Phases = 'dashboards'; OutputDir = $out; DryRun = $true }
        foreach ($team in 't1','t2') {
            $file = Join-Path $result.OutputDirectory "dashboards\dashboard-$team-d1.json"
            $export = ConvertFrom-Json ([IO.File]::ReadAllText($file))
            Assert-True $export.exportOnly
            Assert-Equal $team $export.team.id
            Assert-Equal "$team overview" $export.dashboard.name
            Assert-Equal '{"queryId":"q1"}' $export.widgets[0].settings
        }
        Assert-Equal 2 @($result.Phases | Where-Object name -eq dashboards)[0].items_done
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }
}

Describe 'Migration test plans' {
    It 'exports paged plans with nested suites and their test cases without target writes' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/plans\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/plans\?(?!.*continuationToken)' -Headers @{ 'x-ms-continuationtoken' = 'page-2' } -Body @{ value = @(@{ id = 7; name = 'Regression' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/plans/7\?' -Body @{ id = 7; name = 'Regression'; areaPath = 'Old' }
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/Plans/7/suites\?' -Body @{ value = @(@{ id = 10; children = @(@{ id = 11; name = 'Smoke' }) }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/Plans/7/Suites/10/TestCase\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/testplan/Plans/7/Suites/11/TestCase\?' -Body @{ value = @(@{ workItem = @{ id = 321; name = 'Can sign in' } }) }
        $result = Invoke-MigrationFixture @{ Phases = 'test_plans'; OutputDir = $out; DryRun = $true }
        $export = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'test-plans\plan-7.json')))
        Assert-True $export.exportOnly
        Assert-Equal 'Smoke' $export.suites[0].children[0].name
        Assert-Equal 321 @($export.testCasesBySuite | Where-Object suiteId -eq 11)[0].testCases[0].workItem.id
        Assert-Equal 2 @(Get-Requests $Server -Pattern '/testplan/plans\?').Count
        Assert-Equal 2 @(Get-Requests $Server -Pattern '/TestCase\?').Count
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
        Assert-Equal 1 @($result.Phases | Where-Object name -eq test_plans)[0].items_done
    }
}

Describe 'Migration variable groups' {
    It 'retains secret warnings for completed items when a failed phase is resumed' {
        $out = Initialize-MigrationFixture
        $first = @{ id = 1; name = 'Shared'; type = 'Vsts'; variables = @{ password = @{ isSecret = $true; value = 'secret' } } }
        Add-Route $Server -Pattern '^/src/Old/_apis/distributedtask/variablegroups\?' -Body @{ value = @(
            $first, @{ id = 2; name = 'Vault'; type = 'AzureKeyVault'; variables = @{} }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/distributedtask/variablegroups\?' -Body @{ id = 50 }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'variable_groups'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST).Count
        Add-Route $Server -Pattern '^/src/Old/_apis/distributedtask/variablegroups\?' -Body @{ value = @(
            $first, @{ id = 2; name = 'Vault'; type = 'Vsts'; variables = @{} }
        ) }
        $result = Invoke-MigrationFixture @{ Phases = 'variable_groups'; OutputDir = $out; Yes = $true; Resume = $true }
        Assert-Equal 2 @(Get-Requests $Server -Method POST).Count
        $phase = @($result.Phases | Where-Object name -eq variable_groups)[0]
        Assert-Equal 1 @($phase.warnings | Where-Object { $_ -like '*secret*password*' }).Count
        Assert-True ([IO.File]::ReadAllText($result.ReportPath).Contains("Blanked secret 'password'"))
    }

    It 'blanks secrets in exports and writes while binding groups to the target project and resuming safely' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/distributedtask/variablegroups\?' -Body @{ value = @(
            @{ id = 7; name = 'Shared'; type = 'Vsts'; description = 'Build settings'
                variables = @{ region = @{ value = 'west'; isReadOnly = $true }; password = @{ isSecret = $true; value = 'NeverCopyThis' } }
                variableGroupProjectReferences = @(@{ projectReference = @{ id = 'sp1'; name = 'Old' } }) }
        ) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/distributedtask/variablegroups\?' -Body @{ id = 70 }
        $result = Invoke-MigrationFixture @{ Phases = 'variable_groups'; OutputDir = $out; Yes = $true }
        $write = @(Get-Requests $Server -Method POST)[0]
        Assert-True (-not $write.Body.Contains('NeverCopyThis'))
        $body = Get-RequestJson $write
        Assert-Equal '' $body.variables.password.value
        Assert-True $body.variables.password.isSecret
        Assert-Equal 'west' $body.variables.region.value
        Assert-True $body.variables.region.isReadOnly
        Assert-Equal 'tp1' $body.variableGroupProjectReferences[0].projectReference.id
        $file = [IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'variable-groups\7.json'))
        Assert-True (-not $file.Contains('NeverCopyThis'))
        Assert-Equal '' (ConvertFrom-Json $file).variables.password.value
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal '70' $state.id_maps.variable_groups.'7'
        Assert-True (@($result.Phases | Where-Object name -eq variable_groups)[0].warnings[0] -like '*secret*password*')
        Invoke-MigrationFixture @{ Phases = 'variable_groups'; OutputDir = $out; Yes = $true; Resume = $true } | Out-Null
        Assert-Equal 1 @(Get-Requests $Server -Method POST).Count
    }
}

Describe 'Migration service connections' {
    It 'exports connection metadata without authorization parameters and never creates target connections' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/serviceendpoint/endpoints\?' -Body @{ value = @(
            @{ id = 'endpoint-1'; name = 'Production'; type = 'generic'; url = 'https://example.com'
                authorization = @{ scheme = 'UsernamePassword'; parameters = @{ username = 'user'; password = 'NeverExportThis' } } }
        ) }
        $result = Invoke-MigrationFixture @{ Phases = 'service_connections'; OutputDir = $out; DryRun = $true }
        $export = [IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'service-connections\endpoint-1.json'))
        Assert-True (-not $export.Contains('NeverExportThis'))
        $connection = ConvertFrom-Json $export
        Assert-Equal 'UsernamePassword' $connection.authorization.scheme
        Assert-True (-not $connection.authorization.parameters)
        Assert-Equal 'Production' $connection.name
        $phase = @($result.Phases | Where-Object name -eq service_connections)[0]
        Assert-Equal 1 $phase.items_done
        Assert-True ($phase.fidelity -like 'export-only*')
        Assert-True ($phase.warnings[0] -like '*manual*')
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }
}

Describe 'Migration team configuration' {
    It 'does not configure partially mapped teams after team creation fails' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(
            @{ id = 's-web'; name = 'Web' }, @{ id = 's-api'; name = 'API' }
        ) }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @(@{ id = 't-web'; name = 'Web' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects/New/teams\?' -Status 403 -Body @{ message = 'Cannot create team' }
        Add-Route $Server -Pattern '^/(src/Old|dst/New)/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'Root' }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/boards\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/dst/New/t-web/_apis/work/boards\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/teamfieldvalues\?' -Body @{ defaultValue = 'Old'; values = @() }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/iterations\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings\?' -Body @{ workingDays = @('monday') }
        Add-Route $Server -Pattern '^/dst/New/t-web/_apis/work/teamsettings/iterations\?' -Body @{ value = @() }
        Add-Route $Server -Method PATCH -Pattern '^/dst/New/t-web/_apis/work/teamsettings' -Body @{}
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'teams_create,teams_configure'; OutputDir = $out; Yes = $true } } -Like '*finished with errors*'
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $out 'Old\report.json')))
        Assert-Equal 'failed' @($state.phases | Where-Object name -eq teams_create)[0].status
        $configuration = @($state.phases | Where-Object name -eq teams_configure)[0]
        Assert-Equal 'failed' $configuration.status
        Assert-True ($configuration.error -like '*requires teams_create*')
        Assert-Equal 0 @(Get-Requests $Server -Pattern '/teamsettings').Count
    }

    It 'dry-runs new team settings and board details while warning about unmapped iterations' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(@{ id = 's-web'; name = 'Web' }) }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'Old' }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'New'; identifier = 'root-guid' }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/teamfieldvalues\?' -Body @{ defaultValue = 'Old'; values = @(@{ value = 'Old'; includeChildren = $true }) }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/iterations\?' -Body @{ value = @(@{ path = 'Old\Missing' }) }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings\?' -Body @{ defaultIterationMacro = '@CurrentIteration' }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/boards\?' -Body @{ value = @(@{ id = 's-board'; name = 'Stories' }) }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/boards/s-board/(columns|rows)\?' -Body @{ value = @(@{ name = 'Lane' }) }
        $result = Invoke-MigrationFixture @{ Phases = 'teams_create,teams_configure'; OutputDir = $out; DryRun = $true }
        Assert-Equal 2 @(Get-Requests $Server -Pattern '/s-board/(columns|rows)').Count
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
        Assert-Equal 0 @(Get-Requests $Server -Pattern '^/dst/.*/boards').Count
        Assert-Equal 1 @(@($result.Phases | Where-Object name -eq teams_configure)[0].warnings | Where-Object { $_ -like '*Unmapped iteration*' }).Count
    }

    It 'rejects missing prerequisites before requests rather than silently configuring no teams' {
        $out = Initialize-MigrationFixture
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'teams_configure'; OutputDir = $out; Yes = $true } } -Like '*requires teams_create*'
        Assert-Equal 0 @(Get-Requests $Server).Count
    }

    It 'remaps team areas iterations and board IDs while retaining default-iteration macros' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(@{ id = 's-web'; name = 'Web' }) }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @(@{ id = 't-web'; name = 'Web' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'Old'; identifier = 's-root'; children = @(@{ name = 'S1'; identifier = 's-sprint' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'New'; identifier = 't-root'; children = @(@{ name = 'S1'; identifier = 't-sprint' }) }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/teamfieldvalues\?' -Body @{
            defaultValue = 'Old\Web'; values = @(@{ value = 'Old\Web'; includeChildren = $true })
        }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings/iterations\?' -Body @{ value = @(@{ id = 's-sprint'; path = 'Old\S1' }) }
        Add-Route $Server -Pattern '^/dst/New/t-web/_apis/work/teamsettings/iterations\?' -Body @{ value = @() }
        Add-Route $Server -Pattern '^/src/Old/s-web/_apis/work/teamsettings\?' -Body @{
            workingDays = @('monday','friday'); defaultIterationMacro = '@CurrentIteration'; backlogIteration = @{ id = 's-root'; name = 'Old' }
        }
        foreach ($side in 'src','dst') {
            $project = 'Old'; $team = 's-web'; $board = 's-board'; $column = 's-column'
            if ($side -eq 'dst') { $project = 'New'; $team = 't-web'; $board = 't-board'; $column = 't-column' }
            $base = "^/$side/$project/$team/_apis/work/boards"
            Add-Route $Server -Pattern ($base + '\?') -Body @{ value = @(@{ id = $board; name = 'Stories' }) }
            Add-Route $Server -Pattern ($base + "/$board/columns\?") -Body @{ value = @(@{ id = $column; name = 'Active'; stateMappings = @{ Task = 'Active' } }) }
            Add-Route $Server -Pattern ($base + "/$board/rows\?") -Body @{ value = @() }
        }
        Add-Route $Server -Method PATCH -Pattern '^/dst/New/t-web/_apis/work/teamsettings' -Body @{}
        Add-Route $Server -Method POST -Pattern '^/dst/New/t-web/_apis/work/teamsettings/iterations\?' -Body @{ id = 't-sprint' }
        Add-Route $Server -Method PUT -Pattern '^/dst/New/t-web/_apis/work/boards/t-board/' -Body @{}
        $result = Invoke-MigrationFixture @{ Phases = 'teams_create,teams_configure'; OutputDir = $out; Yes = $true }
        Assert-Equal 'done' @($result.Phases | Where-Object name -eq teams_configure)[0].status
        $areas = Get-RequestJson (Get-Requests $Server -Method PATCH -Pattern '/teamfieldvalues')[0]
        Assert-Equal 'New\Web' $areas.defaultValue
        Assert-True $areas.values[0].includeChildren
        $settings = Get-RequestJson (Get-Requests $Server -Method PATCH -Pattern '/teamsettings\?')[0]
        Assert-Equal 't-root' $settings.backlogIteration
        Assert-Equal '@CurrentIteration' $settings.defaultIterationMacro
        Assert-Equal 't-sprint' (Get-RequestJson (Get-Requests $Server -Method POST)[0]).id
        $columns = Get-RequestJson (Get-Requests $Server -Method PUT -Pattern '/columns')[0]
        Assert-Equal 't-column' $columns[0].id
        Assert-Equal 'Active' $columns[0].stateMappings.Task
    }
}

Describe 'Migration teams' {
    It 'reuses matching teams and creates only missing teams without migrating membership' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(
            @{ id = 's-web'; name = 'Web'; description = 'Web team' }, @{ id = 's-api'; name = 'API'; description = 'API team' }
        ) }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @(@{ id = 't-web'; name = 'WEB' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ id = 't-api'; name = 'API' }
        $result = Invoke-MigrationFixture @{ Phases = 'teams_create'; OutputDir = $out; Yes = $true }
        $requests = @(Get-Requests $Server -Method POST)
        Assert-Equal 1 $requests.Count
        Assert-Equal 'API team' (Get-RequestJson $requests[0]).description
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 't-web' $state.id_maps.teams.'s-web'
        Assert-Equal 't-api' $state.id_maps.teams.'s-api'
        Assert-Equal 0 @(Get-Requests $Server -Pattern '/members').Count
    }

    It 'records planned team mappings in dry runs without pretending they are real target IDs' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/_apis/projects/Old/teams\?' -Body @{ value = @(@{ id = 's-web'; name = 'Web' }) }
        Add-Route $Server -Pattern '^/dst/_apis/projects/New/teams\?' -Body @{ value = @() }
        $result = Invoke-MigrationFixture @{ Phases = 'teams_create'; OutputDir = $out; DryRun = $true }
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'planned:s-web' $state.id_maps.teams.'s-web'
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }
}

Describe 'Migration classification paths' {
    It 'reuses existing parents preserves literal Area names and maps iteration dates and identifiers' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'Old'; children = @(
            @{ name = 'Web'; children = @(@{ name = 'API' }) }, @{ name = 'Area' }
        ) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'New'; children = @(@{ name = 'Web' }) }
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'Old'; children = @(
            @{ name = 'S1'; attributes = @{ startDate = '2099-04-01T00:00:00Z'; finishDate = '2099-04-14T00:00:00Z' } }
        ) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/iterations\?' -Body @{ name = 'New'; identifier = 'root-guid' }
        Add-Route $Server -Method POST -Pattern '/classificationnodes/areas/Web\?' -Body @{ id = 15; name = 'API' }
        Add-Route $Server -Method POST -Pattern '/classificationnodes/areas\?' -Body @{ id = 16; name = 'Area' }
        Add-Route $Server -Method POST -Pattern '/classificationnodes/iterations\?' -Body @{ id = 17; name = 'S1'; identifier = 'sprint-guid' }
        $result = Invoke-MigrationFixture @{ Phases = 'areas,iterations'; OutputDir = $out; Yes = $true }
        $writes = @(Get-Requests $Server -Method POST)
        Assert-Equal 3 $writes.Count
        Assert-Equal 'API' (Get-RequestJson $writes[0]).name
        Assert-Equal 'Area' (Get-RequestJson $writes[1]).name
        Assert-True ($writes[2].Body.Contains('2099-04-01T00:00:00Z'))
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'New\Area' $state.id_maps.areas.'Old\Area'
        Assert-Equal 'New\Web\API' $state.id_maps.areas.'Old\Web\API'
        Assert-Equal 'sprint-guid' $state.id_maps.iteration_ids.'New\S1'
    }

    It 'enumerates a dry-run without target mutations and honors skipped phases' {
        $out = Initialize-MigrationFixture
        Add-Route $Server -Pattern '^/src/Old/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'Old'; children = @(@{ name = 'New area' }) }
        Add-Route $Server -Pattern '^/dst/New/_apis/wit/classificationnodes/areas\?' -Body @{ name = 'New' }
        $result = Invoke-MigrationFixture @{ Phases = 'areas,iterations'; SkipPhases = 'iterations'; DryRun = $true; OutputDir = $out }
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
        Assert-Equal 0 @(Get-Requests $Server -Pattern 'classificationnodes/iterations').Count
        Assert-Equal 'done' @($result.Phases | Where-Object name -eq areas)[0].status
    }
}

Describe 'Migration project creation' {
    It 'maps the compatible target process and waits for project creation before reporting success' {
        $out = Initialize-MigrationFixture -TargetMissing
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @(@{ id = 'tp1'; name = 'New' }) }
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @() } -Times 1
        Add-Route $Server -Pattern '^/src/_apis/projects/Old\?' -Body @{ capabilities = @{
            versioncontrol = @{ sourceControlType = 'Git' }; processTemplate = @{ templateName = 'Custom Agile'; templateTypeId = 'source-process' }
        } }
        Add-Route $Server -Pattern '^/dst/_apis/process/processes\?' -Body @{ value = @(@{ name = 'Custom Agile'; id = 'target-process' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects\?' -Body @{ id = 'op1'; status = 'queued' }
        Add-Route $Server -Pattern '^/dst/_apis/operations/op1\?' -Body @{ status = 'succeeded' }
        $result = Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Yes = $true }
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'target-process' $body.capabilities.processTemplate.templateTypeId
        Assert-Equal 'Git' $body.capabilities.versioncontrol.sourceControlType
        Assert-Equal 'Source' $body.description
        Assert-Equal 1 @(Get-Requests $Server -Pattern '/operations/op1').Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'tp1' $state.id_maps.projects.sp1
    }

    It 'journals an uncertain project create so resume cannot post a duplicate' {
        $out = Initialize-MigrationFixture -TargetMissing
        Add-Route $Server -Pattern '^/src/_apis/projects/Old\?' -Body @{ capabilities = @{
            versioncontrol = @{ sourceControlType = 'Git' }; processTemplate = @{ templateName = 'Agile'; templateTypeId = 'agile' }
        } }
        Add-Route $Server -Pattern '^/dst/_apis/process/processes\?' -Body @{ value = @(@{ name = 'Agile'; id = 'agile' }) }
        Add-Route $Server -Method POST -Pattern '^/dst/_apis/projects\?' -Status 500 -Body @{ message = 'outcome unknown' }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Yes = $true } } -Like '*Migration finished with errors*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'project'; CreateTarget = $true; OutputDir = $out; Resume = $true; Yes = $true } } -Like '*Migration finished with errors*'
        Assert-Equal 1 @(Get-Requests $Server -Method POST).Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path (Join-Path $out 'Old') 'report.json')))
        Assert-True ($null -ne $state.pending_creations.PSObject.Properties['project:sp1'])
        Assert-True (@($state.phases | Where-Object name -eq project)[0].error -like '*earlier write is unknown*')
    }
}

Describe 'Migration preflight and state' {
    It 'refuses resume if a project was replaced under the same name' {
        $out = Initialize-MigrationFixture
        Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out } | Out-Null
        Add-Route $Server -Pattern '^/dst/_apis/projects\?' -Body @{ value = @(@{ id = 'different-project'; name = 'New' }) }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out; Resume = $true } } -Like '*project identity changed*'
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }

    It 'rejects unknown phases missing resume state and source-target identity collisions without requests' {
        $out = Initialize-MigrationFixture
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'bogus'; DryRun = $true; OutputDir = $out } } -Like '*Unknown migration phase*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true } } -Like '*Resume*OutputDir*StateFile*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true; OutputDir = $out } } -Like '*state*not found*'
        Assert-Throws { Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile src -Source Old -Target OLD -Phases process -DryRun -OutputDir $out } -Like '*same project*'
        Assert-Equal 0 @(Get-Requests $Server).Count
    }

    It 'keeps profiles separate and reports the upstream process placeholder as an export not an import' {
        $out = Initialize-MigrationFixture
        $result = Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out }
        Assert-Equal 'src' (Get-AzDoContext).Profile
        $requests = @(Get-Requests $Server)
        foreach ($org in 'src','dst') {
            $request = @($requests | Where-Object { $_.Path.StartsWith("/$org/") })[0]
            Assert-Equal ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$org-pat"))) $request.Headers.Authorization
        }
        Assert-Equal 0 @($requests | Where-Object Method -ne GET).Count
        $state = ConvertFrom-Json ([IO.File]::ReadAllText($result.StatePath))
        Assert-Equal 'done' @($state.phases | Where-Object name -eq process)[0].status
        Assert-Equal 18 @($state.phases | Where-Object status -eq skipped).Count
        $export = [IO.File]::ReadAllText((Join-Path $result.OutputDirectory 'process-export.json'))
        Assert-True ($export.Contains('not imported'))
        Assert-True (-not [IO.File]::ReadAllText($result.StatePath).Contains('src-pat'))
        Assert-True ([IO.File]::ReadAllText($result.ReportPath).Contains('export placeholder'))
    }

    It 'binds resume to identity and mode while skipping completed exports' {
        $out = Initialize-MigrationFixture
        $first = Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out }
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out } } -Like '*already exists*Resume*'
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; OutputDir = $out; Yes = $true } } -Like '*dry-run*'
        Assert-Throws { Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile dst -Source Old -Target Other -Phases process -DryRun -Resume -OutputDir $out } -Like '*different migration*'
        Invoke-MigrationFixture @{ Phases = 'process'; Resume = $true; DryRun = $true; OutputDir = $out } | Out-Null
        Assert-True (Test-Path -LiteralPath $first.ReportPath)
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; OutputDir = (Join-Path $out 'real') } } -Like '*Confirmation required*'
    }

    It 'refuses a missing target before any phase unless project creation is selected' {
        $out = Initialize-MigrationFixture -TargetMissing
        Assert-Throws { Invoke-MigrationFixture @{ Phases = 'process'; DryRun = $true; OutputDir = $out } } -Like '*Target project*CreateTarget*'
        Assert-Equal 0 @(Get-Requests $Server | Where-Object Method -ne GET).Count
    }
}
