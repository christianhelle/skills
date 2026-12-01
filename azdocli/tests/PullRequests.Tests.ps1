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

Describe 'Pull request review and discussion' {
    It 'lists reviewers with vote labels and preserves required status' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123/reviewers\?' -Body @{ value = @(
            @{ id = 'a'; displayName = 'Alice'; vote = 10; isRequired = $true },
            @{ id = 'b'; uniqueName = 'bob@example.com'; vote = -5 }
        ) }
        $rows = @(Get-AzDoPullRequestReviewer -Repo api -Id 123)
        Assert-Equal 'approved|waiting for author' (($rows | ForEach-Object { $_.Vote }) -join '|')
        Assert-Equal 'Alice|bob@example.com' (($rows | ForEach-Object { $_.Name }) -join '|')
        Assert-True $rows[0].IsRequired
    }

    It 'adds required reviewers removes one and casts my vote' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Method PUT -Pattern '/r1/pullRequests/123/reviewers/' -Body @{ id = 'reviewer' }
        Add-Route $Server -Method DELETE -Pattern '/r1/pullRequests/123/reviewers/' -Status 204
        $other = '22222222-2222-2222-2222-222222222222'
        Add-AzDoPullRequestReviewer -Repo api -Id 123 -Reviewer '@me',$other -Required | Out-Null
        Remove-AzDoPullRequestReviewer -Repo api -Id 123 -Reviewer $other | Out-Null
        Set-AzDoPullRequestVote -Repo api -Id 123 -Vote wait-for-author | Out-Null
        $puts = @(Get-Requests $Server -Method PUT)
        Assert-Equal 3 $puts.Count
        Assert-True (Get-RequestJson $puts[0]).isRequired
        Assert-Equal (-5) (Get-RequestJson $puts[2]).vote
        Assert-True ($puts[2].Path.EndsWith('/11111111-1111-1111-1111-111111111111'))
        Assert-True ((Get-Requests $Server -Method DELETE)[0].Path.EndsWith("/$other"))
    }

    It 'filters system and deleted threads and reports file anchors' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123/threads\?' -Body @{ value = @(
            @{ id = 1; status = 'wontFix'; threadContext = @{ filePath = '/src/a'; leftFileStart = @{ line = 3 } }; comments = @(@{ commentType = 'text'; content = 'hi' }) },
            @{ id = 2; comments = @(@{ commentType = 'system' }) },
            @{ id = 3; isDeleted = $true; comments = @(@{ commentType = 'text' }) }
        ) }
        $rows = @(Get-AzDoPullRequestThread -Repo api -Id 123)
        Assert-Equal 1 $rows.Count
        Assert-Equal "won't fix" $rows[0].Status
        Assert-Equal '/src/a:3' $rows[0].Location
        Assert-Equal 3 @(Get-AzDoPullRequestThread -Repo api -Id 123 -All).Count
    }

    It 'validates anchors then posts a thread a reply and a resolution in place' {
        Reset-Test
        Add-PrTestRepositories
        Assert-Throws { Add-AzDoPullRequestComment -Repo api -Id 123 -Message m -File /a } -Like '*-File and -Line*'
        Assert-Throws { Add-AzDoPullRequestComment -Repo api -Id 123 -Message m -File /a -Line 0 } -Like '*-Line must be 1*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST).Count
        Add-Route $Server -Method POST -Pattern '/r1/pullRequests/123/threads\?' -Body @{ id = 7 }
        Add-Route $Server -Method POST -Pattern '/r1/pullRequests/123/threads/7/comments\?' -Body @{ id = 2 }
        Add-Route $Server -Method PATCH -Pattern '/r1/pullRequests/123/threads/7\?' -Body @{ id = 7 }
        Add-AzDoPullRequestComment -Repo api -Id 123 -Message 'Check this' -File /src/a -Line 42 | Out-Null
        Add-AzDoPullRequestReply -Repo api -Id 123 -Thread 7 -Message Fixed | Out-Null
        Set-AzDoPullRequestThreadStatus -Repo api -Id 123 -Thread 7 -Status wont-fix | Out-Null
        $posts = @(Get-Requests $Server -Method POST)
        $thread = Get-RequestJson $posts[0]
        Assert-Equal 'Check this' $thread.comments[0].content
        Assert-Equal '/src/a' $thread.threadContext.filePath
        Assert-Equal 42 $thread.threadContext.rightFileStart.line
        Assert-Equal 42 $thread.threadContext.rightFileEnd.line
        Assert-Equal 1 (Get-RequestJson $posts[1]).parentCommentId
        Assert-Equal 'wontFix' (Get-RequestJson (Get-Requests $Server -Method PATCH)[0]).status
    }
}

Describe 'Pull request commits and work items' {
    It 'lists commits and linked work-item details while reporting inaccessible items' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/r1/pullRequests/123/commits\?' -Body @{ value = @(@{ commitId = 'c1' }) }
        Assert-Equal 'c1' @(Get-AzDoPullRequestCommit -Repo api -Id 123)[0].commitId
        Add-Route $Server -Pattern '/r1/pullRequests/123/workitems\?' -Body @{ value = @(@{ id = '42' }, @{ id = '43' }) }
        Add-Route $Server -Pattern '/wit/workitems/42\?' -Body @{ id = 42; fields = @{ 'System.WorkItemType' = 'Bug'; 'System.State' = 'New'; 'System.Title' = 'Crash' } }
        Add-Route $Server -Pattern '/wit/workitems/43\?' -Status 404 -Body @{ message = 'gone' }
        $warnings = @()
        $rows = @(Get-AzDoPullRequestWorkItem -Repo api -Id 123 -WarningVariable warnings -WarningAction SilentlyContinue)
        Assert-Equal 1 $rows.Count
        Assert-Equal 'Bug|New|Crash' ("$($rows[0].Type)|$($rows[0].State)|$($rows[0].Title)")
        Assert-True (($warnings -join '') -like '*work item 43*')
    }

    It 'links comma-separated items and preserves an existing equivalent artifact link' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/wit/workitems/42\?' -Body @{ id = 42; relations = @(@{ rel = 'ArtifactLink'; url = 'VSTFS:///Git/PullRequestId/p1/r1/123' }) }
        Add-Route $Server -Pattern '/wit/workitems/43\?' -Body @{ id = 43; relations = @() }
        Add-Route $Server -Method PATCH -Pattern '/wit/workitems/43\?' -Body @{ id = 43 }
        Add-AzDoPullRequestWorkItem -Repo api -Id 123 -WorkItem '42,43' -WarningAction SilentlyContinue | Out-Null
        $requests = @(Get-Requests $Server -Method PATCH)
        Assert-Equal 1 $requests.Count
        $ops = @(Get-RequestJson $requests[0])
        Assert-Equal 'add' $ops[0].op
        Assert-Equal '/relations/-' $ops[0].path
        Assert-Equal 'vstfs:///Git/PullRequestId/p1%2Fr1%2F123' $ops[0].value.url
        Assert-Equal 'Pull Request' $ops[0].value.attributes.name
        Assert-True ($requests[0].Headers['Content-Type'] -like 'application/json-patch+json*')
    }

    It 'removes only the matching relation and reports items that were not linked' {
        Reset-Test
        Add-PrTestRepositories
        Add-Route $Server -Pattern '/wit/workitems/42\?' -Body @{ id = 42; relations = @(
            @{ rel = 'Related'; url = 'other' },
            @{ rel = 'ArtifactLink'; url = 'vstfs:///Git/PullRequestId/p1%2Fr1%2F123' }
        ) }
        Add-Route $Server -Pattern '/wit/workitems/43\?' -Body @{ id = 43; relations = @() }
        Add-Route $Server -Method PATCH -Pattern '/wit/workitems/42\?' -Body @{ id = 42 }
        Assert-Throws { Remove-AzDoPullRequestWorkItem -Repo api -Id 123 -WorkItem 42,43 } -Like '*Work item 43 is not linked*'
        $ops = @(Get-RequestJson (Get-Requests $Server -Method PATCH)[0])
        Assert-Equal 'remove' $ops[0].op
        Assert-Equal '/relations/1' $ops[0].path
        Assert-Throws { Add-AzDoPullRequestWorkItem -Repo api -Id 123 -WorkItem invalid } -Like '*Invalid work item ID*'
    }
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
