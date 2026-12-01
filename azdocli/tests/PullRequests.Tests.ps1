function Add-PrTestRepositories {
    Add-Route $Server -Pattern '^/org/proj/_apis/git/repositories\?' -Body @{ value = @(
        @{ id = 'r1'; name = 'api'; project = @{ id = 'p1'; name = 'proj' } }
    ) }
}

function New-PrTestPullRequest {
    param([int] $Id = 123, [string] $Creator = 'other', [hashtable] $Extra = @{})
    $pr = @{
        pullRequestId = $Id; status = 'active'; title = "PR $Id"; isDraft = $false
        repository = @{ id = 'r1'; name = 'api' }; createdBy = @{ id = $Creator; displayName = 'Author' }
        sourceRefName = 'refs/heads/feature'; targetRefName = 'refs/heads/main'
    }
    foreach ($key in $Extra.Keys) { $pr[$key] = $Extra[$key] }
    $pr
}

Describe 'Pull request lifecycle' {
    It 'creates a draft with reviewers labels and work items then enables auto-complete' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Method POST -Pattern '/r1/pullRequests\?' -Body @{ pullRequestId = 9 }
        Add-Route $Server -Method PATCH -Pattern '/r1/pullRequests/9\?' -Body @{ pullRequestId = 9 }
        $pr = New-AzDoPullRequest -Repo api -Source feature/x -Draft -Reviewer '@me' -WorkItem 7,8 -Label ready -AutoComplete -DeleteSourceBranch
        Assert-Equal 9 $pr.pullRequestId
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'refs/heads/feature/x' $body.sourceRefName
        Assert-Equal 'refs/heads/main' $body.targetRefName
        Assert-Equal 'Pull Request' $body.title
        Assert-Equal $true $body.isDraft
        Assert-Equal '7,8' (($body.workItemRefs | ForEach-Object { $_.id }) -join ',')
        Assert-Equal 'ready' $body.labels[0].name
        Assert-Equal '11111111-1111-1111-1111-111111111111' $body.reviewers[0].id
        $patch = Get-RequestJson (Get-Requests $Server -Method PATCH)[0]
        Assert-Equal '11111111-1111-1111-1111-111111111111' $patch.autoCompleteSetBy.id
        Assert-Equal $true $patch.completionOptions.deleteSourceBranch
    }

    It 'uses description files and never sends an update with no requested fields' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Method PATCH -Pattern '/r1/pullRequests/123\?' -Body @{ pullRequestId = 123 }
        $file = Join-Path $env:AZDO_PWSH_HOME 'pr-description.md'
        [IO.File]::WriteAllText($file, '# Heading')
        Update-AzDoPullRequest -Repo api -Id 123 -Description ignored -DescriptionFile $file | Out-Null
        $body = Get-RequestJson (Get-Requests $Server -Method PATCH)[0]
        Assert-Equal '# Heading' $body.description
        Assert-True ($null -eq $body.PSObject.Properties['title'])
        Assert-Throws { Update-AzDoPullRequest -Repo api -Id 123 } -Like '*At least one*'
        Assert-Throws { Update-AzDoPullRequest -Repo api -Id 123 -DescriptionFile ($file + '.missing') } -Like '*Failed to read description file*'
        Assert-Equal 1 @(Get-Requests $Server -Method PATCH).Count
    }

    It 'requires confirmation then completes against the current source commit' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123\?' -Body (New-PrTestPullRequest -Extra @{ lastMergeSourceCommit = @{ commitId = 'c1' }; mergeStatus = 'rejectedByPolicy' })
        Add-Route $Server -Method PATCH -Pattern '/r1/pullRequests/123\?' -Body @{ status = 'completed' }
        Assert-Throws { Complete-AzDoPullRequest -Repo api -Id 123 -BypassPolicy } -Like '*Confirmation required*'
        Assert-Equal 0 @(Get-Requests $Server -Method PATCH).Count
        Complete-AzDoPullRequest -Repo api -Id 123 -MergeStrategy rebase-merge -BypassPolicy -BypassReason hotfix -Yes | Out-Null
        $body = Get-RequestJson (Get-Requests $Server -Method PATCH)[0]
        Assert-Equal 'completed' $body.status
        Assert-Equal 'c1' $body.lastMergeSourceCommit.commitId
        Assert-Equal 'rebaseMerge' $body.completionOptions.mergeStrategy
        Assert-Equal $true $body.completionOptions.bypassPolicy
        Assert-Equal 'hotfix' $body.completionOptions.bypassReason
        Assert-True ($null -eq $body.completionOptions.PSObject.Properties['deleteSourceBranch'])
    }

    It 'refuses inactive draft conflicted or unevaluated PRs before completion' {
        Reset-Test
        Add-PrTestRepositories
        foreach ($extra in @(
            @{ status = 'abandoned' }, @{ isDraft = $true },
            @{ mergeStatus = 'conflicts' }, @{ mergeStatus = 'rejectedByPolicy' },
            @{ mergeStatus = 'failure'; mergeFailureMessage = 'failure' }, @{}
        )) {
            Add-Route $Server -Pattern '/r1/pullRequests/123\?' -Body (New-PrTestPullRequest -Extra $extra)
            Assert-Throws { Complete-AzDoPullRequest -Repo api -Id 123 -Yes }
        }
        Assert-Throws { Complete-AzDoPullRequest -Repo api -Id 123 -BypassReason x -Yes } -Like '*-BypassReason requires -BypassPolicy*'
        Assert-Equal 0 @(Get-Requests $Server -Method PATCH).Count
    }

    It 'enables auto-complete without completing and supports abandon then reactivate' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123\?' -Body (New-PrTestPullRequest -Extra @{ isDraft = $true })
        Add-Route $Server -Method PATCH -Pattern '/r1/pullRequests/123\?' -Body @{ pullRequestId = 123 }
        Complete-AzDoPullRequest -Repo api -Id 123 -AutoComplete -MergeStrategy squash -Yes | Out-Null
        Assert-Throws { Close-AzDoPullRequest -Repo api -Id 123 } -Like '*Confirmation required*'
        Close-AzDoPullRequest -Repo api -Id 123 -Yes | Out-Null
        Open-AzDoPullRequest -Repo api -Id 123 | Out-Null
        $patches = @(Get-Requests $Server -Method PATCH)
        $auto = Get-RequestJson $patches[0]
        Assert-True ($null -eq $auto.PSObject.Properties['status'])
        Assert-Equal '11111111-1111-1111-1111-111111111111' $auto.autoCompleteSetBy.id
        Assert-Equal 'abandoned' (Get-RequestJson $patches[1]).status
        Assert-Equal 'active' (Get-RequestJson $patches[2]).status
    }
}

Describe 'Pull request reads' {
    It 'lists active project PRs and maps branch names without imposing top' {
        Reset-Test
        Add-Route $Server -Pattern '(?i)^/org/proj/_apis/git/pullrequests\?' -Body @{ value = @((New-PrTestPullRequest)) }
        $rows = @(Get-AzDoPullRequest)
        Assert-Equal 1 $rows.Count
        Assert-Equal 'api|feature|main' ("$($rows[0].Repository)|$($rows[0].SourceBranch)|$($rows[0].TargetBranch)")
        $query = (Get-Requests $Server -Pattern '(?i)pullrequests')[0].PathAndQuery
        Assert-True ($query -like '*searchCriteria.status=active*')
        Assert-True ($query -notlike '*$top=*')
    }

    It 'resolves identities and repository filters with top 50 for completed PRs' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '(?i)/git/pullrequests\?' -Body @{ value = @() }
        Get-AzDoPullRequest -Repo api -Status completed -Creator '@me' -Source feature/x -Target refs/heads/release -WarningAction SilentlyContinue | Out-Null
        $query = (Get-Requests $Server -Pattern '(?i)pullrequests')[0].PathAndQuery
        foreach ($part in @('searchCriteria.status=completed', 'searchCriteria.repositoryId=r1',
            'searchCriteria.creatorId=11111111-1111-1111-1111-111111111111',
            'searchCriteria.sourceRefName=refs/heads/feature/x', 'searchCriteria.targetRefName=refs/heads/release', '$top=50')) {
            Assert-True ($query.Contains($part)) $query
        }
    }

    It 'rejects incompatible Mine filters before sending requests' {
        Reset-Test
        Assert-Throws { Get-AzDoPullRequest -Mine -Creator '@me' } -Like '*-Mine*-Creator*'
        Assert-Throws { Get-AzDoPullRequest -Mine -Reviewer '@me' } -Like '*-Mine*-Reviewer*'
        Assert-Equal 0 @(Get-Requests $Server).Count
    }

    It 'pages assigned PRs past my own PRs and returns separate Mine sections' {
        Reset-Test
        $me = '11111111-1111-1111-1111-111111111111'
        $created = New-PrTestPullRequest -Id 1 -Creator $me
        $assigned = New-PrTestPullRequest -Id 2 -Extra @{ reviewers = @(@{ id = $me; vote = 5 }) }
        Add-Route $Server -Pattern '(?i)/pullrequests\?.*creatorId=' -Body @{ value = @($created) }
        Add-Route $Server -Pattern '(?i)/pullrequests\?.*reviewerId=.*\$skip=0' -Body @{ value = @($created, $assigned) }
        Add-Route $Server -Pattern '(?i)/pullrequests\?.*reviewerId=.*\$skip=2' -Body @{ value = @((New-PrTestPullRequest -Id 3)) }
        $rows = @(Get-AzDoPullRequest -Mine -Top 2)
        Assert-Equal 3 $rows.Count
        Assert-Equal 'Created' $rows[0].Section
        Assert-Equal 'Assigned' $rows[1].Section
        Assert-Equal 'approved with suggestions' $rows[1].MyVote
        Assert-Equal 3 $rows[2].Id
        Assert-Equal 2 @(Get-Requests $Server -Pattern reviewerId).Count
    }

    It 'shows linked work items and counts only open visible comment threads' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123\?' -Body (New-PrTestPullRequest)
        Add-Route $Server -Pattern '/r1/pullRequests/123/workitems\?' -Body @{ value = @(@{ id = '42' }, @{ id = '43' }) }
        Add-Route $Server -Pattern '/r1/pullRequests/123/threads\?' -Body @{ value = @(
            @{ status = 'active'; comments = @(@{ commentType = 'text' }) },
            @{ status = 'active'; comments = @(@{ commentType = 'system' }) },
            @{ status = 'active'; isDeleted = $true; comments = @(@{ commentType = 'text' }) },
            @{ status = 'fixed'; comments = @(@{ commentType = 'text' }) }
        ) }
        $pr = Get-AzDoPullRequest -Repo api -Id 123
        Assert-Equal '42,43' ($pr.WorkItemIds -join ',')
        Assert-Equal 1 $pr.OpenCommentThreads
        Assert-Throws { Get-AzDoPullRequest -Repo api -Id abc } -Like '*Invalid pull request ID*'
    }
}
