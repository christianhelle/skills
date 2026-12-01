function Add-BoardsTestItem {
    param([int] $Id, [hashtable] $Fields, [object[]] $Relations, [int] $Rev = 3)
    $item = @{ id = $Id; rev = $Rev; fields = $Fields }
    if ($PSBoundParameters.ContainsKey('Relations')) { $item.relations = @($Relations) }
    Add-Route $Server -Pattern "/_apis/wit/workitems/$Id\?" -Body $item
}

Describe 'Work item creation' {
    It 'resolves process effort and current sprint while preserving explicit fields and parent links' {
        Reset-Test
        Add-Route $Server -Pattern '/_apis/projects/proj\?' -Body @{ defaultTeam = @{ name = 'proj Team' } }
        Add-Route $Server -Pattern '/proj Team/_apis/work/teamsettings/iterations\?.*timeframe=current' -Body @{ value = @(@{ id = 'i1'; path = 'proj\S1' }) }
        Add-Route $Server -Pattern '/workitemtypes/User Story/fields\?' -Body @{ value = @(@{ referenceName = 'Microsoft.VSTS.Scheduling.StoryPoints' }) }
        Add-Route $Server -Method POST -Pattern '/workitems/\$User Story\?' -Body @{ id = 40; fields = @{ 'System.Title' = 'Login' } }
        $item = New-AzDoWorkItem user-story -Title Login -AssignedTo '@me' -Iteration '@current' -Area 'proj\Web' -Effort 5 -Tag 'ui, UI ,api' -Priority 2 -Parent 3 -Field 'Custom.Risk= high=1' -Description '<b>x</b>'
        Assert-Equal 40 $item.id
        $request = (Get-Requests $Server -Method POST -Pattern '/workitems/')[0]
        $ops = Get-RequestJson $request
        Assert-Equal 'application/json-patch+json' ($request.Headers['Content-Type'].Split(';')[0])
        Assert-Equal 'test@example.com' ($ops | Where-Object path -eq '/fields/System.AssignedTo').value
        Assert-Equal 5 ($ops | Where-Object path -eq '/fields/Microsoft.VSTS.Scheduling.StoryPoints').value
        Assert-Equal 'proj\S1' ($ops | Where-Object path -eq '/fields/System.IterationPath').value
        Assert-Equal 'ui; api' ($ops | Where-Object path -eq '/fields/System.Tags').value
        Assert-Equal ' high=1' ($ops | Where-Object path -eq '/fields/Custom.Risk').value
        Assert-Equal 'System.LinkTypes.Hierarchy-Reverse' $ops[-1].value.rel
        Assert-Equal ((Get-AzDoContext).Organization + '/_apis/wit/workItems/3') $ops[-1].value.url
    }

    It 'validates content before requests and refuses effort when the process has no sizing field' {
        Reset-Test
        Assert-Throws { New-AzDoWorkItem bug -Title t -Effort -1 } -Like '*non-negative number*'
        Assert-Throws { New-AzDoWorkItem bug -Title t -Field NoEquals } -Like '*REFERENCE_NAME=VALUE*'
        Assert-Throws { New-AzDoWorkItem bug -Title t -Description a -DescriptionFile b } -Like '*-Description cannot be used with -DescriptionFile*'
        Assert-Throws { New-AzDoWorkItem bug -Title t -Attachment missing.bin } -Like '*Failed to read*'
        Assert-Equal 0 @(Get-Requests $Server).Count
        Add-Route $Server -Pattern '/workitemtypes/Bug/fields\?' -Body @{ value = @(@{ referenceName = 'System.Title' }) }
        Assert-Throws { New-AzDoWorkItem bug -Title t -Effort 1 } -Like '*no Effort, Story Points or Size field*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST).Count
    }

    It 'uploads attachments and creates child tasks sharing the new item area and iteration' {
        Reset-Test
        $description = Join-Path $env:AZDO_PWSH_HOME desc.html
        $attachment = Join-Path $env:AZDO_PWSH_HOME log.txt
        [IO.File]::WriteAllText($description, '<p>From file</p>')
        [IO.File]::WriteAllBytes($attachment, [byte[]]@(1,2,3))
        Add-Route $Server -Method POST -Pattern '/wit/attachments\?' -Body @{ url = "$($Server.BaseUrl)/org/_apis/wit/attachments/a1" }
        Add-Route $Server -Method POST -Pattern '/workitems/\$Product Backlog Item\?' -Body @{ id = 50; fields = @{ 'System.IterationPath' = 'proj\S2'; 'System.AreaPath' = 'proj\A' } }
        Add-Route $Server -Method POST -Pattern '/workitems/\$Task\?' -Body @{ id = 51 }
        Add-BoardsTestItem -Id 50 -Fields @{ 'System.Title' = 'PBI' } -Relations @(@{ rel = 'System.LinkTypes.Hierarchy-Forward'; url = 'http://x/_apis/wit/workItems/51' })
        Assert-Equal 1 @((New-AzDoWorkItem pbi -Title PBI -DescriptionFile $description -Attachment $attachment -Task 'Write tests').relations).Count
        $upload = (Get-Requests $Server -Method POST -Pattern attachments)[0]
        Assert-True ($upload.PathAndQuery.Contains('fileName=log.txt'))
        Assert-Equal '1,2,3' ($upload.BodyBytes -join ',')
        $ops = Get-RequestJson (Get-Requests $Server -Method POST -Pattern 'Product Backlog Item')[0]
        Assert-Equal '<p>From file</p>' ($ops | Where-Object path -eq '/fields/System.Description').value
        Assert-Equal 'AttachedFile' $ops[-1].value.rel
        $tasks = Get-RequestJson (Get-Requests $Server -Method POST -Pattern '\$Task')[0]
        Assert-Equal 'proj\S2' ($tasks | Where-Object path -eq '/fields/System.IterationPath').value
        Assert-Equal 'proj\A' ($tasks | Where-Object path -eq '/fields/System.AreaPath').value
        Add-Route $Server -Method POST -Pattern '/workitems/\$Task\?' -Status 400 -Body @{ message = 'bad' }
        Assert-Throws { New-AzDoWorkItem pbi -Title PBI -Task T1 } -Like '*Created #50*task*T1*'
    }
}

Describe 'Work item list and show' {
    It 'lists my items with escaped WIQL filters and reports unavailable details' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/_apis/wit/wiql\?' -Body @{ workItems = @(@{ id = 7 }, @{ id = 8 }, @{ id = 9 }) }
        Add-BoardsTestItem -Id 7 -Fields @{ 'System.Title' = 'A'; 'System.AssignedTo' = @{ displayName = 'Ann' }; 'Microsoft.VSTS.Scheduling.StoryPoints' = 3 }
        Add-Route $Server -Pattern '/_apis/wit/workitems/8\?' -Status 500 -Body @{ message = 'boom' }
        $items = @(Get-AzDoWorkItemList -State "Won't Fix" -WorkItemType Bug -Limit 2 -WarningVariable warned -WarningAction SilentlyContinue)
        Assert-Equal 1 $items.Count
        Assert-Equal 'Ann' $items[0].AssignedTo
        Assert-Equal 3 $items[0].Effort
        Assert-True (($warned -join '') -like '*work item 8*boom*')
        $request = (Get-Requests $Server -Method POST)[0]
        Assert-True ($request.PathAndQuery.Contains('$top=2'))
        $query = (Get-RequestJson $request).query
        Assert-True ($query.Contains("[System.AssignedTo] = @Me"))
        Assert-True ($query.Contains("[System.State] = 'Won''t Fix'"))
        Assert-True ($query.EndsWith('ORDER BY [System.CreatedDate] DESC'))
        Assert-Equal 0 @(Get-Requests $Server -Pattern 'workitems/9').Count
    }

    Describe 'Work item metadata comments and saved queries' {
        It 'resolves process type aliases for states and explains missing types' {
            Reset-Test
            Add-Route $Server -Pattern '/workitemtypes/Product Backlog Item/states\?' -Body @{ value = @(@{ name = 'New'; category = 'Proposed' }) }
            Add-Route $Server -Pattern '/workitemtypes/Spike/states\?' -Body @{ value = @() }
            Add-Route $Server -Pattern '/wit/workitemtypes\?' -Body @{ value = @(@{ name = 'Bug' }, @{ name = 'Task' }) }
            Assert-Equal 'Proposed' @(Get-AzDoWorkItemState pbi)[0].category
            Assert-Throws { Get-AzDoWorkItemState Spike } -Like '*not found*Get-AzDoWorkItemType*'
            Assert-Equal 2 @(Get-AzDoWorkItemType).Count
        }

        It 'pages comments to the requested top and posts comment text with the preview API' {
            Reset-Test
            Add-Route $Server -Pattern '/workItems/9/comments\?.*continuationToken=next' -Body @{ comments = @(@{ id = 3 }, @{ id = 4 }) }
            Add-Route $Server -Pattern '/workItems/9/comments\?' -Times 1 -Body @{ comments = @(@{ id = 1 }, @{ id = 2 }); continuationToken = 'next' }
            Add-Route $Server -Method POST -Pattern '/workItems/9/comments\?' -Body @{ id = 5; text = 'new' }
            Assert-Equal '1,2,3' ((Get-AzDoWorkItemComment -Id 9 -Top 3 | ForEach-Object id) -join ',')
            $requests = @(Get-Requests $Server)
            Assert-True ($requests[0].PathAndQuery.Contains('api-version=7.1-preview.4'))
            Assert-True ($requests[1].PathAndQuery.Contains('$top=1'))
            Assert-Equal 5 (Add-AzDoWorkItemComment -Id 9 -Message new).id
            Assert-Equal 'new' (Get-RequestJson (Get-Requests $Server -Method POST)[0]).text
            Assert-Throws { Get-AzDoWorkItemComment -Id 9 -Top 0 } -Like '*Top*'
        }

        It 'runs flat saved queries by escaped path and refuses folders or relational queries' {
            Reset-Test
            Add-Route $Server -Pattern '/queries/Shared Queries/Active Bugs\?' -Body @{ queryType = 'flat'; wiql = 'SELECT [System.Id] FROM WorkItems' }
            Add-Route $Server -Pattern '/queries/tree\?' -Body @{ queryType = 'tree'; wiql = 'not flat' }
            Add-Route $Server -Pattern '/queries/folder\?' -Body @{ isFolder = $true }
            Add-Route $Server -Method POST -Pattern '/wit/wiql\?' -Body @{ workItems = @(@{ id = 7 }) }
            Add-BoardsTestItem -Id 7 -Fields @{ 'System.Title' = 'Found' }
            Assert-Equal 'Found' @(Invoke-AzDoWorkItemQuery -Saved 'Shared Queries/Active Bugs')[0].Title
            Assert-True ((Get-Requests $Server)[0].RawUrl.Contains('Shared%20Queries/Active%20Bugs'))
            Assert-Equal 'SELECT [System.Id] FROM WorkItems' (Get-RequestJson (Get-Requests $Server -Method POST)[0]).query
            Assert-Throws { Invoke-AzDoWorkItemQuery -Saved tree } -Like '*only flat*'
            Assert-Throws { Invoke-AzDoWorkItemQuery -Saved folder } -Like '*query folder*'
            Assert-Throws { Invoke-AzDoWorkItemQuery -Saved x -Wiql y } -Like '*cannot be used*'
            Assert-Throws { Invoke-AzDoWorkItemQuery } -Like '*Provide -Wiql or -Saved*'
        }

        It 'lists the saved query tree parents first with paths and nesting depth' {
            Reset-Test
            Add-Route $Server -Pattern '/wit/queries\?' -Body @{ value = @(@{
                name = 'Shared'; isFolder = $true; children = @(@{ id = 'q1'; name = 'Bugs'; path = 'Shared/Bugs'; queryType = 'flat' })
            }) }
            $tree = @(Get-AzDoSavedQuery -Depth 2)
            Assert-Equal 'Shared,Bugs' (($tree | ForEach-Object name) -join ',')
            Assert-Equal 1 $tree[1].depth
            Assert-Equal 'Shared/Bugs' $tree[1].path
            Assert-Throws { Get-AzDoSavedQuery -Depth 3 } -Like '*Depth*'
        }
    }

    It 'supports another assignee and all items while rejecting conflicting filters' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/_apis/wit/wiql\?' -Body @{ workItems = @() }
        Get-AzDoWorkItemList -AssignedTo bo@example.com | Out-Null
        Get-AzDoWorkItemList -All | Out-Null
        $queries = @(Get-Requests $Server -Method POST | ForEach-Object { (Get-RequestJson $_).query })
        Assert-True ($queries[0].Contains("[System.AssignedTo] = 'bo@example.com'"))
        Assert-True (-not $queries[1].Contains('[System.AssignedTo] ='))
        Assert-Throws { Get-AzDoWorkItemList -All -AssignedTo x } -Like '*-AssignedTo cannot be used with -All*'
        Assert-Throws { Get-AzDoWorkItemList -Limit 0 } -Like '*Limit*'
        Assert-Equal 2 @(Get-Requests $Server).Count
    }

    It 'shows named details and rejects invalid IDs without a request' {
        Reset-Test
        Add-BoardsTestItem -Id 12 -Fields @{ 'System.Title' = 'Fix'; 'Microsoft.VSTS.Common.AcceptanceCriteria' = '<p>ok</p>'; 'System.IterationPath' = 'proj\S1' }
        $item = Get-AzDoWorkItem -Id 12
        Assert-Equal '<p>ok</p>' $item.AcceptanceCriteria
        Assert-Equal 'proj\S1' $item.IterationPath
        Assert-Throws { Get-AzDoWorkItem -Id abc } -Like '*Invalid work item ID*'
        Assert-Equal 1 @(Get-Requests $Server).Count
    }
}
