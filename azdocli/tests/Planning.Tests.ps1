function Set-PlanningSprintFixture {
    param([object[]] $Items = @(), [string] $Start = '2099-03-02T00:00:00Z', [string] $Finish = '2099-03-13T00:00:00Z')
    Add-Route $Server -Pattern '/_apis/projects/proj\?' -Body @{ defaultTeam = @{ name = 'proj Team' } }
    Add-Route $Server -Pattern '/proj Team/_apis/work/teamsettings/iterations\?' -Body @{ value = @(
        @{ id = 'it-1'; name = 'Sprint 9'; path = 'proj\Sprint 9'; attributes = @{ startDate = $Start; finishDate = $Finish } }
    ) }
    Add-Route $Server -Pattern '/iterations/it-1/workitems\?' -Body @{ workItemRelations = @($Items | ForEach-Object { @{ target = @{ id = $_.id } } }) }
    Add-Route $Server -Pattern '/wit/workitems\?ids=' -Body @{ value = $Items }
}

function Set-PlanningCapacityFixture {
    Add-Route $Server -Pattern '/iterations/it-1/capacities\?' -Body @{ teamMembers = @(
        @{ teamMember = @{ id = 'u-ann'; displayName = 'Ann'; uniqueName = 'ann@example.com' }
            activities = @(@{ name = 'Development'; capacityPerDay = 4 }, @{ name = 'Testing'; capacityPerDay = 2 })
            daysOff = @(@{ start = '2099-03-04T00:00:00Z'; end = '2099-03-05T00:00:00Z' },
                @{ start = '2099-03-09T00:00:00Z'; end = '2099-03-09T00:00:00Z' }) },
        @{ teamMember = @{ id = 'u-bo'; displayName = 'Bo'; uniqueName = 'bo@example.com' }; activities = @(@{ name = ''; capacityPerDay = 1 }); daysOff = @() }
    ) }
    Add-Route $Server -Pattern '/iterations/it-1/teamdaysoff\?' -Body @{ daysOff = @(@{ start = '2099-03-09T00:00:00Z'; end = '2099-03-09T00:00:00Z' }) }
    Add-Route $Server -Pattern '/proj Team/_apis/work/teamsettings\?' -Body @{ workingDays = @() }
}

Describe 'Changing team sprint days off' {
    It 'replaces the full team schedule and reports refreshed capacity' {
        Reset-Test
        Set-PlanningSprintFixture
        Set-PlanningCapacityFixture
        Add-Route $Server -Method PATCH -Pattern '/iterations/it-1/teamdaysoff\?' -Body @{}
        Assert-Equal 'proj Team' (Set-AzDoSprintDaysOff -DayOff '2099-03-10..2099-03-11', '2099-03-12').team
        $request = (Get-Requests $Server -Method PATCH)[0]
        Assert-True ($request.Body.Contains('2099-03-10T00:00:00Z'))
        Assert-True ($request.Body.Contains('2099-03-11T00:00:00Z'))
        Assert-Equal 2 @((Get-RequestJson $request).daysOff).Count
        $before = @(Get-Requests $Server).Count
        Assert-Throws { Set-AzDoSprintDaysOff -DayOff '2099-02-29' } -Like '*not a date*'
        Assert-Equal $before @(Get-Requests $Server).Count
    }
}

Describe 'Changing member sprint capacity' {
    It 'resolves members safely and patches only the requested activities or days off' {
        Reset-Test
        Set-PlanningSprintFixture
        Set-PlanningCapacityFixture
        Add-Route $Server -Pattern '/teams/proj Team/members\?' -Body @{ value = @(
            @{ identity = @{ id = '11111111-1111-1111-1111-111111111111'; uniqueName = 'test@example.com'; displayName = 'Test User' } },
            @{ identity = @{ id = 'u-bo'; uniqueName = 'bo@example.com'; displayName = 'Bo' } },
            @{ identity = @{ id = 'u-b2'; uniqueName = 'bo2@example.com'; displayName = 'Bo' } }
        ) }
        Add-Route $Server -Method PATCH -Pattern '/capacities/' -Body @{}
        Set-AzDoSprintCapacity -Member '@me' -PerDay 6.5 -Activity Development | Out-Null
        $request = (Get-Requests $Server -Method PATCH)[0]
        Assert-True ($request.Path.EndsWith('/capacities/11111111-1111-1111-1111-111111111111'))
        $body = Get-RequestJson $request
        Assert-Equal '6.5|Development' ("$($body.activities[0].capacityPerDay)|$($body.activities[0].name)")
        Assert-True ($null -eq $body.PSObject.Properties['daysOff'])
        Set-AzDoSprintCapacity -Member BO@EXAMPLE.COM -DayOff '2099-03-03', '2099-03-05..2099-03-06' | Out-Null
        $request = (Get-Requests $Server -Method PATCH)[1]
        $body = Get-RequestJson $request
        Assert-Equal 2 @($body.daysOff).Count
        Assert-True ($null -eq $body.PSObject.Properties['activities'])
        Assert-True ($request.Body.Contains('2099-03-06T00:00:00Z'))
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -PerDay 1 } -Like '*Several members*'
        Assert-Throws { Set-AzDoSprintCapacity -Member Nobody -PerDay 1 } -Like '*has no member*'
        Assert-Equal 2 @(Get-Requests $Server -Method PATCH).Count
        $before = @(Get-Requests $Server).Count
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo } -Like '*Provide -PerDay or -DayOff*'
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -DayOff 2099-03-03 -Activity Testing } -Like '*requires -PerDay*'
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -PerDay 25 } -Like '*PerDay*'
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -PerDay ([double]::NaN) } -Like '*finite*'
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -DayOff '2099-03-06..2099-03-05' } -Like '*ends before it starts*'
        Assert-Equal $before @(Get-Requests $Server).Count
    }

    It 'does not disguise an accepted capacity update when the refreshed summary fails' {
        Reset-Test
        Set-PlanningSprintFixture
        Add-Route $Server -Pattern '/teams/proj Team/members\?' -Body @{ value = @(@{ identity = @{ id = 'u-bo'; uniqueName = 'bo@example.com'; displayName = 'Bo' } }) }
        Add-Route $Server -Method PATCH -Pattern '/capacities/u-bo\?' -Body @{}
        Add-Route $Server -Pattern '/iterations/it-1/capacities\?' -Status 403 -Body @{ message = 'no summary access' }
        Assert-Throws { Set-AzDoSprintCapacity -Member Bo -PerDay 1 } -Like '*was saved*refreshed*failed*'
        Assert-Equal 1 @(Get-Requests $Server -Method PATCH).Count
    }
}

Describe 'Sprint capacity' {
    It 'counts from local today and avoids fractional floating-point overallocation' {
        Reset-Test
        $today = (Get-Date).Date
        Set-PlanningSprintFixture -Start $today.AddDays(-1).ToString('yyyy-MM-dd') -Finish $today.AddDays(1).ToString('yyyy-MM-dd') -Items @(
            @{ id = 1; fields = @{ 'System.AssignedTo' = @{ uniqueName = 'ann@example.com' }; 'Microsoft.VSTS.Scheduling.RemainingWork' = 0.6 } }
        )
        Set-PlanningCapacityFixture
        Add-Route $Server -Pattern '/proj Team/_apis/work/teamsettings\?' -Body @{ workingDays = [Enum]::GetNames([DayOfWeek]) }
        Add-Route $Server -Pattern '/iterations/it-1/capacities\?' -Body @{ teamMembers = @(
            @{ teamMember = @{ uniqueName = 'ann@example.com' }; activities = @(@{ capacityPerDay = 0.1 }, @{ capacityPerDay = 0.2 }); daysOff = @() }
        ) }
        $capacity = Get-AzDoSprintCapacity
        Assert-Equal $today.ToString('yyyy-MM-dd') $capacity.from
        Assert-Equal 2 $capacity.workingDays
        Assert-Equal 0.6 $capacity.total.capacity
        Assert-Equal 0 $capacity.members[0].left
        Assert-True (-not $capacity.members[0].overallocated)
    }

    It 'subtracts overlapping team and individual days off and separates work without member capacity' {
        Reset-Test
        Set-PlanningSprintFixture -Items @(
            @{ id = 1; fields = @{ 'System.AssignedTo' = @{ uniqueName = 'ANN@example.com'; displayName = 'Ann' }; 'Microsoft.VSTS.Scheduling.RemainingWork' = 30 } },
            @{ id = 2; fields = @{ 'System.AssignedTo' = @{ uniqueName = 'bo@example.com'; displayName = 'Bo' }; 'Microsoft.VSTS.Scheduling.RemainingWork' = 3 } },
            @{ id = 3; fields = @{ 'System.AssignedTo' = @{ uniqueName = 'cy@example.com'; displayName = 'Cy' }; 'Microsoft.VSTS.Scheduling.RemainingWork' = 2 } },
            @{ id = 4; fields = @{ 'Microsoft.VSTS.Scheduling.RemainingWork' = 1 } }
        )
        Set-PlanningCapacityFixture
        $capacity = Get-AzDoSprintCapacity
        Assert-Equal '2099-03-02|2099-03-13|9' ("$($capacity.from)|$($capacity.to)|$($capacity.workingDays)")
        Assert-Equal 'ann@example.com:6:7:42:30:12:False|bo@example.com:1:9:9:3:6:False' (($capacity.members | ForEach-Object {
            "$($_.uniqueName):$($_.perDay):$($_.days):$($_.capacity):$($_.assigned):$($_.left):$($_.overallocated)"
        }) -join '|')
        Assert-Equal ':1|cy@example.com:2' (($capacity.otherWork | ForEach-Object { "$($_.uniqueName):$($_.remainingWork)" }) -join '|')
        Assert-Equal '51:33:18' ("$($capacity.total.capacity):$($capacity.total.assigned):$($capacity.total.left)")
        Add-Route $Server -Pattern '/proj Team/_apis/work/teamsettings\?' -Body @{ workingDays = @('monday') }
        Assert-True (Get-AzDoSprintCapacity).members[0].overallocated
    }

    It 'refuses a sprint without scheduled dates rather than reporting zero capacity' {
        Reset-Test
        Set-PlanningSprintFixture -Start ''
        Assert-Throws { Get-AzDoSprintCapacity } -Like '*has no start and finish dates*'
        Assert-Equal 0 @(Get-Requests $Server -Pattern '/capacities').Count
    }
}

Describe 'Sprint summaries' {
    It 'keeps fractional estimates rather than rounding each item before summing' {
        Reset-Test
        Set-PlanningSprintFixture -Items @(
            @{ id = 1; fields = @{ 'System.State' = 'Active'; 'Microsoft.VSTS.Scheduling.Effort' = 0.004 } },
            @{ id = 2; fields = @{ 'System.State' = 'Active'; 'Microsoft.VSTS.Scheduling.Effort' = 0.004 } }
        )
        Assert-Equal 0.008 (Get-AzDoSprint).total.effort
    }

    It 'orders states and totals effort and remaining work without dropping unrecognized states' {
        Reset-Test
        Set-PlanningSprintFixture -Items @(
            @{ id = 1; fields = @{ 'System.State' = 'Done'; 'Microsoft.VSTS.Scheduling.Effort' = 3 } },
            @{ id = 2; fields = @{ 'System.State' = 'Blocked'; 'Microsoft.VSTS.Scheduling.RemainingWork' = 1 } },
            @{ id = 3; fields = @{ 'System.State' = 'Active'; 'Microsoft.VSTS.Scheduling.RemainingWork' = 2.5; 'Microsoft.VSTS.Scheduling.StoryPoints' = 5 } },
            @{ id = 4; fields = @{ 'System.State' = 'Active'; 'Microsoft.VSTS.Scheduling.RemainingWork' = 1 } },
            @{ id = 5; fields = @{} }
        )
        $sprint = Get-AzDoSprint
        Assert-Equal 'proj Team|Sprint 9|2099-03-02|2099-03-13' (@($sprint.team, $sprint.iteration.name, $sprint.iteration.startDate, $sprint.iteration.finishDate) -join '|')
        Assert-Equal '3,4,1,2,5' (($sprint.workItems | ForEach-Object id) -join ',')
        Assert-Equal 'Active:2:5:3.5|Done:1:3:0|Blocked:1:0:1|Unknown:1:0:0' (($sprint.states | ForEach-Object { "$($_.state):$($_.items):$($_.effort):$($_.remainingWork)" }) -join '|')
        Assert-Equal '5:8:4.5' ("$($sprint.total.items):$($sprint.total.effort):$($sprint.total.remainingWork)")
        Add-Route $Server -Pattern '/Web/_apis/work/teamsettings/iterations\?' -Body @{ value = @() }
        Assert-Throws { Get-AzDoSprint -Team Web } -Like "*Team 'Web' has no current iteration*"
    }
}

Describe 'Project area and iteration paths' {
    It 'normalizes absolute and logical paths without confusing an area named Area with the root' {
        Reset-Test
        Add-Route $Server -Pattern '/classificationnodes/areas' -Body @{ id = 1 }
        Get-AzDoAreaTree | Out-Null
        Get-AzDoAreaTree -Path 'proj\Team A' -Depth 3 | Out-Null
        Get-AzDoArea -Path '\proj\Area\Team A\Svc' | Out-Null
        Get-AzDoArea -Path 'Area/Team A' | Out-Null
        $requests = @(Get-Requests $Server)
        Assert-True ($requests[0].PathAndQuery.Contains('$depth=1'))
        Assert-True ($requests[1].PathAndQuery.Contains('$depth=3'))
        Assert-Equal '/org/proj/_apis/wit/classificationnodes/areas/Team A/Svc' $requests[2].Path
        Assert-Equal '/org/proj/_apis/wit/classificationnodes/areas/Area/Team A' $requests[3].Path
        Assert-True ($requests[1].RawUrl.Contains('Team%20A'))
    }

}

Describe 'Team areas and iterations' {
        It 'preserves existing areas and default settings while editing a single assignment' {
            Reset-Test
            Add-Route $Server -Pattern '/Web/_apis/work/teamsettings/teamfieldvalues\?' -Body @{ defaultValue = 'proj\Web'; values = @(
                @{ value = 'proj\Web'; includeChildren = $true }, @{ value = 'proj\Shared'; includeChildren = $false }
            ) }
            Add-Route $Server -Method PATCH -Pattern '/Web/_apis/work/teamsettings/teamfieldvalues\?' -Body @{ defaultValue = 'proj\Web'; values = @() }
            Assert-True (Get-AzDoTeamArea -Team Web).areas[0].isDefault
            Add-AzDoTeamArea -Team Web -Path '\proj\Area\Mobile' -IncludeSubAreas -SetAsDefault | Out-Null
            $body = Get-RequestJson (Get-Requests $Server -Method PATCH)[0]
            Assert-Equal 'proj\Mobile' $body.defaultValue
            Assert-Equal 3 @($body.values).Count
            Update-AzDoTeamArea -Team Web -Path 'proj\Shared' -IncludeSubAreas $true | Out-Null
            $body = Get-RequestJson (Get-Requests $Server -Method PATCH)[1]
            Assert-Equal 'proj\Web' $body.defaultValue
            Assert-True $body.values[1].includeChildren
            Remove-AzDoTeamArea -Team Web -Path 'proj\Shared' | Out-Null
            Assert-Throws { Remove-AzDoTeamArea -Team Web -Path 'proj\Web' } -Like '*default area*'
            Assert-Throws { Add-AzDoTeamArea -Team Web -Path 'PROJ\shared' } -Like '*already one*'
            Assert-Throws { Update-AzDoTeamArea -Team Web -Path 'proj\Shared' } -Like '*Nothing to update*'
            Assert-Equal 3 @(Get-Requests $Server -Method PATCH).Count
        }

        It 'resolves iteration paths to GUIDs and rejects missing or conflicting selectors' {
            Reset-Test
            $guid = '0f8fad5b-d9cb-469f-a165-70867728950e'
            Add-Route $Server -Pattern '/Web/_apis/work/teamsettings/iterations\?' -Body @{ value = @(@{ id = $guid; name = 'S1' }) }
            Add-Route $Server -Pattern '/classificationnodes/iterations/S1\?' -Body @{ identifier = $guid }
            Add-Route $Server -Method POST -Pattern '/Web/_apis/work/teamsettings/iterations\?' -Body @{ id = $guid }
            Add-Route $Server -Method DELETE -Pattern '/Web/_apis/work/teamsettings/iterations/' -Status 204
            Assert-Equal 'S1' @(Get-AzDoTeamIteration -Team Web -Timeframe current)[0].name
            Assert-Equal $guid (Add-AzDoTeamIteration -Team Web -Path 'proj\S1').id
            Assert-True (Remove-AzDoTeamIteration -Team Web -Id $guid).removed
            Assert-Throws { Add-AzDoTeamIteration -Team Web } -Like '*Provide exactly one*'
            Assert-Throws { Add-AzDoTeamIteration -Team Web -Id x -Path y } -Like '*Provide exactly one*'
            Assert-Throws { Add-AzDoTeamIteration -Team Web -Id nope } -Like '*not an iteration ID*'
        }

        It 'deduplicates work item relations without changing their order' {
            Reset-Test
            $guid = '0f8fad5b-d9cb-469f-a165-70867728950e'
            Add-Route $Server -Pattern "/iterations/$guid/workitems\?" -Body @{ workItemRelations = @(
                @{ target = @{ id = 2 } }, @{ target = @{ id = 3 } }, @{ target = @{ id = 2 } }
            ) }
            Add-Route $Server -Pattern '/wit/workitems\?' -Body @{ value = @(@{ id = 3; fields = @{ 'System.Title' = 'B' } }, @{ id = 2; fields = @{ 'System.Title' = 'A' } }) }
            Assert-Equal 'A,B' ((Get-AzDoTeamIterationWorkItem -Team Web -Id $guid | ForEach-Object Title) -join ',')
            Assert-True ((Get-Requests $Server -Pattern '/wit/workitems\?')[0].PathAndQuery.Contains('ids=2,3'))
        }

        It 'sets only the requested default or backlog iteration field' {
            Reset-Test
            $guid = '0f8fad5b-d9cb-469f-a165-70867728950e'
            Add-Route $Server -Pattern '/Web/_apis/work/teamsettings\?' -Body @{ defaultIterationMacro = '@currentIteration'; backlogIteration = @{ id = $guid } }
            Add-Route $Server -Method PATCH -Pattern '/Web/_apis/work/teamsettings\?' -Body @{ defaultIteration = @{ id = $guid }; backlogIteration = @{ id = $guid } }
            Assert-Equal '@currentIteration' (Get-AzDoTeamDefaultIteration -Team Web).defaultIterationMacro
            Assert-Equal $guid (Get-AzDoTeamBacklogIteration -Team Web).backlogIteration.id
            Set-AzDoTeamDefaultIteration -Team Web -DefaultIterationMacro '@currentIteration' | Out-Null
            Set-AzDoTeamDefaultIteration -Team Web -Id $guid | Out-Null
            Set-AzDoTeamBacklogIteration -Team Web -Id $guid | Out-Null
            $bodies = @(Get-Requests $Server -Method PATCH | ForEach-Object { (Get-RequestJson $_ | ConvertTo-Json -Compress) })
            Assert-Equal ('{"defaultIterationMacro":"@currentIteration"}|{"defaultIteration":"' + $guid + '"}|{"backlogIteration":"' + $guid + '"}') ($bodies -join '|')
            Assert-Throws { Set-AzDoTeamDefaultIteration -Team Web -Id $guid -DefaultIterationMacro x } -Like '*Provide exactly one*'
        }
    }

Describe 'Project path writes' {
    It 'creates renames moves and deletes nodes while refusing root deletion' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/classificationnodes/areas' -Body @{ id = 9 }
        Add-Route $Server -Method PATCH -Pattern '/classificationnodes/areas' -Body @{ id = 9; name = 'Services' }
        Add-Route $Server -Method DELETE -Pattern '/classificationnodes/areas' -Status 204
        Assert-Equal 9 (New-AzDoArea -Name Svc -Path 'proj\Team A').id
        Assert-Equal 'Services' (Update-AzDoArea -Path 'proj\Team A\Svc' -Name Services -ChildId 12).name
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[1]
        Assert-Equal 12 $body.id
        Assert-Equal 'area' $body.structureType
        Assert-True (Remove-AzDoArea -Path 'proj\Team A\Svc' -ReclassifyId 4).deleted
        Assert-True ((Get-Requests $Server -Method DELETE)[0].PathAndQuery.Contains('$reclassifyId=4'))
        Assert-Throws { Remove-AzDoArea -Path proj } -Like '*root area*cannot be deleted*'
        Assert-Throws { Update-AzDoArea -Path 'proj\Team A' } -Like '*Nothing to update*'
    }

    It 'validates paired sprint dates before requests and omits unrequested names on schedule changes' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '/classificationnodes/iterations' -Body @{ id = 5; identifier = 'g5' }
        Add-Route $Server -Method PATCH -Pattern '/classificationnodes/iterations' -Body @{ id = 5 }
        New-AzDoIteration -Name 'Sprint 10' -StartDate 2099-04-01 -FinishDate 2099-04-14 | Out-Null
        Assert-True ((Get-Requests $Server -Method POST)[0].Body.Contains('"startDate":"2099-04-01T00:00:00Z"'))
        Update-AzDoIteration -Path 'proj\Sprint 10' -StartDate 2099-04-02 -FinishDate 2099-04-15 | Out-Null
        Assert-True ($null -eq (Get-RequestJson (Get-Requests $Server -Method PATCH)[0]).PSObject.Properties['name'])
        $before = @(Get-Requests $Server).Count
        Assert-Throws { New-AzDoIteration -Name S -StartDate 2099-04-01 } -Like '*must be given together*'
        Assert-Throws { New-AzDoIteration -Name S -StartDate 2099-04-31 -FinishDate 2099-05-01 } -Like '*not a date*'
        Assert-Throws { Update-AzDoIteration -Path S -StartDate 2099-05-02 -FinishDate 2099-05-01 } -Like '*after the finish date*'
        Assert-Equal $before @(Get-Requests $Server).Count
    }
}
