# Core: configuration, credentials, HTTP transport, paging, identities.

$script:Sessions = @{}
$script:HttpClient = $null

function Test-AzDoWindows {
    ($PSVersionTable.PSVersion.Major -le 5) -or ((Get-Variable -Name IsWindows -ValueOnly -ErrorAction SilentlyContinue) -eq $true)
}

function Get-AzDoHome {
    if ($env:AZDO_PWSH_HOME) { return $env:AZDO_PWSH_HOME }
    Join-Path $HOME '.azdo-pwsh'
}

function ConvertTo-AzDoHashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $InputObject.PSObject.Properties) { $h[$p.Name] = ConvertTo-AzDoHashtable $p.Value }
        return $h
    }
    if ($InputObject -is [array]) { return , @($InputObject | ForEach-Object { ConvertTo-AzDoHashtable $_ }) }
    $InputObject
}

function Read-AzDoConfig {
    $path = Join-Path (Get-AzDoHome) 'config.json'
    $config = $null
    if (Test-Path -LiteralPath $path) {
        $raw = [IO.File]::ReadAllText($path)
        if ($raw.Trim()) { $config = ConvertTo-AzDoHashtable (ConvertFrom-Json $raw) }
    }
    if (-not $config) { $config = @{} }
    if (-not $config.ContainsKey('profiles') -or -not $config.profiles) { $config.profiles = @{} }
    if (-not $config.ContainsKey('activeProfile') -or -not $config.activeProfile) { $config.activeProfile = 'default' }
    $config
}

function Write-AzDoConfig {
    param([hashtable] $Config)
    $dir = Get-AzDoHome
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $path = Join-Path $dir 'config.json'
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $Config -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function ConvertTo-AzDoOrganizationUrl {
    param([Parameter(Mandatory)] [string] $Organization)
    $org = $Organization.Trim()
    if ($org -notmatch '://') { $org = "https://dev.azure.com/$org" }
    $org.TrimEnd('/')
}

function Get-AzDoServiceUrl {
    <# Base URL of an Azure DevOps service (vssps, vsaex, vsrm, feeds, pkgs, almsearch, vsblob) for an organization. #>
    param([Parameter(Mandatory)] [string] $Organization, [string] $Service)
    $base = ConvertTo-AzDoOrganizationUrl $Organization
    if (-not $Service) { return $base }
    $u = [uri]$base
    if ($u.Host -eq 'dev.azure.com') {
        return "https://$Service.dev.azure.com$($u.AbsolutePath.TrimEnd('/'))"
    }
    if ($u.Host -like '*.visualstudio.com') {
        $account = $u.Host.Split('.')[0]
        return "https://$account.$Service.visualstudio.com"
    }
    $base
}

function ConvertFrom-AzDoSecureString {
    param([System.Security.SecureString] $Secure)
    (New-Object System.Net.NetworkCredential('', $Secure)).Password
}

function Get-AzDoSecretName { param([string] $ProfileName) "azdo-pwsh-$ProfileName" }

function Protect-AzDoPat {
    param([System.Security.SecureString] $Pat, [string] $ProfileName)
    if (Test-AzDoWindows) {
        return 'dpapi:' + (ConvertFrom-SecureString -SecureString $Pat)
    }
    if ((Get-Command Set-Secret -ErrorAction SilentlyContinue) -and @(Get-SecretVault -ErrorAction SilentlyContinue).Count -gt 0) {
        Set-Secret -Name (Get-AzDoSecretName $ProfileName) -SecureStringSecret $Pat
        return 'secretmanagement:' + (Get-AzDoSecretName $ProfileName)
    }
    Write-Warning 'No OS-protected credential store is available (Windows DPAPI or a registered SecretManagement vault). The PAT is kept for this PowerShell session only; set AZURE_DEVOPS_EXT_PAT in your own environment to reuse it.'
    $null
}

function Unprotect-AzDoPat {
    param([string] $Protected)
    if ($Protected -like 'dpapi:*') {
        if (-not (Test-AzDoWindows)) { return $null }
        return ConvertTo-SecureString -String $Protected.Substring(6)
    }
    if ($Protected -like 'secretmanagement:*') {
        if (-not (Get-Command Get-Secret -ErrorAction SilentlyContinue)) { return $null }
        return Get-Secret -Name $Protected.Substring(17)
    }
    $null
}

function Connect-AzDo {
    <#
    .SYNOPSIS Sign in with a PAT (equivalent of `azdocli login`).
    .DESCRIPTION Prompts locally for the PAT unless -Pat or AZURE_DEVOPS_EXT_PAT supplies it.
    The PAT is session-only unless -Persist stores it with Windows DPAPI or a registered SecretManagement vault.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Organization,
        [System.Security.SecureString] $Pat,
        [Alias('Profile')] [string] $ProfileName = 'default',
        [switch] $Persist,
        [string] $ApiVersion
    )
    $org = ConvertTo-AzDoOrganizationUrl $Organization
    if (-not $Pat) {
        if ($env:AZURE_DEVOPS_EXT_PAT) {
            $Pat = ConvertTo-SecureString -String $env:AZURE_DEVOPS_EXT_PAT -AsPlainText -Force
        } else {
            $Pat = Read-Host -AsSecureString -Prompt "Personal access token for $org"
        }
    }
    $session = @{ Profile = $ProfileName; Organization = $org; Pat = $Pat; ApiVersion = $ApiVersion; UserId = $null; UserName = $null }
    $data = Invoke-AzDoRequest -Session $session -Path '_apis/connectionData' -ApiVersion ''
    $session.UserId = $data.authenticatedUser.id
    $session.UserName = $data.authenticatedUser.providerDisplayName
    $script:Sessions[$ProfileName] = $session

    $config = Read-AzDoConfig
    $entry = $config.profiles[$ProfileName]
    if (-not $entry) { $entry = @{} }
    if ($entry.organization -and $entry.organization -ne $org) { $entry.Remove('project') }
    $entry.organization = $org
    if ($ApiVersion) { $entry.apiVersion = $ApiVersion } else { $entry.Remove('apiVersion') }
    $entry.Remove('protectedPat')
    if ($Persist) {
        $protected = Protect-AzDoPat -Pat $Pat -ProfileName $ProfileName
        if ($protected) { $entry.protectedPat = $protected }
    }
    $config.profiles[$ProfileName] = $entry
    $active = $config.activeProfile
    if ($ProfileName -ne $active -and -not $config.profiles[$active] -and -not $script:Sessions[$active]) {
        $config.activeProfile = $ProfileName
    }
    Write-AzDoConfig $config
    [pscustomobject]@{ Profile = $ProfileName; Organization = $org; User = $session.UserName; Persisted = [bool]$entry.protectedPat }
}

function Use-AzDoProfile {
    <# Make a named profile the one later commands use. #>
    param([Parameter(Mandatory)] [Alias('Profile')] [string] $ProfileName)
    $config = Read-AzDoConfig
    if (-not $config.profiles[$ProfileName] -and -not $script:Sessions[$ProfileName]) {
        throw "Profile '$ProfileName' does not exist. Run Connect-AzDo -Profile $ProfileName first."
    }
    $config.activeProfile = $ProfileName
    Write-AzDoConfig $config
}

function Disconnect-AzDo {
    <# Remove this backend's credentials and config (equivalent of `azdocli logout`). azdocli's own files are not touched. #>
    param([Alias('Profile')] [string] $ProfileName, [switch] $All)
    $config = Read-AzDoConfig
    $names = @()
    if ($All) { $names = @($config.profiles.Keys) + @($script:Sessions.Keys) | Select-Object -Unique }
    else {
        if (-not $ProfileName) { $ProfileName = $config.activeProfile }
        $names = @($ProfileName)
    }
    foreach ($name in $names) {
        $entry = $config.profiles[$name]
        if ($entry -and $entry.protectedPat -like 'secretmanagement:*' -and (Get-Command Remove-Secret -ErrorAction SilentlyContinue)) {
            Remove-Secret -Name $entry.protectedPat.Substring(17) -ErrorAction SilentlyContinue
        }
        $config.profiles.Remove($name)
        $script:Sessions.Remove($name)
    }
    if ($All -or -not $config.profiles[$config.activeProfile]) { $config.activeProfile = 'default' }
    Write-AzDoConfig $config
}

function Get-AzDoContext {
    <# The connection a command uses: organization, default project and signed-in user. #>
    param([Alias('Profile')] [string] $ProfileName)
    $config = Read-AzDoConfig
    if (-not $ProfileName) { $ProfileName = $config.activeProfile }
    $entry = $config.profiles[$ProfileName]
    $session = $script:Sessions[$ProfileName]
    if (-not $session -and $entry -and $entry.organization) {
        $pat = $null
        if ($entry.protectedPat) { $pat = Unprotect-AzDoPat $entry.protectedPat }
        if (-not $pat -and $env:AZURE_DEVOPS_EXT_PAT) { $pat = ConvertTo-SecureString -String $env:AZURE_DEVOPS_EXT_PAT -AsPlainText -Force }
        if ($pat) {
            $session = @{ Profile = $ProfileName; Organization = $entry.organization; Pat = $pat; ApiVersion = $entry.apiVersion; UserId = $null; UserName = $null }
            $script:Sessions[$ProfileName] = $session
        }
    }
    if (-not $session) {
        throw "Not signed in to Azure DevOps (profile '$ProfileName'). Run Connect-AzDo -Organization <url> in your own terminal; add -Persist to keep the PAT protected for later sessions."
    }
    $project = $null
    if ($entry) { $project = $entry.project }
    [pscustomobject]@{
        Profile = $ProfileName; Organization = $session.Organization; Project = $project
        UserId = $session.UserId; UserName = $session.UserName; ApiVersion = $session.ApiVersion; Session = $session
    }
}

function Set-AzDoDefaultProject {
    <# Set the default project (equivalent of `azdocli project <name>`). #>
    param([Parameter(Mandatory)] [string] $Name, [Alias('Profile')] [string] $ProfileName)
    $config = Read-AzDoConfig
    if (-not $ProfileName) { $ProfileName = $config.activeProfile }
    $entry = $config.profiles[$ProfileName]
    if (-not $entry) { throw "Profile '$ProfileName' is not signed in. Run Connect-AzDo first." }
    $entry.project = $Name
    Write-AzDoConfig $config
    [pscustomobject]@{ Profile = $ProfileName; Project = $Name }
}

function Get-AzDoDefaultProject {
    <# Show the default project (equivalent of `azdocli project`). #>
    param([Alias('Profile')] [string] $ProfileName)
    $config = Read-AzDoConfig
    if (-not $ProfileName) { $ProfileName = $config.activeProfile }
    $entry = $config.profiles[$ProfileName]
    if ($entry -and $entry.project) { return $entry.project }
    $null
}

function Resolve-AzDoProject {
    param([string] $Project, [Alias('Profile')] [string] $ProfileName)
    if ($Project) { return $Project }
    $default = Get-AzDoDefaultProject -ProfileName $ProfileName
    if ($default) { return $default }
    throw 'No project specified. Pass -Project or set a default with Set-AzDoDefaultProject.'
}

function ConvertTo-AzDoSegment {
    param([string] $Value)
    [uri]::EscapeDataString($Value)
}

function Get-AzDoHttpClient {
    if ($script:HttpClient) { return $script:HttpClient }
    if ($PSVersionTable.PSEdition -ne 'Core') {
        Add-Type -AssemblyName System.Net.Http
        $protocols = [Net.ServicePointManager]::SecurityProtocol
        if ([int]$protocols -ne 0 -and -not ($protocols -band [Net.SecurityProtocolType]::Tls12)) {
            [Net.ServicePointManager]::SecurityProtocol = $protocols -bor [Net.SecurityProtocolType]::Tls12
        }
    }
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    $handler.UseDefaultCredentials = $false
    try { $handler.DefaultProxyCredentials = [System.Net.CredentialCache]::DefaultCredentials } catch { }
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(30)
    $script:HttpClient = $client
    $client
}

function Get-AzDoErrorMessage {
    param([string] $Body)
    if (-not $Body) { return '' }
    try {
        $j = ConvertFrom-Json $Body
        if ($j.message) { return [string]$j.message }
        if ($j.value -and $j.value.Message) { return [string]$j.value.Message }
    } catch { }
    if ($Body.Length -gt 300) { return $Body.Substring(0, 300) }
    $Body
}

function Invoke-AzDoRequest {
    <#
    .SYNOPSIS Send one authenticated Azure DevOps REST request.
    .DESCRIPTION -Path is relative to the organization (or service) URL and must already be URL-encoded per segment.
    Never forwards the PAT to a different host on redirect. Only GETs are redirected or retried.
    #>
    param(
        [string] $Method = 'GET',
        [string] $Path,
        [string] $Url,
        [string] $Service,
        [System.Collections.IDictionary] $Query,
        $Body,
        [switch] $JsonPatch,
        [byte[]] $RawBody,
        [string] $ContentType,
        [string] $ApiVersion = '7.1',
        [string] $OutFile,
        [switch] $AsText,
        [switch] $AsBytes,
        [switch] $IncludeHeaders,
        [hashtable] $Headers,
        [switch] $Anonymous,
        $Session,
        [Alias('Profile')] [string] $ProfileName
    )
    if (-not $Session) { $Session = (Get-AzDoContext -ProfileName $ProfileName).Session }
    if ($Session.ApiVersion -and $ApiVersion -like '7.1*') { $ApiVersion = $Session.ApiVersion + $ApiVersion.Substring(3) }

    if ($Url) { $target = $Url }
    else {
        $base = Get-AzDoServiceUrl -Organization $Session.Organization -Service $Service
        $target = $base + '/' + $Path.TrimStart('/')
    }
    $pairs = New-Object System.Collections.ArrayList
    if ($Query) {
        foreach ($key in $Query.Keys) {
            $value = $Query[$key]
            if ($null -eq $value -or ($value -is [string] -and $value -eq '')) { continue }
            if ($value -is [array]) { $value = ($value -join ',') }
            if ($value -is [bool]) { $value = $value.ToString().ToLowerInvariant() }
            [void]$pairs.Add([uri]::EscapeDataString([string]$key) + '=' + [uri]::EscapeDataString([string]$value))
        }
    }
    if ($ApiVersion -and -not $Url) { [void]$pairs.Add('api-version=' + [uri]::EscapeDataString($ApiVersion)) }
    if ($pairs.Count -gt 0) {
        $sep = '?'
        if ($target.Contains('?')) { $sep = '&' }
        $target = $target + $sep + ($pairs -join '&')
    }

    $client = Get-AzDoHttpClient
    $uri = [uri]$target
    $serviceUri = [uri](Get-AzDoServiceUrl -Organization $Session.Organization -Service $Service)
    $authority = $serviceUri.GetLeftPart([UriPartial]::Authority)
    $patText = ConvertFrom-AzDoSecureString $Session.Pat
    $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':' + $patText))
    $patText = $null
    $currentMethod = $Method.ToUpperInvariant()
    $attempt = 0
    $redirects = 0
    while ($true) {
        $request = New-Object System.Net.Http.HttpRequestMessage((New-Object System.Net.Http.HttpMethod($currentMethod)), $uri)
        if (-not $Anonymous -and $uri.GetLeftPart([UriPartial]::Authority) -eq $authority) {
            [void]$request.Headers.TryAddWithoutValidation('Authorization', $auth)
        }
        [void]$request.Headers.TryAddWithoutValidation('Accept', 'application/json')
        [void]$request.Headers.TryAddWithoutValidation('User-Agent', 'azdocli-skill-powershell')
        if ($currentMethod -ne 'GET' -and $currentMethod -ne 'DELETE' -or $null -ne $Body -or $RawBody) {
            if ($null -ne $RawBody) {
                $content = New-Object System.Net.Http.ByteArrayContent(, $RawBody)
                $ct = 'application/octet-stream'
                if ($ContentType) { $ct = $ContentType }
                $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse($ct)
                $request.Content = $content
            } elseif ($null -ne $Body) {
                if ($Body -is [string]) { $json = $Body } else { $json = ConvertTo-Json -InputObject $Body -Depth 30 -Compress }
                $ct = 'application/json'
                if ($JsonPatch) { $ct = 'application/json-patch+json' }
                if ($ContentType) { $ct = $ContentType }
                $request.Content = New-Object System.Net.Http.StringContent($json, (New-Object System.Text.UTF8Encoding($false)), $ct)
            }
        }
        if ($Headers) {
            foreach ($hk in $Headers.Keys) {
                if ($request.Headers.TryAddWithoutValidation($hk, [string]$Headers[$hk])) { continue }
                if ($request.Content -and $request.Content.Headers.TryAddWithoutValidation($hk, [string]$Headers[$hk])) { continue }
                throw "Invalid HTTP header '$hk' for this request"
            }
        }
        try {
            $response = $client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        } catch {
            $inner = $_.Exception
            while ($inner.InnerException) { $inner = $inner.InnerException }
            throw "Azure DevOps request could not be sent ($currentMethod $($uri.GetLeftPart([UriPartial]::Path))): $($inner.Message)"
        }
        $code = [int]$response.StatusCode
        if ($code -ge 300 -and $code -lt 400 -and $response.Headers.Location) {
            if ($currentMethod -ne 'GET') {
                $response.Dispose()
                throw "Azure DevOps returned a redirect for write $currentMethod $($uri.GetLeftPart([UriPartial]::Path)); its outcome is unknown. Inspect the target before retrying."
            }
            $redirects++
            if ($redirects -gt 5) { throw "Too many redirects for $($uri.GetLeftPart([UriPartial]::Path))" }
            $uri = New-Object System.Uri($uri, $response.Headers.Location)
            $response.Dispose()
            continue
        }
        if (($code -eq 429 -or $code -eq 503) -and $currentMethod -eq 'GET' -and $attempt -lt 3) {
            $attempt++
            $delay = 2 * $attempt
            if ($response.Headers.RetryAfter -and $response.Headers.RetryAfter.Delta) { $delay = [Math]::Min(60, [int]$response.Headers.RetryAfter.Delta.Value.TotalSeconds) }
            $response.Dispose()
            Start-Sleep -Seconds $delay
            continue
        }
        break
    }

    $mediaType = $null
    if ($response.Content -and $response.Content.Headers.ContentType) { $mediaType = $response.Content.Headers.ContentType.MediaType }
    if ($code -eq 203 -or ($code -lt 300 -and $mediaType -eq 'text/html' -and -not $AsText -and -not $OutFile)) {
        $response.Dispose()
        throw 'Azure DevOps authentication failed: the service answered with a sign-in page. Check that the PAT is valid, not expired, has the needed scopes, and belongs to this organization.'
    }
    if ($code -lt 200 -or $code -ge 300) {
        $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $response.Dispose()
        $msg = Get-AzDoErrorMessage $text
        $message = "Azure DevOps request failed: $code $($response.ReasonPhrase) ($currentMethod $($uri.GetLeftPart([UriPartial]::Path))) - $msg"
        $secret = ConvertFrom-AzDoSecureString $Session.Pat
        if ($secret) { $message = $message.Replace($secret, '[REDACTED]') }
        $secret = $null
        $message = $message.Replace($auth.Substring(6), '[REDACTED]')
        $err = New-Object System.Management.Automation.ErrorRecord(
            (New-Object System.Exception($message)),
            "AzDoHttp$code", [System.Management.Automation.ErrorCategory]::InvalidOperation, $code)
        throw $err
    }

    $responseHeaders = @{}
    foreach ($h in $response.Headers) { $responseHeaders[$h.Key.ToLowerInvariant()] = ($h.Value -join ',') }
    if ($response.Content) {
        foreach ($h in $response.Content.Headers) { $responseHeaders[$h.Key.ToLowerInvariant()] = ($h.Value -join ',') }
    }
    try {
        if ($OutFile) {
            $dir = Split-Path -Parent $OutFile
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $fs = [IO.File]::Create($OutFile)
            try { $stream.CopyTo($fs) } finally { $fs.Dispose(); $stream.Dispose() }
            $result = Get-Item -LiteralPath $OutFile
        } elseif ($AsBytes) {
            $result = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        } else {
            $bytes = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
            $text = [Text.Encoding]::UTF8.GetString($bytes)
            if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            if ($AsText) { $result = $text }
            elseif (-not $text.Trim()) { $result = $null }
            else { $result = ConvertFrom-Json $text }
        }
    } finally { $response.Dispose() }
    if ($IncludeHeaders) { return [pscustomobject]@{ Data = $result; Headers = $responseHeaders; StatusCode = $code } }
    , $result
}

function Invoke-AzDoPagedRequest {
    <# GET every page of a list API that uses continuation tokens (header or body). -Top stops early. #>
    param(
        [Parameter(Mandatory)] [string] $Path,
        [string] $Service,
        [System.Collections.IDictionary] $Query,
        [string] $ApiVersion = '7.1',
        [int] $Top = 0,
        [string] $TokenParameter = 'continuationToken',
        $Session
    )
    $q = @{}
    if ($Query) { foreach ($k in $Query.Keys) { $q[$k] = $Query[$k] } }
    $count = 0
    while ($true) {
        $page = Invoke-AzDoRequest -Path $Path -Service $Service -Query $q -ApiVersion $ApiVersion -IncludeHeaders -Session $Session
        $data = $page.Data
        $items = @()
        if ($null -ne $data) {
            if ($data.PSObject.Properties['value']) { $items = @($data.value) } else { $items = @($data) }
        }
        foreach ($item in $items) {
            if ($Top -gt 0 -and $count -ge $Top) { return }
            $count++
            $item
        }
        $token = $page.Headers['x-ms-continuationtoken']
        if (-not $token -and $null -ne $data -and $data.PSObject.Properties['continuationToken']) { $token = $data.continuationToken }
        if (-not $token -or $items.Count -eq 0) { return }
        if ($Top -gt 0 -and $count -ge $Top) { return }
        $q[$TokenParameter] = $token
    }
}

function Invoke-AzDoSkipPagedRequest {
    <# GET every page of a list API paged with $top/$skip. #>
    param(
        [Parameter(Mandatory)] [string] $Path,
        [string] $Service,
        [System.Collections.IDictionary] $Query,
        [string] $ApiVersion = '7.1',
        [int] $Top = 0,
        [int] $PageSize = 100,
        $Session
    )
    $q = @{}
    if ($Query) { foreach ($k in $Query.Keys) { $q[$k] = $Query[$k] } }
    $skip = 0
    $count = 0
    while ($true) {
        $size = $PageSize
        if ($Top -gt 0) { $size = [Math]::Min($PageSize, $Top - $count) }
        $q['$top'] = $size
        $q['$skip'] = $skip
        $data = Invoke-AzDoRequest -Path $Path -Service $Service -Query $q -ApiVersion $ApiVersion -Session $Session
        $items = @()
        if ($null -ne $data -and $data.PSObject.Properties['value']) { $items = @($data.value) }
        foreach ($item in $items) { $count++; $item }
        if ($items.Count -lt $size -or ($Top -gt 0 -and $count -ge $Top)) { return }
        $skip += $items.Count
    }
}

function Get-AzDoCurrentUser {
    <# The signed-in identity (id and display name). #>
    $ctx = Get-AzDoContext
    if (-not $ctx.Session.UserId) {
        $data = Invoke-AzDoRequest -Path '_apis/connectionData' -ApiVersion ''
        $ctx.Session.UserId = $data.authenticatedUser.id
        $ctx.Session.UserName = $data.authenticatedUser.providerDisplayName
    }
    [pscustomobject]@{ Id = $ctx.Session.UserId; DisplayName = $ctx.Session.UserName }
}

function Resolve-AzDoIdentity {
    <# Resolve '@me', an identity ID (GUID) or an email/account name to an identity. #>
    param([Parameter(Mandatory)] [string] $Identity)
    if ($Identity -eq '@me') {
        $me = Get-AzDoCurrentUser
        return [pscustomobject]@{ Id = $me.Id; DisplayName = $me.DisplayName; UniqueName = $null }
    }
    if ($Identity -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
        return [pscustomobject]@{ Id = $Identity; DisplayName = $null; UniqueName = $null }
    }
    $data = Invoke-AzDoRequest -Service vssps -Path '_apis/identities' -Query ([ordered]@{ searchFilter = 'General'; filterValue = $Identity; queryMembership = 'None' })
    $found = @()
    if ($data -and $data.PSObject.Properties['value']) { $found = @($data.value) }
    if ($found.Count -eq 0) { throw "Could not resolve identity '$Identity'. Use an email address, an identity ID, or @me." }
    $i = $found[0]
    $unique = $null
    if ($i.PSObject.Properties['properties'] -and $i.properties.PSObject.Properties['Account']) { $unique = $i.properties.Account.'$value' }
    [pscustomobject]@{ Id = $i.id; DisplayName = $i.providerDisplayName; UniqueName = $unique }
}

function Assert-AzDoConfirmed {
    <#
    Destructive operations never prompt (agents run non-interactively); they refuse until -Yes is passed,
    which the agent does only after the user confirms in the conversation.
    #>
    param([bool] $Yes, [string] $Action)
    if (-not $Yes) {
        throw "Confirmation required: $Action. Confirm with the user, then re-run with -Yes."
    }
}

function Assert-AzDoCloud {
    param([string] $Feature)
    $org = (Get-AzDoContext).Organization
    $h = ([uri]$org).Host
    if ($h -ne 'dev.azure.com' -and $h -notlike '*.visualstudio.com' -and -not $env:AZDO_PWSH_ALLOW_NONCLOUD) {
        throw "$Feature is only available on Azure DevOps Services (dev.azure.com), not on Azure DevOps Server."
    }
}
