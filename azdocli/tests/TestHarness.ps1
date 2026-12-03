# Dependency-free test helpers for the azdocli PowerShell backend.
# Works on Windows PowerShell 5.1 and PowerShell 7+.

$script:TestResults = New-Object System.Collections.ArrayList

function Describe {
    param([string] $Name, [scriptblock] $Body)
    Write-Host "== $Name" -ForegroundColor Cyan
    & $Body
}

function It {
    param([string] $Name, [scriptblock] $Body)
    try {
        & $Body
        [void]$script:TestResults.Add([pscustomobject]@{ Name = $Name; Passed = $true; Error = $null })
        Write-Host "  [pass] $Name" -ForegroundColor Green
    } catch {
        $detail = $_.Exception.Message
        if ($_.InvocationInfo -and $_.InvocationInfo.ScriptLineNumber) {
            $detail = "$detail ($($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber))"
        }
        [void]$script:TestResults.Add([pscustomobject]@{ Name = $Name; Passed = $false; Error = $detail })
        Write-Host "  [FAIL] $Name`n         $detail" -ForegroundColor Red
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string] $Because = '')
    if (($null -eq $Expected) -ne ($null -eq $Actual) -or -not ($Expected -eq $Actual)) {
        throw "Expected <$Expected> but got <$Actual>. $Because"
    }
}

function Assert-True {
    param($Condition, [string] $Because = 'condition was false')
    if (-not $Condition) { throw "Assertion failed: $Because" }
}

function Assert-Throws {
    param([scriptblock] $Body, [string] $Like = '*')
    $thrown = $null
    try { & $Body } catch { $thrown = $_ }
    if (-not $thrown) { throw "Expected an error like '$Like' but nothing was thrown" }
    if ($thrown.Exception.Message -notlike $Like) {
        throw "Expected an error like '$Like' but got '$($thrown.Exception.Message)'"
    }
}

function Get-TestSummary {
    $failed = @($script:TestResults | Where-Object { -not $_.Passed })
    [pscustomobject]@{ Total = $script:TestResults.Count; Failed = $failed.Count; Failures = $failed }
}

# ---------------------------------------------------------------------------
# Local HTTP fixture server. Routes are plain data so they can cross runspaces.
# ---------------------------------------------------------------------------

function Start-FixtureServer {
    $listener = $null
    $port = $null
    for ($attempt = 0; $attempt -lt 20 -and -not $port; $attempt++) {
        $candidate = Get-Random -Minimum 20000 -Maximum 60000
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://localhost:$candidate/")
        try { $listener.Start(); $port = $candidate } catch { $listener.Close() }
    }
    if (-not $port) { throw 'Could not start fixture server' }

    $state = [hashtable]::Synchronized(@{
        Routes   = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        Requests = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        Listener = $listener
    })

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('state', $state)
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        while ($state.Listener.IsListening) {
            try { $ctx = $state.Listener.GetContext() } catch { break }
            $req = $ctx.Request
            $ms = New-Object System.IO.MemoryStream
            $req.InputStream.CopyTo($ms)
            $bytes = $ms.ToArray()
            $headers = @{}
            foreach ($k in $req.Headers.AllKeys) { $headers[$k] = $req.Headers[$k] }
            $record = [pscustomobject]@{
                Method       = $req.HttpMethod
                Path         = [uri]::UnescapeDataString($req.Url.AbsolutePath)
                PathAndQuery = [uri]::UnescapeDataString($req.Url.PathAndQuery)
                RawUrl       = $req.RawUrl
                Headers      = $headers
                Body         = [System.Text.Encoding]::UTF8.GetString($bytes)
                BodyBytes    = $bytes
            }
            [void]$state.Requests.Add($record)

            $route = $null
            foreach ($r in @($state.Routes)) {
                if ($r.Method -ne '*' -and $r.Method -ne $record.Method) { continue }
                if ($record.PathAndQuery -notmatch $r.Pattern) { continue }
                if ($r.Remaining -eq 0) { continue }
                $route = $r
                break
            }
            $resp = $ctx.Response
            try {
                if (-not $route) {
                    $resp.StatusCode = 404
                    $msg = 'No fixture route for ' + $record.Method + ' ' + $record.PathAndQuery.Replace('"', "'").Replace('\', '/')
                    $payload = [System.Text.Encoding]::UTF8.GetBytes('{"message":"' + $msg + '"}')
                    $resp.ContentType = 'application/json'
                } else {
                    if ($route.Remaining -gt 0) { $route.Remaining-- }
                    $resp.StatusCode = $route.Status
                    foreach ($hk in $route.Headers.Keys) {
                        if ($hk -eq 'Location') { $resp.RedirectLocation = $route.Headers[$hk] }
                        else { $resp.AddHeader($hk, $route.Headers[$hk]) }
                    }
                    $resp.ContentType = $route.ContentType
                    $payload = $route.Bytes
                }
                $resp.ContentLength64 = $payload.Length
                if ($payload.Length -gt 0) { $resp.OutputStream.Write($payload, 0, $payload.Length) }
            } catch {
            } finally {
                try { $resp.Close() } catch { }
            }
        }
    })
    $handle = $ps.BeginInvoke()

    [pscustomobject]@{
        BaseUrl    = "http://localhost:$port"
        Port       = $port
        State      = $state
        PowerShell = $ps
        Handle     = $handle
        Runspace   = $runspace
    }
}

function Stop-FixtureServer {
    param($Server)
    try { $Server.State.Listener.Stop(); $Server.State.Listener.Close() } catch { }
    try { $Server.PowerShell.Stop() } catch { }
    try { $Server.PowerShell.Dispose(); $Server.Runspace.Dispose() } catch { }
}

function Add-Route {
    <#
    Register a canned response. -Pattern is a regex matched against the
    unescaped path and query. -Body objects are serialized to JSON.
    -Times limits how many requests the route answers (default unlimited).
    Newest routes win so a test can override a shared default.
    #>
    param(
        [Parameter(Mandatory, Position = 0)] $Server,
        [string] $Method = 'GET',
        [Parameter(Mandatory)] [string] $Pattern,
        $Body = $null,
        [int] $Status = 200,
        [hashtable] $Headers = @{},
        [string] $ContentType = 'application/json; charset=utf-8',
        [byte[]] $Bytes,
        [int] $Times = -1
    )
    if ($PSBoundParameters.ContainsKey('Bytes')) {
        $payload = $Bytes
    } elseif ($null -eq $Body) {
        $payload = New-Object byte[] 0
    } elseif ($Body -is [string]) {
        $payload = [System.Text.Encoding]::UTF8.GetBytes($Body)
    } else {
        $payload = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 30 -Compress))
    }
    $route = [hashtable]::Synchronized(@{
        Method = $Method; Pattern = $Pattern; Status = $Status; Headers = $Headers
        ContentType = $ContentType; Bytes = $payload; Remaining = $Times
    })
    $Server.State.Routes.Insert(0, $route)
}

function Clear-Fixture {
    param($Server)
    $Server.State.Routes.Clear()
    $Server.State.Requests.Clear()
}

function Get-Requests {
    param($Server, [string] $Method, [string] $Pattern = '.')
    @($Server.State.Requests | Where-Object {
        (-not $Method -or $_.Method -eq $Method) -and $_.PathAndQuery -match $Pattern
    })
}

function Get-RequestJson {
    param($Request)
    ConvertFrom-Json $Request.Body
}

function New-TestHome {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('azdo-pwsh-test-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $dir)
    $dir
}

function Reset-Test {
    <# Fresh fixture routes and a fresh sign-in as organization 'org' with default project $Project. #>
    param([string] $Project = 'proj')
    Clear-Fixture $Server
    Disconnect-AzDo -All
    Connect-TestOrganization $Server -Project $Project
    $Server.State.Requests.Clear()
}

function Connect-TestOrganization {
    <# Connects the module to the fixture server as organization 'org'. #>
    param($Server, [string] $Project = 'proj', [string] $UserId = '11111111-1111-1111-1111-111111111111')
    Add-Route $Server -Pattern '^/org/_apis/connectionData' -Body @{
        authenticatedUser = @{ id = $UserId; providerDisplayName = 'Test User'; properties = @{ Account = @{ '$value' = 'test@example.com' } } }
    }
    $pat = ConvertTo-SecureString 'test-pat' -AsPlainText -Force
    Connect-AzDo -Organization "$($Server.BaseUrl)/org" -Pat $pat | Out-Null
    if ($Project) { Set-AzDoDefaultProject -Name $Project | Out-Null }
}
