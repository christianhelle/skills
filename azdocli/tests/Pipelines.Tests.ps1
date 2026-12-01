Describe 'Pipeline configuration reads' {
    It 'lists folders and masks secret definition variables' {
        Reset-Test
        Add-Route $Server -Pattern '/build/folders/' -Body @{ value = @(@{ path = '\team\web' }) }
        Add-Route $Server -Pattern '/build/definitions/42\?' -Body @{ variables = @{ plain = @{ value = 'visible' }; secret = @{ value = 'must-not-leak'; isSecret = $true } } }
        Assert-Equal '\team\web' @(Get-AzDoPipelineFolder -Path team/web -QueryOrder NameDesc)[0].path
        $request = (Get-Requests $Server)[0]
        Assert-True ($request.RawUrl -match '%5Cteam%5Cweb')
        Assert-True ($request.PathAndQuery.Contains('queryOrder=folderNameDescending'))
        $variables = @(Get-AzDoPipelineVariable -Id 42)
        Assert-Equal 'visible' ($variables | Where-Object Name -eq plain).Value
        Assert-Equal '<secret>' ($variables | Where-Object Name -eq secret).Value
    }

    It 'filters and pages variable groups and masks secret values when showing a group' {
        Reset-Test
        Add-Route $Server -Pattern '/distributedtask/variablegroups\?.*groupIds=4' -Body @{ value = @(@{ id = 4; name = 'shared'; variables = @{ token = @{ value = 'must-not-leak'; isSecret = $true } } }) }
        Add-Route $Server -Pattern '/distributedtask/variablegroups\?.*continuationToken=5' -Body @{ value = @(@{ id = 6 }) }
        Add-Route $Server -Pattern '/distributedtask/variablegroups\?.*groupName=' -Times 1 -Headers @{ 'x-ms-continuationtoken' = '5' } -Body @{ value = @(@{ id = 5 }) }
        Assert-Equal '5,6' ((Get-AzDoVariableGroup -GroupName share -Top 2 -QueryOrder IdAsc -ActionFilter Use | ForEach-Object id) -join ',')
        $request = (Get-Requests $Server)[0]
        Assert-True ($request.PathAndQuery.Contains('groupName=*share*'))
        Assert-True ($request.PathAndQuery.Contains('queryOrder=idAscending'))
        Assert-True ($request.PathAndQuery.Contains('actionFilter=use'))
        Assert-Equal '<secret>' (Show-AzDoVariableGroup -Id 4).variables.token.value
        Assert-Throws { Show-AzDoVariableGroup -Id not-a-number } -Like '*Id*'
    }

    It 'filters service connections and retains only the authorization scheme' {
        Reset-Test
        Add-Route $Server -Pattern '/serviceendpoint/endpoints\?' -Body @{ value = @(@{
            id = 'ep1'; name = 'azure'; type = 'azurerm'; authorization = @{ scheme = 'ServicePrincipal'; parameters = @{ serviceprincipalkey = 'must-not-leak' } }
        }) }
        $endpoint = @(Get-AzDoServiceConnection -Type azurerm)[0]
        Assert-Equal 'ServicePrincipal' $endpoint.authorization.scheme
        Assert-True ($null -eq $endpoint.authorization.parameters)
        $shown = Show-AzDoServiceConnection -Id ep1
        Assert-Equal 'azure' $shown.name
        Assert-True ($null -eq $shown.authorization.parameters)
        $requests = @(Get-Requests $Server)
        Assert-True ($requests[0].PathAndQuery.Contains('type=azurerm'))
        Assert-True ($requests[1].PathAndQuery.Contains('endpointIds=ep1'))
    }
}

Describe 'Pipeline runs and logs' {
    It 'maps run filters and only follows continuation pages when Top is specified' {
        Reset-Test
        Add-Route $Server -Pattern '/build/builds\?.*continuationToken=n2' -Body @{ value = @(@{ id = 3 }, @{ id = 4 }) }
        Add-Route $Server -Pattern '/build/builds\?' -Times 1 -Headers @{ 'x-ms-continuationtoken' = 'n2' } -Body @{ value = @(@{ id = 1 }, @{ id = 2 }) }
        $runs = @(Get-AzDoPipelineRun -PipelineIds 42,43 -Branch main -QueryOrder QueueTimeDesc -Reason pullrequest -Result partiallysucceeded -Status inprogress -RequestedFor someone@example.com -Tags nightly,release -Top 3)
        Assert-Equal '1,2,3' (($runs | ForEach-Object { $_.id }) -join ',')
        $query = (Get-Requests $Server)[0].PathAndQuery
        foreach ($part in @('definitions=42,43', 'branchName=refs/heads/main', 'queryOrder=queueTimeDescending', 'reasonFilter=pullRequest',
            'resultFilter=partiallySucceeded', 'statusFilter=inProgress', 'requestedFor=someone@example.com', 'tagFilters=nightly,release')) {
            Assert-True ($query.Contains($part)) $query
        }
        Clear-Fixture $Server
        Add-Route $Server -Pattern '/build/builds\?' -Headers @{ 'x-ms-continuationtoken' = 'next' } -Body @{ value = @(@{ id = 1 }) }
        $warnings = @()
        Get-AzDoPipelineRun -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        Assert-Equal 1 @(Get-Requests $Server).Count
        Assert-True (($warnings -join '') -like '*More runs exist*-Top*')
    }

    It 'shows run details and lists tags and artifact download references' {
        Reset-Test
        Add-Route $Server -Pattern '/build/builds/123\?' -Body @{ id = 123; buildNumber = '2026.1'; tags = @('nightly', 'release') }
        Add-Route $Server -Pattern '/build/builds/123/artifacts\?' -Body @{ value = @(@{ name = 'drop'; resource = @{ type = 'Container'; downloadUrl = 'https://example.invalid/drop.zip' } }) }
        Assert-Equal '2026.1' (Show-AzDoPipelineRun -Id 123).buildNumber
        Assert-Equal 'nightly,release' (@(Get-AzDoPipelineRunTag -RunId 123) -join ',')
        $artifact = @(Get-AzDoPipelineRunArtifact -RunId 123)[0]
        Assert-Equal 'drop' $artifact.Name
        Assert-Equal 'Container' $artifact.Type
        Assert-Equal 'https://example.invalid/drop.zip' $artifact.DownloadUrl
    }

    It 'discovers the owning pipeline then reads signed log content without sending credentials' {
        Reset-Test
        Add-Route $Server -Pattern '/build/builds/123\?' -Body @{ definition = @{ id = 42 } }
        Add-Route $Server -Pattern '/pipelines/42/runs/123/logs\?' -Body @{ logs = @(@{ id = 7; lineCount = 2 }) }
        Add-Route $Server -Pattern '/pipelines/42/runs/123/logs/7\?' -Body @{ signedContent = @{ url = "$($Server.BaseUrl)/signed/log?sig=abc" } }
        Add-Route $Server -Pattern '^/signed/log' -ContentType 'text/plain' -Body "first`nsecond"
        Assert-Equal 2 @(Get-AzDoPipelineRunLog -RunId 123)[0].lineCount
        Assert-Equal "first`nsecond" (Get-AzDoPipelineRunLog -RunId 123 -LogId 7)
        $request = (Get-Requests $Server -Pattern '^/signed/log')[0]
        Assert-True (-not $request.Headers.ContainsKey('Authorization'))
        Assert-True (-not $request.PathAndQuery.Contains('api-version'))
        $out = Join-Path $env:AZDO_PWSH_HOME 'log.txt'
        Get-AzDoPipelineRunLog -RunId 123 -LogId 7 -OutFile $out | Out-Null
        Assert-Equal "first`nsecond" ([IO.File]::ReadAllText($out))
    }

    It 'rejects output without a log ID and logs lacking a signed URL' {
        Reset-Test
        Assert-Throws { Get-AzDoPipelineRunLog -RunId 123 -OutFile x.txt } -Like '*-OutFile requires -LogId*'
        Assert-Equal 0 @(Get-Requests $Server).Count
        Add-Route $Server -Pattern '/build/builds/123\?' -Body @{ definition = @{ id = 42 } }
        Add-Route $Server -Pattern '/pipelines/42/runs/123/logs/9\?' -Body @{ id = 9 }
        Assert-Throws { Get-AzDoPipelineRunLog -RunId 123 -LogId 9 } -Like '*no download URL*'
    }
}

Describe 'Pipeline definitions and queueing' {
    It 'lists filtered definitions across pages and requests only the missing top remainder' {
        Reset-Test
        Add-Route $Server -Pattern '/build/definitions\?.*continuationToken=t2' -Body @{ value = @(@{ id = 3 }, @{ id = 4 }) }
        Add-Route $Server -Pattern '/build/definitions\?' -Times 1 -Headers @{ 'x-ms-continuationtoken' = 't2' } -Body @{ value = @(@{ id = 1 }, @{ id = 2 }) }
        Assert-Equal '1,2,3' ((Get-AzDoPipeline -Name 'web*' -FolderPath team/web -QueryOrder NameAsc -Top 3 | ForEach-Object { $_.id }) -join ',')
        $requests = @(Get-Requests $Server)
        Assert-True ($requests[0].PathAndQuery.Contains('path=\team\web'))
        Assert-True ($requests[0].PathAndQuery.Contains('queryOrder=definitionNameAscending'))
        Assert-True ($requests[1].PathAndQuery.Contains('$top=1'))
    }

    It 'resolves Azure Repos names but passes external repository identifiers through' {
        Reset-Test
        Add-Route $Server -Pattern '/git/repositories/web\?' -Body @{ id = 'r1' }
        Add-Route $Server -Pattern '/build/definitions\?' -Body @{ value = @() }
        Get-AzDoPipeline -Repository web | Out-Null
        Get-AzDoPipeline -Repository owner/repo -RepositoryType github | Out-Null
        $requests = @(Get-Requests $Server -Pattern '/build/definitions')
        Assert-True ($requests[0].PathAndQuery.Contains('repositoryId=r1'))
        Assert-True ($requests[0].PathAndQuery.Contains('repositoryType=TfsGit'))
        Assert-True ($requests[1].PathAndQuery.Contains('repositoryId=owner/repo'))
        Assert-True ($requests[1].PathAndQuery.Contains('repositoryType=GitHub'))
        Assert-Throws { Get-AzDoPipeline -RepositoryType GitHub } -Like '*-RepositoryType requires -Repository*'
    }

    It 'resolves exact names within a folder and refuses ambiguous definitions' {
        Reset-Test
        Add-Route $Server -Pattern '/build/definitions\?' -Body @{ value = @(
            @{ id = 1; name = 'web'; path = '\a' }, @{ id = 2; name = 'WEB'; path = '\b' },
            @{ id = 3; name = 'web-nightly'; path = '\b' }
        ) }
        Add-Route $Server -Pattern '/build/definitions/2\?' -Body @{ id = 2 }
        Assert-Equal 2 (Show-AzDoPipeline -Name web -FolderPath b).id
        Assert-Throws { Show-AzDoPipeline -Name web } -Like '*More than one pipeline*'
        Assert-Throws { Show-AzDoPipeline -Name missing } -Like '*not found*'
        Assert-Throws { Show-AzDoPipeline } -Like '*-Id or -Name*'
    }

    It 'queues a run with branch commit variables and independent template parameters' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/pipelines/42/runs\?' -Body @{ id = 900 }
        Assert-Equal 900 (Start-AzDoPipeline -Id 42 -Branch develop -CommitId abcd -Variables 'env=staging','expr=a=b','empty=' -Parameters image=ubuntu).id
        $request = (Get-Requests $Server -Method POST)[0]
        $body = Get-RequestJson $request
        Assert-Equal 'refs/heads/develop' $body.resources.repositories.self.refName
        Assert-Equal 'abcd' $body.resources.repositories.self.version
        Assert-Equal 'staging' $body.variables.env.value
        Assert-Equal 'a=b' $body.variables.expr.value
        Assert-Equal '' $body.variables.empty.value
        Assert-Equal 'ubuntu' $body.templateParameters.image
        Assert-True ($null -eq $body.templateParameters.env)
        Assert-True ($request.PathAndQuery.Contains('api-version=7.1-preview'))
    }

    It 'rejects malformed variable assignments without sending a request' {
        Reset-Test
        Assert-Throws { Start-AzDoPipeline -Id 42 -Variables bad } -Like '*expected NAME=VALUE*'
        Assert-Throws { Start-AzDoPipeline -Id 42 -Parameters '=x' } -Like '*expected NAME=VALUE*'
        Assert-Throws { Start-AzDoPipeline } -Like '*-Id or -Name*'
        Assert-Equal 0 @(Get-Requests $Server).Count
    }
}
