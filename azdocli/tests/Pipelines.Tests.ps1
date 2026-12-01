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
