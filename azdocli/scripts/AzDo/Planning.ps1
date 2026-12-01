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
