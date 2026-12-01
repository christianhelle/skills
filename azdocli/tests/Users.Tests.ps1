Describe 'Users' {
    $ent = @{
        id = 'aaaaaaaa-1111-1111-1111-111111111111'
        user = @{ principalName = 'ada@company.com'; mailAddress = 'ada@company.com'; displayName = 'Ada' }
        accessLevel = @{ accountLicenseType = 'express'; assignmentSource = 'unknown'; status = 'active' }
        dateCreated = '2026-01-01T00:00:00Z'
    }

    It 'refuses user management outside Azure DevOps Services' {
        Reset-Test
        Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue
        Assert-Throws { Get-AzDoUser } -Like '*only available on Azure DevOps Services*'
        Assert-Equal 0 @(Get-Requests $Server -Pattern 'userentitlements').Count
    }

    $env:AZDO_PWSH_ALLOW_NONCLOUD = '1'
    try {
        It 'lists users across continuation pages and skips AAD group rule assignments' {
            Reset-Test
            $group = @{ id = 'g1'; user = @{ principalName = 'grp@company.com' }; accessLevel = @{ accountLicenseType = 'stakeholder'; assignmentSource = 'groupRule' } }
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?api-version=7\.1-preview\.3$' -Body @{ items = @($ent); continuationToken = 'next' }
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?continuationToken=next' -Body @{ members = @($group, @{ id = 'b2'; user = @{ mailAddress = 'bob@company.com'; displayName = 'Bob' }; accessLevel = @{ licenseDisplayName = 'Basic' } }) }
            $users = @(Get-AzDoUser)
            Assert-Equal 2 $users.Count
            Assert-Equal 'ada@company.com' $users[0].Email
            Assert-Equal 'express' $users[0].License
            Assert-Equal 'bob@company.com' $users[1].Email
            Assert-Equal 'Basic' $users[1].License
        }

        It 'shows a user by email using an escaped name filter and an exact match' {
            Reset-Test
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?\$filter=' -Body @{ items = @(@{ id = 'x'; user = @{ principalName = "o'brien.jr@company.com" } }, @{ id = 'o1'; user = @{ principalName = "O'Brien@Company.com" }; accessLevel = @{ accountLicenseType = 'advanced' } }) }
            Add-Route $Server -Pattern '^/org/_apis/userentitlements/o1\?' -Body @{ id = 'o1'; user = @{ principalName = "O'Brien@Company.com"; displayName = 'Oisin' }; accessLevel = @{ accountLicenseType = 'advanced'; assignmentSource = 'unknown'; status = 'active' } }
            $u = Get-AzDoUser -Email " o'brien@company.com "
            Assert-Equal 'o1' $u.Id
            Assert-Equal 'Oisin' $u.DisplayName
            Assert-Equal 'advanced' $u.License
            $q = (Get-Requests $Server -Pattern 'filter')[0].PathAndQuery
            Assert-True ($q -match [regex]::Escape("`$filter=name eq 'o''brien@company.com'")) "query was $q"
        }

        It 'requires exactly one of -Id or -Email for show, remove and update' {
            Reset-Test
            Assert-Throws { Get-AzDoUser -Id 'a' -Email 'b@c.com' } -Like '*either -Id or -Email, not both*'
            Assert-Throws { Remove-AzDoUser } -Like '*Either -Id or -Email must be provided*'
            Assert-Throws { Update-AzDoUser -License express } -Like '*Either -Id or -Email must be provided*'
            Assert-Throws { Update-AzDoUser -Id 'a' -License 'gold' } -Like '*License*'
            Assert-Equal 0 @(Get-Requests $Server -Pattern 'userentitlements').Count
        }

        It 'reports no match and ambiguous email matches' {
            Reset-Test
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?\$filter=' -Body @{ items = @() }
            Assert-Throws { Get-AzDoUser -Email 'nobody@company.com' } -Like "*No user found for email 'nobody@company.com'*"
            Reset-Test
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?\$filter=' -Body @{ items = @(@{ id = 'u1'; user = @{ principalName = 'dup@company.com' } }, @{ id = 'u2'; user = @{ mailAddress = 'DUP@company.com' } }) }
            Assert-Throws { Remove-AzDoUser -Email 'dup@company.com' } -Like '*Multiple users matched*u1, u2*'
            Assert-Equal 0 @(Get-Requests $Server -Method DELETE).Count
        }

        It 'adds a user with an account license' {
            Reset-Test
            Add-Route $Server -Method POST -Pattern '^/org/_apis/userentitlements\?api-version=7\.1-preview\.3$' -Body @{ isSuccess = $true; userEntitlement = $ent }
            $u = Add-AzDoUser -Email 'ada@company.com' -License EarlyAdopter
            Assert-Equal 'aaaaaaaa-1111-1111-1111-111111111111' $u.Id
            $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
            Assert-Equal 'earlyAdopter' $body.accessLevel.accountLicenseType
            Assert-Equal 'account' $body.accessLevel.licensingSource
            Assert-Equal 'none' $body.accessLevel.msdnLicenseType
            Assert-Equal 'earlyAdopter' $body.accessLevel.licenseDisplayName
            Assert-Equal 'ada@company.com' $body.user.principalName
            Assert-Equal 'ada@company.com' $body.user.mailAddress
            Assert-Equal 'user' $body.user.subjectKind
        }

        It 'surfaces a failed add operation' {
            Reset-Test
            Add-Route $Server -Method POST -Pattern '^/org/_apis/userentitlements' -Body @{ isSuccess = $false; operationResult = @{ isSuccess = $false; errors = @(@{ key = 5000; value = 'License not available' }) } }
            Assert-Throws { Add-AzDoUser -Email 'ada@company.com' -License advanced } -Like '*License not available*'
        }

        It 'removes a user resolved by email' {
            Reset-Test
            Add-Route $Server -Pattern '^/org/_apis/userentitlements\?\$filter=' -Body @{ items = @($ent) }
            Add-Route $Server -Method DELETE -Pattern '^/org/_apis/userentitlements/aaaaaaaa-1111-1111-1111-111111111111\?api-version=7\.1-preview\.3$' -Status 204
            $r = Remove-AzDoUser -Email 'ada@company.com'
            Assert-Equal 'aaaaaaaa-1111-1111-1111-111111111111' $r.Id
            Assert-Equal 1 @(Get-Requests $Server -Method DELETE).Count
        }

        It 'updates the license with a JSON patch and returns the refreshed user' {
            Reset-Test
            Add-Route $Server -Method PATCH -Pattern '^/org/_apis/userentitlements/u9\?api-version=7\.1-preview$' -Body @{ isSuccess = $true }
            Add-Route $Server -Pattern '^/org/_apis/userentitlements/u9\?' -Body @{ id = 'u9'; user = @{ principalName = 'z@company.com' }; accessLevel = @{ accountLicenseType = 'stakeholder' } }
            $u = Update-AzDoUser -Id 'u9' -License stakeholder
            Assert-Equal 'stakeholder' $u.License
            $req = (Get-Requests $Server -Method PATCH)[0]
            Assert-True ($req.Headers['Content-Type'] -like 'application/json-patch+json*')
            $patch = @(Get-RequestJson $req)
            Assert-Equal 'replace' $patch[0].op
            Assert-Equal '/accessLevel' $patch[0].path
            Assert-Equal 'stakeholder' $patch[0].value.accountLicenseType
            Assert-Equal 'account' $patch[0].value.licensingSource
        }
    } finally {
        Remove-Item Env:\AZDO_PWSH_ALLOW_NONCLOUD -ErrorAction SilentlyContinue
    }
}
