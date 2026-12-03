# Projects: team projects, teams, team members and process templates (azdocli projects ...).

function Open-ProjectsUrlInternal {
    param([string] $Url)
    Start-Process -FilePath $Url
    $Url
}

function Get-ProjectsWebUrlInternal {
    param([string] $Name)
    (Get-AzDoContext).Organization + '/' + (ConvertTo-AzDoSegment $Name)
}

function Get-ProjectsProjectInternal {
    param([string] $Project)
    Invoke-AzDoRequest -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $Project))
}

function Get-AzDoProject {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects list / azdocli projects show
    .DESCRIPTION
    Without -Project, lists every team project in the organization (all continuation pages).
    With -Project (name or ID), returns that project. -Web opens it in the browser and returns the URL.
    .EXAMPLE
    Get-AzDoProject
    .EXAMPLE
    Get-AzDoProject -Project MyProject -Web
    #>
    [CmdletBinding(DefaultParameterSetName = 'List')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Show', Position = 0)] [string] $Project,
        [Parameter(ParameterSetName = 'Show')] [Alias('Open')] [switch] $Web
    )
    if ($PSCmdlet.ParameterSetName -eq 'List') {
        return Invoke-AzDoPagedRequest -Path '_apis/projects'
    }
    if (-not $Project.Trim()) { throw 'Project name or ID is required.' }
    $p = Get-ProjectsProjectInternal $Project
    if ($Web) { return Open-ProjectsUrlInternal (Get-ProjectsWebUrlInternal $p.name) }
    $p
}

function Get-AzDoProjectTeam {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects teams
    .DESCRIPTION
    Lists the teams of a project (default project when -Project is omitted). -Mine limits to teams you belong to.
    .EXAMPLE
    Get-AzDoProjectTeam -Mine -Top 10
    #>
    [CmdletBinding()]
    param(
        [string] $Project,
        [switch] $Mine,
        [ValidateRange(1, [int]::MaxValue)] [int] $Top
    )
    $proj = Resolve-AzDoProject $Project
    $q = [ordered]@{}
    if ($Mine) { $q['$mine'] = $true }
    if ($PSBoundParameters.ContainsKey('Top')) { $q['$top'] = $Top }
    $data = Invoke-AzDoRequest -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $proj) + '/teams') -Query $q
    if ($null -ne $data -and $data.PSObject.Properties['value']) { $data.value }
}

function Get-AzDoProjectTeamMember {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects members
    .DESCRIPTION
    Lists the members of a team (name or ID). IsTeamAdmin marks team administrators.
    .EXAMPLE
    Get-AzDoProjectTeamMember -Team 'MyProject Team'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Team,
        [string] $Project,
        [ValidateRange(1, [int]::MaxValue)] [int] $Top
    )
    $proj = Resolve-AzDoProject $Project
    $q = [ordered]@{}
    if ($PSBoundParameters.ContainsKey('Top')) { $q['$top'] = $Top }
    $path = '_apis/projects/' + (ConvertTo-AzDoSegment $proj) + '/teams/' + (ConvertTo-AzDoSegment $Team) + '/members'
    $data = Invoke-AzDoRequest -Path $path -Query $q
    if ($null -eq $data -or -not $data.PSObject.Properties['value']) { return }
    foreach ($m in @($data.value)) {
        $identity = $m.identity
        $name = $null; $unique = $null; $id = $null
        if ($identity) { $name = $identity.displayName; $unique = $identity.uniqueName; $id = $identity.id }
        [pscustomobject]@{
            DisplayName = $name
            UniqueName  = $unique
            Id          = $id
            IsTeamAdmin = ($m.PSObject.Properties['isTeamAdmin'] -and $m.isTeamAdmin -eq $true)
            Identity    = $identity
        }
    }
}

function Get-AzDoProcess {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects processes
    .DESCRIPTION
    Lists the process templates of the organization. Use a name or ID with New-AzDoProject -Process.
    .EXAMPLE
    Get-AzDoProcess | Select-Object name, id, isDefault
    #>
    [CmdletBinding()]
    param()
    $data = Invoke-AzDoRequest -Path '_apis/process/processes'
    if ($null -ne $data -and $data.PSObject.Properties['value']) { $data.value }
}

function Resolve-ProjectsProcessIdInternal {
    param([string] $Process)
    $processes = @(Get-AzDoProcess)
    $org = (Get-AzDoContext).Organization
    if ($processes.Count -eq 0) { throw "No process templates found in organization '$org'" }
    if ($Process) {
        foreach ($p in $processes) { if ($p.id -and $p.id -eq $Process) { return $p.id } }
        foreach ($p in $processes) { if ($p.name -and $p.id -and $p.name -eq $Process) { return $p.id } }
        $names = @($processes | Where-Object { $_.name } | ForEach-Object { $_.name })
        $available = '<none>'
        if ($names.Count -gt 0) { $available = $names -join ', ' }
        throw "Process '$Process' not found. Available processes: $available"
    }
    foreach ($p in $processes) { if ($p.isDefault -eq $true -and $p.id) { return $p.id } }
    foreach ($p in $processes) { if ($p.id) { return $p.id } }
    throw 'No valid process template IDs found'
}

function Wait-ProjectsReadyInternal {
    param([string] $Name, [int] $Retries = 30, [int] $IntervalSeconds = 2)
    $lastError = $null
    for ($i = 0; $i -lt $Retries; $i++) {
        try {
            $p = Get-ProjectsProjectInternal $Name
            if ($p.state -eq 'wellFormed') { return $p }
        } catch { $lastError = $_.Exception.Message }
        Write-Verbose "Waiting for project '$Name' to be ready..."
        Start-Sleep -Seconds $IntervalSeconds
    }
    if ($lastError) { throw "Project '$Name' was created, but is not ready yet: $lastError" }
    throw "Project '$Name' was created, but is not ready yet. Try again with Get-AzDoProject -Project '$Name'"
}

function New-AzDoProject {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects create
    .DESCRIPTION
    Queues creation of a team project and returns the operation reference (id, status, url).
    Defaults: -SourceControl git, -Visibility private, the organization's default process.
    -Web waits (up to about a minute) until the project is well formed, then opens it in the browser.
    .EXAMPLE
    New-AzDoProject -Name NewProject -Description 'My new project'
    .EXAMPLE
    New-AzDoProject -Name NewProject -SourceControl git -Visibility private -Process Scrum -Web
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [string] $Description,
        [ValidateSet('git', 'tfvc')] [string] $SourceControl = 'git',
        [ValidateSet('private', 'public')] [string] $Visibility = 'private',
        [string] $Process,
        [Alias('Open')] [switch] $Web
    )
    if (-not $Name.Trim()) { throw 'Project name is required.' }
    $processId = Resolve-ProjectsProcessIdInternal $Process
    $scm = 'Git'
    if ($SourceControl -eq 'tfvc') { $scm = 'Tfvc' }
    $body = [ordered]@{ name = $Name }
    if ($PSBoundParameters.ContainsKey('Description') -and $null -ne $Description) { $body.description = $Description }
    $body.visibility = $Visibility.ToLowerInvariant()
    $body.capabilities = [ordered]@{
        versioncontrol  = @{ sourceControlType = $scm }
        processTemplate = @{ templateTypeId = $processId }
    }
    $operation = Invoke-AzDoRequest -Method POST -Path '_apis/projects' -Body $body
    Write-Verbose "Project creation queued (operation $($operation.id), status $($operation.status))."
    if ($Web) {
        $ready = Wait-ProjectsReadyInternal $Name
        [void](Open-ProjectsUrlInternal (Get-ProjectsWebUrlInternal $ready.name))
    }
    $operation
}

function Remove-AzDoProject {
    <#
    .SYNOPSIS
    Equivalent of: azdocli projects delete
    .DESCRIPTION
    Queues deletion of a team project and returns the operation reference. Refuses without -Yes.
    -Id is the project GUID (a name also resolves); get it with Get-AzDoProject -Project <name>.
    .EXAMPLE
    Remove-AzDoProject -Id 00000000-0000-0000-0000-000000000000 -Yes
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Id,
        [switch] $Yes
    )
    $project = Get-ProjectsProjectInternal $Id
    $projectId = $Id
    if ($project.id) { $projectId = [string]$project.id }
    Assert-AzDoConfirmed -Yes:$Yes -Action "delete project '$($project.name)' ($projectId)"
    $operation = Invoke-AzDoRequest -Method DELETE -Path ('_apis/projects/' + (ConvertTo-AzDoSegment $projectId))
    Write-Verbose "Project delete queued (operation $($operation.id))."
    $operation
}
