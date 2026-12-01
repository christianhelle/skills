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
