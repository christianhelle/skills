Describe 'Connection and configuration' {
    It 'connects with a PAT using basic authentication and reports the signed-in user' {
        Clear-Fixture $Server
        Add-Route $Server -Pattern '^/org/_apis/connectionData' -Body @{ authenticatedUser = @{ id = 'abc'; providerDisplayName = 'Ada' } }
        $pat = ConvertTo-SecureString 'secret-pat' -AsPlainText -Force
        $result = Connect-AzDo -Organization "$($Server.BaseUrl)/org" -Pat $pat
        Assert-Equal 'Ada' $result.User
        $auth = (Get-Requests $Server -Pattern 'connectionData')[0].Headers['Authorization']
        $expected = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':secret-pat'))
        Assert-Equal $expected $auth
    }

    It 'rejects a PAT the service answers with a sign-in page' {
        Clear-Fixture $Server
        Add-Route $Server -Pattern '^/org/_apis/connectionData' -Status 203 -ContentType 'text/html' -Body '<html>sign in</html>'
        $pat = ConvertTo-SecureString 'bad' -AsPlainText -Force
        Assert-Throws { Connect-AzDo -Organization "$($Server.BaseUrl)/org" -Pat $pat } -Like '*authentication*'
    }

    It 'reads the PAT from AZURE_DEVOPS_EXT_PAT when none is given' {
        Clear-Fixture $Server
        Add-Route $Server -Pattern '^/org/_apis/connectionData' -Body @{ authenticatedUser = @{ id = 'abc'; providerDisplayName = 'Env' } }
        $env:AZURE_DEVOPS_EXT_PAT = 'env-pat'
        try { $result = Connect-AzDo -Organization "$($Server.BaseUrl)/org" } finally { Remove-Item Env:\AZURE_DEVOPS_EXT_PAT }
        Assert-Equal 'Env' $result.User
        $auth = (Get-Requests $Server -Pattern 'connectionData')[0].Headers['Authorization']
        Assert-True ($auth -eq 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':env-pat')))
    }

    It 'maps organization names and hosts to service-specific URLs' {
        Assert-Equal 'https://dev.azure.com/contoso' (Get-AzDoServiceUrl -Organization 'contoso')
        Assert-Equal 'https://vssps.dev.azure.com/contoso' (Get-AzDoServiceUrl -Organization 'https://dev.azure.com/contoso/' -Service vssps)
        Assert-Equal 'https://contoso.vsrm.visualstudio.com' (Get-AzDoServiceUrl -Organization 'https://contoso.visualstudio.com' -Service vsrm)
        Assert-Equal 'https://tfs.corp/tfs/DefaultCollection' (Get-AzDoServiceUrl -Organization 'https://tfs.corp/tfs/DefaultCollection' -Service vsaex)
    }

    It 'persists the default project and clears it on logout without touching azdocli files' {
        Reset-Test -Project 'Alpha'
        Assert-Equal 'Alpha' (Get-AzDoDefaultProject)
        $config = Get-Content (Join-Path $env:AZDO_PWSH_HOME 'config.json') -Raw
        Assert-True ($config -notmatch 'test-pat') 'PAT must never be written in plaintext'
        Disconnect-AzDo
        Assert-Equal $null (Get-AzDoDefaultProject)
        Assert-Throws { Get-AzDoContext } -Like '*Connect-AzDo*'
    }

    It 'keeps named profiles side by side' {
        Reset-Test -Project 'Alpha'
        Add-Route $Server -Pattern '^/other/_apis/connectionData' -Body @{ authenticatedUser = @{ id = 'x'; providerDisplayName = 'Other' } }
        $pat = ConvertTo-SecureString 'other-pat' -AsPlainText -Force
        Connect-AzDo -Organization "$($Server.BaseUrl)/other" -Pat $pat -Profile 'second' | Out-Null
        Assert-Equal "$($Server.BaseUrl)/org" (Get-AzDoContext).Organization
        Assert-Equal "$($Server.BaseUrl)/other" (Get-AzDoContext -Profile 'second').Organization
    }

    It 'stores a persisted PAT only in protected form' {
        if (-not (($PSVersionTable.PSVersion.Major -le 5) -or $IsWindows)) { return }
        Clear-Fixture $Server
        Add-Route $Server -Pattern '^/org/_apis/connectionData' -Body @{ authenticatedUser = @{ id = 'abc'; providerDisplayName = 'Ada' } }
        $pat = ConvertTo-SecureString 'persist-me' -AsPlainText -Force
        Connect-AzDo -Organization "$($Server.BaseUrl)/org" -Pat $pat -Profile 'saved' -Persist | Out-Null
        $config = Get-Content (Join-Path $env:AZDO_PWSH_HOME 'config.json') -Raw
        Assert-True ($config -notmatch 'persist-me')
        Assert-True ($config -match 'protectedPat')
        Disconnect-AzDo -Profile 'saved'
        Assert-True ((Get-Content (Join-Path $env:AZDO_PWSH_HOME 'config.json') -Raw) -notmatch 'protectedPat')
    }
}

Describe 'Transport' {
    It 'reports service failures with status and message but never the PAT' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/git/repositories' -Status 401 -Body @{ message = 'Access denied' }
        $err = $null
        try { Invoke-AzDoRequest -Path 'proj/_apis/git/repositories' } catch { $err = $_ }
        Assert-True ($err.Exception.Message -like '*401*Access denied*')
        Assert-True ($err.Exception.Message -notmatch 'test-pat')
        Assert-True ($err.Exception.Message -notmatch 'dGVzdC1wYXQ')
    }

    It 'follows continuation tokens and returns every page' {
        Reset-Test
        Add-Route $Server -Pattern 'items\?.*continuationToken=p2' -Body @{ value = @(@{ n = 3 }) }
        Add-Route $Server -Pattern 'items\?' -Times 1 -Headers @{ 'x-ms-continuationtoken' = 'p2' } -Body @{ value = @(@{ n = 1 }, @{ n = 2 }) }
        $items = @(Invoke-AzDoPagedRequest -Path 'proj/_apis/items')
        Assert-Equal 3 $items.Count
        Assert-Equal 3 $items[2].n
    }

    It 'redacts credentials echoed in a service error without hiding its cause' {
        Reset-Test
        $encoded = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':test-pat'))
        Add-Route $Server -Pattern 'echo-error' -Status 401 -Body @{ message = "Denied token test-pat; Authorization Basic $encoded" }
        $errorMessage = ''
        try { Invoke-AzDoRequest -Path 'echo-error' | Out-Null } catch { $errorMessage = $_.Exception.Message }
        Assert-True ($errorMessage -like '*401*Denied token*')
        Assert-True (-not $errorMessage.Contains('test-pat'))
        Assert-True (-not $errorMessage.Contains($encoded))
    }

    It 'adds api-version and encodes query values' {
        Reset-Test
        Add-Route $Server -Pattern 'search' -Body @{ ok = $true }
        Invoke-AzDoRequest -Path 'proj/_apis/search' -Query @{ name = 'a b&c' } | Out-Null
        $raw = (Get-Requests $Server -Pattern 'search')[0].RawUrl
        Assert-True ($raw -match 'api-version=7\.1') $raw
        Assert-True ($raw -match 'name=a%20b%26c') $raw
    }

    It 'keeps skip-paged reads on the selected source connection' {
        Reset-Test
        Add-Route $Server -Pattern '^/source/_apis/connectionData' -Body @{ authenticatedUser = @{ id = 'source'; providerDisplayName = 'Source' } }
        Connect-AzDo -Organization "$($Server.BaseUrl)/source" -Pat (ConvertTo-SecureString 'source-pat' -AsPlainText -Force) -Profile source | Out-Null
        Add-Route $Server -Pattern '^/source/_apis/items' -Body @{ value = @(@{ id = 8 }) }
        $items = @(Invoke-AzDoSkipPagedRequest -Path '_apis/items' -Session (Get-AzDoContext -Profile source).Session)
        Assert-Equal 8 $items[0].id
        $request = (Get-Requests $Server -Pattern '^/source/_apis/items')[0]
        Assert-Equal ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':source-pat'))) $request.Headers['Authorization']
        Assert-Equal "$($Server.BaseUrl)/org" (Get-AzDoContext).Organization
    }

    It 'refuses mutation redirects without following or replaying the write' {
        Reset-Test
        $other = Start-FixtureServer
        try {
            Add-Route $other -Pattern '^/target' -Body @{ success = $true }
            Add-Route $other -Method POST -Pattern '^/target' -Body @{ success = $true }
            foreach ($status in 302, 307) {
                Add-Route $Server -Method POST -Pattern "/redirect-$status" -Status $status -Headers @{ Location = "$($other.BaseUrl)/target" }
                Assert-Throws { Invoke-AzDoRequest -Method POST -Path "proj/_apis/redirect-$status" -Body @{ action = 'create' } } -Like '*redirect*write*outcome*'
            }
            Assert-Equal 2 @(Get-Requests $Server -Method POST).Count
            Assert-Equal 0 @(Get-Requests $other).Count
        } finally { Stop-FixtureServer $other }
    }

    It 'drops credentials when redirected to another host' {
        Reset-Test
        $other = Start-FixtureServer
        try {
            Add-Route $other -Pattern '^/blob' -ContentType 'application/octet-stream' -Bytes ([byte[]](1, 2, 3))
            Add-Route $Server -Pattern 'redirect' -Status 302 -Headers @{ Location = "$($other.BaseUrl)/blob" }
            $out = Join-Path $env:AZDO_PWSH_HOME 'blob.bin'
            Invoke-AzDoRequest -Path 'proj/_apis/redirect' -OutFile $out | Out-Null
            Assert-Equal 3 ([IO.File]::ReadAllBytes($out).Length)
            Assert-True (-not (Get-Requests $other -Pattern 'blob')[0].Headers.ContainsKey('Authorization'))
        } finally { Stop-FixtureServer $other }
    }

    It 'does not send credentials to an absolute download URL on another host' {
        Reset-Test
        $other = Start-FixtureServer
        try {
            Add-Route $other -Pattern '^/blob' -Bytes ([byte[]](4, 5))
            $bytes = Invoke-AzDoRequest -Url "$($other.BaseUrl)/blob" -AsBytes
            Assert-Equal 2 $bytes.Length
            Assert-True (-not (Get-Requests $other -Pattern 'blob')[0].Headers.ContainsKey('Authorization'))
        } finally { Stop-FixtureServer $other }
    }

    It 'sends empty binary uploads with their content type instead of omitting content' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern 'attachments' -Body @{ id = 'empty' }
        Invoke-AzDoRequest -Method POST -Path 'proj/_apis/attachments' -RawBody ([byte[]]@()) -ContentType 'application/octet-stream' | Out-Null
        $request = (Get-Requests $Server -Method POST -Pattern 'attachments')[0]
        Assert-True ($request.Headers['Content-Type'] -like 'application/octet-stream*')
        Assert-Equal 0 $request.BodyBytes.Length
    }

    It 'sends content and request headers on binary uploads' {
        Reset-Test
        Add-Route $Server -Method PUT -Pattern 'chunk' -Body @{ ok = $true }
        Invoke-AzDoRequest -Method PUT -Path 'proj/_apis/chunk' -RawBody ([byte[]](1, 2, 3)) -Headers @{
            'Content-Range' = 'bytes 0-2/3'; 'X-Fixture' = 'yes'
        } | Out-Null
        $request = (Get-Requests $Server -Method PUT -Pattern 'chunk')[0]
        Assert-Equal 'bytes 0-2/3' $request.Headers['Content-Range']
        Assert-Equal 'yes' $request.Headers['X-Fixture']
        Assert-Equal '1,2,3' ($request.BodyBytes -join ',')
    }

    It 'includes blob compression metadata alongside downloaded bytes' {
        Reset-Test
        Add-Route $Server -Pattern 'compressed' -Headers @{ 'Content-Encoding' = 'xpress' } -Bytes ([byte[]](9, 8, 7))
        $response = Invoke-AzDoRequest -Path 'compressed' -AsBytes -IncludeHeaders
        Assert-Equal 'xpress' $response.Headers['content-encoding']
        Assert-Equal 3 $response.Data.Length
        Assert-Equal 9 $response.Data[0]
    }

    It 'resolves @me, identity IDs and emails' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/_apis/identities\?.*filterValue=alice@example.com' -Body @{ value = @(@{ id = 'aaaa'; providerDisplayName = 'Alice' }) }
        Assert-Equal '11111111-1111-1111-1111-111111111111' (Resolve-AzDoIdentity '@me').Id
        Assert-Equal 'aaaa' (Resolve-AzDoIdentity 'alice@example.com').Id
        Assert-Equal '22222222-2222-2222-2222-222222222222' (Resolve-AzDoIdentity '22222222-2222-2222-2222-222222222222').Id
        Add-Route $Server -Pattern '^/org/_apis/identities' -Body @{ value = @() }
        Assert-Throws { Resolve-AzDoIdentity 'nobody@example.com' } -Like '*nobody@example.com*'
    }

    It 'requires a project when no default is configured' {
        Reset-Test -Project ''
        Assert-Throws { Resolve-AzDoProject '' } -Like '*project*'
        Assert-Equal 'X' (Resolve-AzDoProject 'X')
    }
}
