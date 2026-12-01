function Get-PlanningNodeSegmentsInternal {
    param([string] $Project, [string] $Path, [string] $Root)
    if (-not $Path) { return }
    $segments = @($Path.Split([char[]]@('\', '/')) | Where-Object { $_ })
    if ($segments.Count -and $segments[0] -eq $Project) {
        $segments = @($segments | Select-Object -Skip 1)
        if (($Path.StartsWith('\') -or $Path.StartsWith('/')) -and $segments.Count -and $segments[0] -eq $Root) {
            $segments = @($segments | Select-Object -Skip 1)
        }
    }
    $segments
}

function Get-PlanningLogicalPathInternal {
    param([string] $Project, [string] $Path, [string] $Root)
    (@($Project) + @(Get-PlanningNodeSegmentsInternal $Project $Path $Root)) -join '\'
}

function ConvertTo-PlanningDateInternal {
    param([string] $Value)
    $date = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($Value, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date)) {
        throw "'$Value' is not a date in the form YYYY-MM-DD"
    }
    $date
}

function Format-PlanningApiDateInternal {
    param([datetime] $Date)
    $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + 'T00:00:00Z'
}

function Invoke-PlanningNodeInternal {
    param(
        [string] $Kind, [string] $Action, [string] $Project, [string] $Path, [string] $Name,
        [int] $ChildId, [int] $ReclassifyId, [int] $Depth = 1, [string] $StartDate, [string] $FinishDate
    )
    $proj = Resolve-AzDoProject $Project
    $segments = @(Get-PlanningNodeSegmentsInternal $proj $Path $Kind)
    $route = (ConvertTo-AzDoSegment $proj) + "/_apis/wit/classificationnodes/$($Kind)s"
    foreach ($segment in $segments) { $route += '/' + (ConvertTo-AzDoSegment $segment) }
    $dates = $null
    if ($PSBoundParameters.ContainsKey('StartDate') -xor $PSBoundParameters.ContainsKey('FinishDate')) { throw '-StartDate and -FinishDate must be given together' }
    if ($PSBoundParameters.ContainsKey('StartDate')) {
        $start = ConvertTo-PlanningDateInternal $StartDate
        $finish = ConvertTo-PlanningDateInternal $FinishDate
        if ($start -gt $finish) { throw "The start date $StartDate is after the finish date $FinishDate" }
        $dates = @{ startDate = Format-PlanningApiDateInternal $start; finishDate = Format-PlanningApiDateInternal $finish }
    }
    $query = @{}
    if ($Action -eq 'list') { $query['$depth'] = $Depth }
    if ($Action -in @('show','list')) { return Invoke-AzDoRequest -Path $route -Query $query }
    if ($PSBoundParameters.ContainsKey('Name') -and -not $Name.Trim()) { throw '-Name cannot be empty' }
    if ($Action -eq 'delete') {
        if (-not $segments.Count) { throw "The root $Kind of project '$proj' cannot be deleted" }
        if ($PSBoundParameters.ContainsKey('ReclassifyId')) { $query['$reclassifyId'] = $ReclassifyId }
        Invoke-AzDoRequest -Method DELETE -Path $route -Query $query | Out-Null
        return [pscustomobject]@{ path = Get-PlanningLogicalPathInternal $proj $Path $Kind; deleted = $true }
    }
    $body = @{ structureType = $Kind }
    if ($PSBoundParameters.ContainsKey('Name')) { $body.name = $Name }
    if ($dates) { $body.attributes = $dates }
    if ($Action -eq 'create') { return Invoke-AzDoRequest -Method POST -Path $route -Body $body }
    if (-not $ChildId -and -not $body.ContainsKey('name') -and -not $dates) { throw 'Nothing to update: pass -Name, -ChildId or paired iteration dates' }
    if ($ChildId) { Invoke-AzDoRequest -Method POST -Path $route -Body @{ id = $ChildId; structureType = $Kind } | Out-Null }
    if ($body.ContainsKey('name') -or $dates) { return Invoke-AzDoRequest -Method PATCH -Path $route -Body $body }
    Invoke-AzDoRequest -Path $route
}

function Get-AzDoAreaTree {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area project list
    #>
    [CmdletBinding()]
    param([string] $Path, [ValidateRange(0, 2147483647)] [int] $Depth = 1, [string] $Project)
    Invoke-PlanningNodeInternal -Kind area -Action list @PSBoundParameters
}

function Get-AzDoArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area project show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [string] $Project)
    Invoke-PlanningNodeInternal -Kind area -Action show @PSBoundParameters
}

function New-AzDoArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area project create
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Name, [string] $Path, [string] $Project)
    Invoke-PlanningNodeInternal -Kind area -Action create @PSBoundParameters
}

function Update-AzDoArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area project update
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [string] $Name, [ValidateRange(1, 2147483647)] [int] $ChildId, [string] $Project)
    Invoke-PlanningNodeInternal -Kind area -Action update @PSBoundParameters
}

function Remove-AzDoArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area project delete
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [ValidateRange(1, 2147483647)] [int] $ReclassifyId, [string] $Project)
    Invoke-PlanningNodeInternal -Kind area -Action delete @PSBoundParameters
}

function Get-AzDoIterationTree {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration project list
    #>
    [CmdletBinding()]
    param([string] $Path, [ValidateRange(0, 2147483647)] [int] $Depth = 1, [string] $Project)
    Invoke-PlanningNodeInternal -Kind iteration -Action list @PSBoundParameters
}

function Get-AzDoIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration project show
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [string] $Project)
    Invoke-PlanningNodeInternal -Kind iteration -Action show @PSBoundParameters
}

function New-AzDoIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration project create
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Name, [string] $Path, [string] $StartDate, [string] $FinishDate, [string] $Project)
    Invoke-PlanningNodeInternal -Kind iteration -Action create @PSBoundParameters
}

function Update-AzDoIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration project update
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [string] $Name, [ValidateRange(1, 2147483647)] [int] $ChildId, [string] $StartDate, [string] $FinishDate, [string] $Project)
    Invoke-PlanningNodeInternal -Kind iteration -Action update @PSBoundParameters
}

function Remove-AzDoIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration project delete
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path, [ValidateRange(1, 2147483647)] [int] $ReclassifyId, [string] $Project)
    Invoke-PlanningNodeInternal -Kind iteration -Action delete @PSBoundParameters
}

function ConvertTo-PlanningTeamAreasInternal {
    param([string] $Team, $Settings)
    [pscustomobject]@{
        team = $Team; defaultArea = $Settings.defaultValue
        areas = @($Settings.values | Where-Object { $_ } | ForEach-Object {
            [pscustomobject]@{ path = $_.value; includeSubAreas = [bool]$_.includeChildren; isDefault = ($_.value -eq $Settings.defaultValue) }
        })
    }
}

function Get-AzDoTeamArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area team list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Project)
    $settings = Invoke-AzDoRequest -Path (Get-BoardsTeamPathInternal (Resolve-AzDoProject $Project) $Team '/_apis/work/teamsettings/teamfieldvalues')
    ConvertTo-PlanningTeamAreasInternal $Team $settings
}

function Edit-PlanningTeamAreaInternal {
    param([string] $Action, [string] $Team, [string] $Path, [string] $Project, [Nullable[bool]] $IncludeSubAreas, [switch] $SetAsDefault)
    if ($Action -eq 'update' -and $null -eq $IncludeSubAreas -and -not $SetAsDefault) { throw 'Nothing to update: pass -IncludeSubAreas or -SetAsDefault' }
    $proj = Resolve-AzDoProject $Project
    $logical = Get-PlanningLogicalPathInternal $proj $Path Area
    $route = Get-BoardsTeamPathInternal $proj $Team '/_apis/work/teamsettings/teamfieldvalues'
    $settings = Invoke-AzDoRequest -Path $route
    $values = @($settings.values | Where-Object { $_ })
    $found = @($values | Where-Object { $_.value -eq $logical })
    if ($Action -eq 'add') {
        if ($found.Count) { throw "'$logical' is already one of the team's areas" }
        $values += @{ value = $logical; includeChildren = [bool]$IncludeSubAreas }
    } else {
        if (-not $found.Count) { throw "'$logical' is not one of the team's areas" }
        if ($Action -eq 'remove') {
            if ($settings.defaultValue -eq $logical) { throw "'$logical' is the team's default area; make another area the default before removing it" }
            $values = @($values | Where-Object { $_.value -ne $logical })
        } elseif ($null -ne $IncludeSubAreas) { $found[0].includeChildren = [bool]$IncludeSubAreas }
    }
    $default = $settings.defaultValue
    if ($SetAsDefault) { $default = $logical }
    $body = @{ defaultValue = $default; values = @($values | ForEach-Object { @{ value = $_.value; includeChildren = [bool]$_.includeChildren } }) }
    ConvertTo-PlanningTeamAreasInternal $Team (Invoke-AzDoRequest -Method PATCH -Path $route -Body $body)
}

function Add-AzDoTeamArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area team add
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [Parameter(Mandatory)] [string] $Path, [switch] $IncludeSubAreas, [switch] $SetAsDefault, [string] $Project)
    Edit-PlanningTeamAreaInternal -Action add @PSBoundParameters
}

function Update-AzDoTeamArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area team update
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [Parameter(Mandatory)] [string] $Path, [Nullable[bool]] $IncludeSubAreas, [switch] $SetAsDefault, [string] $Project)
    Edit-PlanningTeamAreaInternal -Action update @PSBoundParameters
}

function Remove-AzDoTeamArea {
    <# .SYNOPSIS
    Equivalent of: azdocli boards area team remove
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [Parameter(Mandatory)] [string] $Path, [string] $Project)
    Edit-PlanningTeamAreaInternal -Action remove @PSBoundParameters
}

function Get-PlanningIterationItemsInternal {
    param([string] $Project, [string] $Team, [string] $IterationId)
    $relations = Invoke-AzDoRequest -Path (Get-BoardsTeamPathInternal $Project $Team "/_apis/work/teamsettings/iterations/$IterationId/workitems")
    $seen = @{}
    $ids = @(foreach ($relation in $relations.workItemRelations) {
        $id = [int]$relation.target.id
        if ($id -and -not $seen.ContainsKey($id)) { $seen[$id] = $true; $id }
    })
    $items = @{}
    Get-BoardsWorkItemBatchInternal $Project $ids | ForEach-Object { $items[[int]$_.id] = $_ }
    foreach ($id in $ids) {
        if (-not $items.ContainsKey($id)) { throw "Iteration work item $id is unavailable" }
        $items[$id]
    }
}

function Invoke-PlanningTeamIterationInternal {
    param([string] $Action, [string] $Team, [string] $Project, [string] $Id, [string] $Path, [string] $DefaultIterationMacro)
    $proj = Resolve-AzDoProject $Project
    $iterationId = $null
    if ($Action -notin @('show-default', 'show-backlog')) {
        $choices = @('Id', 'Path')
        if ($Action -eq 'set-default') { $choices += 'DefaultIterationMacro' }
        $selected = @($choices | Where-Object { $PSBoundParameters.ContainsKey($_) })
        if ($selected.Count -ne 1) { throw ('Provide exactly one of -' + ($choices -join ', -')) }
        if ($selected[0] -eq 'Path') { $Id = (Get-AzDoIteration -Path $Path -Project $proj).identifier }
        if ($selected[0] -ne 'DefaultIterationMacro') {
            $guid = [guid]::Empty
            if (-not [guid]::TryParse($Id, [ref]$guid)) { throw "'$Id' is not an iteration ID (GUID)" }
            $iterationId = $guid.ToString()
        }
    }
    $route = Get-BoardsTeamPathInternal $proj $Team '/_apis/work/teamsettings'
    switch ($Action) {
        add { return Invoke-AzDoRequest -Method POST -Path ($route + '/iterations') -Body @{ id = $iterationId } }
        remove {
            Invoke-AzDoRequest -Method DELETE -Path ($route + "/iterations/$iterationId") | Out-Null
            return [pscustomobject]@{ team = $Team; id = $iterationId; removed = $true }
        }
        workitems { Get-PlanningIterationItemsInternal $proj $Team $iterationId | ForEach-Object { ConvertTo-BoardsWorkItemInternal $_ }; return }
    }
    if ($Action.StartsWith('set-')) {
        $body = @{}
        if ($Action -eq 'set-backlog') { $body.backlogIteration = $iterationId }
        elseif ($selected[0] -eq 'DefaultIterationMacro') { $body.defaultIterationMacro = $DefaultIterationMacro }
        else { $body.defaultIteration = $iterationId }
        $settings = Invoke-AzDoRequest -Method PATCH -Path $route -Body $body
    } else { $settings = Invoke-AzDoRequest -Path $route }
    if ($Action.EndsWith('backlog')) { return [pscustomobject]@{ team = $Team; backlogIteration = $settings.backlogIteration } }
    [pscustomobject]@{ team = $Team; defaultIteration = $settings.defaultIteration; defaultIterationMacro = $settings.defaultIterationMacro }
}

function Get-AzDoTeamIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team list
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [ValidateSet('current')] [string] $Timeframe, [string] $Project)
    Get-BoardsTeamIterationsInternal (Resolve-AzDoProject $Project) $Team $Timeframe
}

function Add-AzDoTeamIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team add
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Id, [string] $Path, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action add @PSBoundParameters
}

function Remove-AzDoTeamIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team remove
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Id, [string] $Path, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action remove @PSBoundParameters
}

function Get-AzDoTeamIterationWorkItem {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team list-work-items
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Id, [string] $Path, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action workitems @PSBoundParameters
}

function Get-AzDoTeamDefaultIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team show-default-iteration
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action show-default @PSBoundParameters
}

function Set-AzDoTeamDefaultIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team set-default-iteration
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Id, [string] $Path, [string] $DefaultIterationMacro, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action set-default @PSBoundParameters
}

function Get-AzDoTeamBacklogIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team show-backlog-iteration
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action show-backlog @PSBoundParameters
}

function Set-AzDoTeamBacklogIteration {
    <# .SYNOPSIS
    Equivalent of: azdocli boards iteration team set-backlog-iteration
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Team, [string] $Id, [string] $Path, [string] $Project)
    Invoke-PlanningTeamIterationInternal -Action set-backlog @PSBoundParameters
}

function ConvertFrom-PlanningApiDateInternal {
    param($Value)
    if ($null -eq $Value -or [string]$Value -eq '') { return $null }
    if ($Value -is [datetime] -or $Value -is [datetimeoffset]) { return $Value.Date }
    [datetimeoffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture).Date
}

function ConvertTo-PlanningIterationInternal {
    param($Iteration)
    $start = ConvertFrom-PlanningApiDateInternal $Iteration.attributes.startDate
    $finish = ConvertFrom-PlanningApiDateInternal $Iteration.attributes.finishDate
    [pscustomobject]@{
        name = $Iteration.name; path = $Iteration.path
        startDate = $(if ($null -ne $start) { $start.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) })
        finishDate = $(if ($null -ne $finish) { $finish.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) })
    }
}

function Get-AzDoSprint {
    <# .SYNOPSIS
    Equivalent of: azdocli boards sprint show
    #>
    [CmdletBinding()]
    param([string] $Team, [string] $Project)
    $proj = Resolve-AzDoProject $Project
    $current = Get-BoardsCurrentIterationInternal $proj $Team
    $items = @(Get-PlanningIterationItemsInternal $proj $current.Team $current.Iteration.id | ForEach-Object { ConvertTo-BoardsWorkItemInternal $_ })
    $order = @('New', 'Proposed', 'To Do', 'Approved', 'Active', 'Committed', 'In Progress', 'Doing', 'Resolved', 'Done', 'Closed', 'Completed', 'Inactive', 'Removed')
    $indexed = for ($index = 0; $index -lt $items.Count; $index++) {
        $item = $items[$index]
        if (-not $item.State) { $item.State = 'Unknown' }
        $rank = 0
        while ($rank -lt $order.Count -and $order[$rank] -ne $item.State) { $rank++ }
        if ($rank -eq $order.Count) { $rank = 99 }
        [pscustomobject]@{ Rank = $rank; State = $item.State; Index = $index; Item = $item }
    }
    $sorted = @($indexed | Where-Object { $_ } | Sort-Object Rank, State, Index | ForEach-Object Item)
    $states = New-Object System.Collections.Generic.List[object]
    $total = [pscustomobject]@{ state = 'Total'; items = 0; effort = 0.0; remainingWork = 0.0 }
    foreach ($item in $sorted) {
        $summary = @($states | Where-Object { $_.state -eq $item.State } | Select-Object -First 1)
        if (-not $summary.Count) {
            $summary = @([pscustomobject]@{ state = $item.State; items = 0; effort = 0.0; remainingWork = 0.0 })
            $states.Add($summary[0])
        }
        foreach ($target in @($summary[0], $total)) {
            $target.items++
            $target.effort = [Math]::Round($target.effort + [double]$item.Effort, 2)
            $target.remainingWork = [Math]::Round($target.remainingWork + [double]$item.RemainingWork, 2)
        }
    }
    [pscustomobject]@{
        team = $current.Team; iteration = ConvertTo-PlanningIterationInternal $current.Iteration
        states = $states.ToArray(); total = $total; workItems = $sorted
    }
}
