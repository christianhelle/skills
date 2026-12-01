Describe 'Classic releases' {
    It 'lists filtered release definitions across continuation pages' {
        Reset-Test
        Add-Route $Server -Pattern '/release/definitions\?.*continuationToken=p2' -Body @{ value = @(@{ id = 3 }) }
        Add-Route $Server -Pattern '/release/definitions\?' -Times 1 -Headers @{ 'x-ms-continuationtoken' = 'p2' } -Body @{ value = @(@{ id = 1 }, @{ id = 2 }) }
        Assert-Equal '1,2,3' ((Get-AzDoReleaseDefinition -Name web | ForEach-Object { $_.id }) -join ',')
        $query = (Get-Requests $Server)[0].PathAndQuery
        Assert-True ($query.Contains('searchText=web'))
        Assert-True ($query.Contains('api-version=7.1-preview'))
    }

    It 'lists releases to Top and requests only the missing remainder' {
        Reset-Test
        Add-Route $Server -Pattern '/release/releases\?.*continuationToken=40' -Body @{ value = @(@{ id = 40 }, @{ id = 39 }) }
        Add-Route $Server -Pattern '/release/releases\?' -Times 1 -Headers @{ 'x-ms-continuationtoken' = '40' } -Body @{ value = @(@{ id = 42 }, @{ id = 41 }) }
        Assert-Equal '42,41,40' ((Get-AzDoRelease -DefinitionId 5 -Top 3 | ForEach-Object { $_.id }) -join ',')
        $requests = @(Get-Requests $Server)
        Assert-True ($requests[0].PathAndQuery.Contains('definitionId=5'))
        Assert-True ($requests[1].PathAndQuery.Contains('$top=1'))
    }

    It 'shows the release with stage statuses' {
        Reset-Test
        Add-Route $Server -Pattern '/release/releases/87\?' -Body @{ id = 87; environments = @(@{ name = 'Dev'; status = 'succeeded' }, @{ name = 'Prod'; status = 'notStarted' }) }
        $release = Show-AzDoRelease -Id 87
        Assert-Equal 2 @($release.Stages).Count
        Assert-Equal 'Prod' $release.Stages[1].Name
        Assert-Equal 'notStarted' $release.Stages[1].Status
    }

    It 'pins the chosen build to a primary or explicit build artifact alias' {
        Reset-Test
        Add-Route $Server -Pattern '/release/definitions/5\?' -Body @{ artifacts = @(
            @{ alias = '_repo'; type = 'Git' },
            @{ alias = '_web'; type = 'Build'; isPrimary = $true },
            @{ alias = '_api'; type = 'Build' }
        ) }
        Add-Route $Server -Method POST -Pattern '/release/releases\?' -Body @{ id = 88 }
        Assert-Equal 88 (New-AzDoRelease -DefinitionId 5 -BuildId 1234).id
        New-AzDoRelease -DefinitionId 5 -BuildId 77 -ArtifactAlias _api -Description Hotfix | Out-Null
        $requests = @(Get-Requests $Server -Method POST)
        $first = Get-RequestJson $requests[0]
        Assert-Equal 5 $first.definitionId
        Assert-Equal '_web' $first.artifacts[0].alias
        Assert-Equal '1234' $first.artifacts[0].instanceReference.id
        $second = Get-RequestJson $requests[1]
        Assert-Equal '_api' $second.artifacts[0].alias
        Assert-Equal 'Hotfix' $second.description
    }

    It 'rejects invalid aliases and missing primary build artifacts before creating a release' {
        Reset-Test
        Add-Route $Server -Pattern '/release/definitions/5\?' -Body @{ artifacts = @(@{ alias = '_repo'; type = 'Git'; isPrimary = $true }, @{ alias = '_app'; type = 'Build' }) }
        Assert-Throws { New-AzDoRelease -DefinitionId 5 -BuildId 1 } -Like '*no primary build artifact*'
        Assert-Throws { New-AzDoRelease -DefinitionId 5 -BuildId 1 -ArtifactAlias _repo } -Like '*no build artifact with alias*'
        Assert-Throws { New-AzDoRelease -DefinitionId 5 -BuildId 0 } -Like '*BuildId*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST).Count
    }
}
