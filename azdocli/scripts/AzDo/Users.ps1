# Users: organization user entitlements via the vsaex service (azdocli user ...). Azure DevOps Services only.

$script:UsersLicenseTypes = @('none', 'earlyAdopter', 'express', 'professional', 'advanced', 'stakeholder')

function ConvertTo-UsersLicenseInternal {
    param([string] $License)
    foreach ($l in $script:UsersLicenseTypes) { if ($l -eq $License) { return $l } }
    throw "Invalid license type '$License'. Use one of: $($script:UsersLicenseTypes -join ', ')"
}

function Assert-UsersIdOrEmailInternal {
    param([string] $Id, [string] $Email)
    if ($Id -and $Email) { throw 'Use either -Id or -Email, not both' }
    if (-not $Id -and -not $Email) { throw 'Either -Id or -Email must be provided' }
}

function Get-UsersPropertyInternal {
    param($Object, [string] $Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    $null
}

function ConvertTo-UsersResultInternal {
    param($Entitlement)
    $user = Get-UsersPropertyInternal $Entitlement 'user'
    $access = Get-UsersPropertyInternal $Entitlement 'accessLevel'
    $email = Get-UsersPropertyInternal $user 'principalName'
    if (-not $email) { $email = Get-UsersPropertyInternal $user 'mailAddress' }
    $license = Get-UsersPropertyInternal $access 'accountLicenseType'
    if (-not $license) { $license = Get-UsersPropertyInternal $access 'licenseDisplayName' }
    [pscustomobject]@{
        Id               = Get-UsersPropertyInternal $Entitlement 'id'
        Email            = $email
        DisplayName      = Get-UsersPropertyInternal $user 'displayName'
        License          = $license
        AssignmentSource = Get-UsersPropertyInternal $access 'assignmentSource'
        Status           = Get-UsersPropertyInternal $access 'status'
        DateCreated      = Get-UsersPropertyInternal $Entitlement 'dateCreated'
        LastAccessedDate = Get-UsersPropertyInternal $Entitlement 'lastAccessedDate'
        Entitlement      = $Entitlement
    }
}

function Search-UsersEntitlementInternal {
    param([string] $Filter)
    $token = $null
    while ($true) {
        $q = [ordered]@{}
        if ($token) { $q['continuationToken'] = $token }
        if ($Filter) { $q['$filter'] = $Filter }
        $data = Invoke-AzDoRequest -Service vsaex -Path '_apis/userentitlements' -Query $q -ApiVersion '7.1-preview.3'
        if ($null -eq $data) { return }
        $items = $null
        if ($data.PSObject.Properties['items'] -and $null -ne $data.items) { $items = @($data.items) }
        elseif ($data.PSObject.Properties['members'] -and $null -ne $data.members) { $items = @($data.members) }
        if ($items) { foreach ($i in $items) { $i } }
        $next = Get-UsersPropertyInternal $data 'continuationToken'
        if (-not $next -or $next -eq $token) { return }
        $token = $next
    }
}

function Find-UsersByEmailInternal {
    param([string] $Email)
    $expected = $Email.Trim().ToLowerInvariant()
    $filter = "name eq '" + $Email.Trim().Replace("'", "''") + "'"
    $matched = @(Search-UsersEntitlementInternal -Filter $filter | Where-Object {
            $e = (ConvertTo-UsersResultInternal $_).Email
            $e -and $e.Trim().ToLowerInvariant() -eq $expected
        })
    if ($matched.Count -eq 0) { throw "No user found for email '$($Email.Trim())'" }
    if ($matched.Count -gt 1) {
        $ids = @($matched | ForEach-Object { $i = Get-UsersPropertyInternal $_ 'id'; if ($i) { $i } else { '-' } })
        throw "Multiple users matched email '$($Email.Trim())'. Use -Id instead. Candidates: $($ids -join ', ')"
    }
    $matched[0]
}

function Resolve-UsersIdInternal {
    param([string] $Id, [string] $Email)
    if ($Id) { return $Id }
    $id = Get-UsersPropertyInternal (Find-UsersByEmailInternal $Email) 'id'
    if (-not $id) { throw 'Matched user is missing an entitlement ID' }
    $id
}

function Get-UsersEntitlementInternal {
    param([string] $Id)
    Invoke-AzDoRequest -Service vsaex -Path ('_apis/userentitlements/' + (ConvertTo-AzDoSegment $Id)) -ApiVersion '7.1-preview.3'
}

function Get-AzDoUser {
    <#
    .SYNOPSIS
    Equivalent of: azdocli user list / azdocli user show
    .DESCRIPTION
    Without -Id or -Email, lists the organization's users, excluding users assigned through AAD group rules.
    With exactly one of -Id or -Email, returns that user's details. Azure DevOps Services only.
    .EXAMPLE
    Get-AzDoUser
    .EXAMPLE
    Get-AzDoUser -Email user@company.com
    #>
    [CmdletBinding()]
    param([string] $Id, [string] $Email)
    $show = $PSBoundParameters.ContainsKey('Id') -or $PSBoundParameters.ContainsKey('Email')
    if ($show) { Assert-UsersIdOrEmailInternal $Id $Email }
    Assert-AzDoCloud 'User management'
    if (-not $show) {
        foreach ($e in @(Search-UsersEntitlementInternal)) {
            $r = ConvertTo-UsersResultInternal $e
            if ($r.AssignmentSource -ne 'groupRule') { $r }
        }
        return
    }
    $resolved = Resolve-UsersIdInternal $Id $Email
    ConvertTo-UsersResultInternal (Get-UsersEntitlementInternal $resolved)
}

function Add-AzDoUser {
    <#
    .SYNOPSIS
    Equivalent of: azdocli user add
    .DESCRIPTION
    Adds a user (email = principal name) to the organization with an account license:
    none, earlyAdopter, express, professional, advanced or stakeholder. Azure DevOps Services only.
    .EXAMPLE
    Add-AzDoUser -Email user@company.com -License express
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Email,
        [Parameter(Mandatory)] [ValidateSet('none', 'earlyAdopter', 'express', 'professional', 'advanced', 'stakeholder')] [string] $License
    )
    if (-not $Email.Trim()) { throw 'Email is required.' }
    $lic = ConvertTo-UsersLicenseInternal $License
    Assert-AzDoCloud 'User management'
    $body = [ordered]@{
        accessLevel = [ordered]@{ accountLicenseType = $lic; licensingSource = 'account'; msdnLicenseType = 'none'; licenseDisplayName = $lic }
        user        = [ordered]@{ mailAddress = $Email.Trim(); principalName = $Email.Trim(); subjectKind = 'user' }
    }
    $response = Invoke-AzDoRequest -Method POST -Service vsaex -Path '_apis/userentitlements' -Body $body -ApiVersion '7.1-preview.3'
    $entitlement = Get-UsersPropertyInternal $response 'userEntitlement'
    if (-not $entitlement) {
        $errors = @()
        $op = Get-UsersPropertyInternal $response 'operationResult'
        foreach ($e in @(Get-UsersPropertyInternal $op 'errors')) { if ($e) { $errors += [string](Get-UsersPropertyInternal $e 'value') } }
        if ($errors.Count -gt 0) { throw "Failed to add user '$($Email.Trim())': $($errors -join '; ')" }
        throw 'User was created, but response did not include entitlement details'
    }
    ConvertTo-UsersResultInternal $entitlement
}

function Remove-AzDoUser {
    <#
    .SYNOPSIS
    Equivalent of: azdocli user remove
    .DESCRIPTION
    Removes a user from the organization. Requires exactly one of -Id or -Email. Like azdocli, it does not ask for
    confirmation, so confirm with the user before calling it. Azure DevOps Services only.
    .EXAMPLE
    Remove-AzDoUser -Email user@company.com
    #>
    [CmdletBinding()]
    param([string] $Id, [string] $Email)
    Assert-UsersIdOrEmailInternal $Id $Email
    Assert-AzDoCloud 'User management'
    $resolved = Resolve-UsersIdInternal $Id $Email
    [void](Invoke-AzDoRequest -Method DELETE -Service vsaex -Path ('_apis/userentitlements/' + (ConvertTo-AzDoSegment $resolved)) -ApiVersion '7.1-preview.3')
    [pscustomobject]@{ Id = $resolved; Removed = $true }
}

function Update-AzDoUser {
    <#
    .SYNOPSIS
    Equivalent of: azdocli user update
    .DESCRIPTION
    Changes a user's license type. Requires exactly one of -Id or -Email. Returns the refreshed user.
    Azure DevOps Services only.
    .EXAMPLE
    Update-AzDoUser -Email user@company.com -License stakeholder
    #>
    [CmdletBinding()]
    param(
        [string] $Id,
        [string] $Email,
        [Parameter(Mandatory)] [ValidateSet('none', 'earlyAdopter', 'express', 'professional', 'advanced', 'stakeholder')] [string] $License
    )
    Assert-UsersIdOrEmailInternal $Id $Email
    $lic = ConvertTo-UsersLicenseInternal $License
    Assert-AzDoCloud 'User management'
    $resolved = Resolve-UsersIdInternal $Id $Email
    $patch = @(
        [ordered]@{
            op    = 'replace'
            path  = '/accessLevel'
            value = [ordered]@{ accountLicenseType = $lic; licensingSource = 'account'; msdnLicenseType = 'none'; licenseDisplayName = $lic }
        }
    )
    [void](Invoke-AzDoRequest -Method PATCH -Service vsaex -Path ('_apis/userentitlements/' + (ConvertTo-AzDoSegment $resolved)) -Body $patch -JsonPatch -ApiVersion '7.1-preview')
    ConvertTo-UsersResultInternal (Get-UsersEntitlementInternal $resolved)
}
