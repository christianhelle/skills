Describe 'Projects' {
    $processes = @{ count = 2; value = @(
            @{ id = 'adcc42ab-9882-485e-a3ed-7678f01f66bc'; name = 'Agile'; isDefault = $true; description = 'Agile process' },
            @{ id = '6b724908-ef14-45cf-84f8-768b5384da45'; name = 'Scrum'; isDefault = $false }
        ) }

    function Mock-StartProcess {
        $global:AzDoTestOpened = New-Object System.Collections.ArrayList
        function global:Start-Process { param($FilePath) [void]$global:AzDoTestOpened.Add($FilePath) }
    }
    function Remove-StartProcessMock {
        Remove-Item -Path Function:\Start-Process -ErrorAction SilentlyContinue
    }

    It 'lists every organization project across continuation pages' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects\?api-version=7\.1$' -Headers @{ 'x-ms-continuationtoken' = '2' } -Body @{ value = @(@{ id = 'p1'; name = 'One'; state = 'wellFormed'; visibility = 'private' }) }
        Add-Route $Server -Pattern '^/org/_apis/projects\?continuationToken=2' -Body @{ value = @(@{ id = 'p2'; name = 'Two' }) }
        $result = @(Get-AzDoProject)
        Assert-Equal 2 $result.Count
        Assert-Equal 'Two' $result[1].name
    }

    It 'shows one project by name and opens its web URL on request' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects/My Project\?' -Body @{ id = 'p1'; name = 'My Project'; state = 'wellFormed' }
        $p = Get-AzDoProject -Project 'My Project'
        Assert-Equal 'p1' $p.id
        Mock-StartProcess
        try { $url = Get-AzDoProject -Project 'My Project' -Web } finally { Remove-StartProcessMock }
        Assert-Equal "$($Server.BaseUrl)/org/My%20Project" $url
        Assert-Equal $url $global:AzDoTestOpened[0]
    }

    It 'lists teams of the default project with mine and top filters' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects/proj/teams' -Body @{ value = @(@{ id = 't1'; name = 'Team A' }) }
        $teams = @(Get-AzDoProjectTeam -Mine -Top 10)
        Assert-Equal 'Team A' $teams[0].name
        $q = (Get-Requests $Server -Pattern 'teams')[0].PathAndQuery
        Assert-True ($q -match '\$mine=true') "query was $q"
        Assert-True ($q -match '\$top=10') "query was $q"
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects/Other/teams' -Body @{ value = @() }
        Assert-Equal 0 @(Get-AzDoProjectTeam -Project Other).Count
        Assert-True ((Get-Requests $Server -Pattern 'teams')[0].PathAndQuery -notmatch 'mine|top')
    }

    It 'lists team members with the administrator indicator' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects/proj/teams/My Team/members' -Body @{ value = @(
                @{ isTeamAdmin = $true; identity = @{ id = 'u1'; displayName = 'Ada'; uniqueName = 'ada@x.com' } },
                @{ identity = @{ id = 'u2'; displayName = 'Bob'; uniqueName = 'bob@x.com' } }
            ) }
        $m = @(Get-AzDoProjectTeamMember -Team 'My Team' -Top 5)
        Assert-Equal 2 $m.Count
        Assert-Equal 'Ada' $m[0].DisplayName
        Assert-Equal $true $m[0].IsTeamAdmin
        Assert-Equal $false $m[1].IsTeamAdmin
        Assert-Equal 'bob@x.com' $m[1].UniqueName
        Assert-True ((Get-Requests $Server -Pattern 'members')[0].PathAndQuery -match '\$top=5')
    }

    It 'lists process templates' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/process/processes' -Body $processes
        $p = @(Get-AzDoProcess)
        Assert-Equal 'Agile' $p[0].name
        Assert-Equal $true $p[0].isDefault
    }

    It 'creates a project with git, private and the default process by default' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/process/processes' -Body $processes
        Add-Route $Server -Method POST -Pattern '^/org/_apis/projects\?' -Status 202 -Body @{ id = 'op1'; status = 'queued' }
        $op = New-AzDoProject -Name 'NewProject'
        Assert-Equal 'op1' $op.id
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'NewProject' $body.name
        Assert-Equal 'private' $body.visibility
        Assert-Equal 'Git' $body.capabilities.versioncontrol.sourceControlType
        Assert-Equal 'adcc42ab-9882-485e-a3ed-7678f01f66bc' $body.capabilities.processTemplate.templateTypeId
        Assert-True (-not $body.PSObject.Properties['description']) 'description must be omitted'
    }

    It 'creates a project with an explicit process name, tfvc, public and description' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/process/processes' -Body $processes
        Add-Route $Server -Method POST -Pattern '^/org/_apis/projects\?' -Status 202 -Body @{ id = 'op1'; status = 'queued' }
        New-AzDoProject -Name 'P' -Description 'Desc' -SourceControl tfvc -Visibility public -Process 'scrum' | Out-Null
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'Tfvc' $body.capabilities.versioncontrol.sourceControlType
        Assert-Equal 'public' $body.visibility
        Assert-Equal 'Desc' $body.description
        Assert-Equal '6b724908-ef14-45cf-84f8-768b5384da45' $body.capabilities.processTemplate.templateTypeId
    }

    It 'rejects an unknown process or visibility without creating anything' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/process/processes' -Body $processes
        Assert-Throws { New-AzDoProject -Name 'P' -Process 'CMMI' } -Like "*Process 'CMMI' not found. Available processes: Agile, Scrum*"
        Assert-Throws { New-AzDoProject -Name 'P' -Visibility 'secret' } -Like '*Visibility*'
        Assert-Equal 0 @(Get-Requests $Server -Method POST).Count
    }

    It 'waits for a created project to be well formed before opening it' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/process/processes' -Body $processes
        Add-Route $Server -Method POST -Pattern '^/org/_apis/projects\?' -Status 202 -Body @{ id = 'op1'; status = 'queued' }
        Add-Route $Server -Pattern '^/org/_apis/projects/NewProject\?' -Body @{ id = 'p9'; name = 'NewProject'; state = 'wellFormed' }
        Mock-StartProcess
        try { $op = New-AzDoProject -Name 'NewProject' -Web } finally { Remove-StartProcessMock }
        Assert-Equal 'op1' $op.id
        Assert-Equal "$($Server.BaseUrl)/org/NewProject" $global:AzDoTestOpened[0]
    }

    It 'requires confirmation before deleting a project, then deletes by resolved ID' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/projects/Doomed\?' -Body @{ id = 'aaaaaaaa-0000-0000-0000-000000000001'; name = 'Doomed' }
        Add-Route $Server -Method DELETE -Pattern '^/org/_apis/projects/aaaaaaaa-0000-0000-0000-000000000001\?' -Status 202 -Body @{ id = 'op2'; status = 'queued' }
        Assert-Throws { Remove-AzDoProject -Id 'Doomed' } -Like "*Confirmation required*Doomed*"
        Assert-Equal 0 @(Get-Requests $Server -Method DELETE).Count
        $op = Remove-AzDoProject -Id 'Doomed' -Yes
        Assert-Equal 'op2' $op.id
        Assert-Equal 1 @(Get-Requests $Server -Method DELETE).Count
    }
}
