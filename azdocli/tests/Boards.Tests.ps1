function Add-BoardsTestItem {
    param([int] $Id, [hashtable] $Fields, [object[]] $Relations, [int] $Rev = 3)
    $item = @{ id = $Id; rev = $Rev; fields = $Fields }
    if ($PSBoundParameters.ContainsKey('Relations')) { $item.relations = @($Relations) }
    Add-Route $Server -Pattern "/_apis/wit/workitems/$Id\?" -Body $item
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
