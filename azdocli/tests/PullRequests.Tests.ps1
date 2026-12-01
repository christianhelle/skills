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
