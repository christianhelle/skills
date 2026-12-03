# Wiki: project wikis and wiki pages (azdocli wiki ...).

function ConvertTo-WikiNormalizedNameInternal {
    param([string] $Name)
    $Name.Replace('-', ' ').ToLowerInvariant()
}

function Get-WikiPropertyInternal {
    param($Object, [string] $Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    $null
}

function Get-WikiPageInternal {
    param([string] $Project, [string] $WikiId, [string] $Path, [switch] $OneLevel, [switch] $IncludeContent)
    $q = [ordered]@{ path = $Path }
    if ($OneLevel) { $q['recursionLevel'] = 'oneLevel' }
    if ($IncludeContent) { $q['includeContent'] = $true }
    $p = (ConvertTo-AzDoSegment $Project) + '/_apis/wiki/wikis/' + (ConvertTo-AzDoSegment $WikiId) + '/pages'
    Invoke-AzDoRequest -Path $p -Query $q
}

function Find-WikiNormalizedPathInternal {
    param([string] $Project, [string] $WikiId, [string] $Path)
    $target = ConvertTo-WikiNormalizedNameInternal $Path
    $stack = New-Object System.Collections.Stack
    $stack.Push('/')
    while ($stack.Count -gt 0) {
        $current = [string]$stack.Pop()
        $page = Get-WikiPageInternal -Project $Project -WikiId $WikiId -Path $current -OneLevel
        foreach ($sub in @(Get-WikiPropertyInternal $page 'subPages')) {
            $subPath = Get-WikiPropertyInternal $sub 'path'
            if (-not $subPath) { continue }
            if ((ConvertTo-WikiNormalizedNameInternal $subPath) -ceq $target) { return $subPath }
            $stack.Push($subPath)
        }
    }
    throw "Page not found: $Path"
}

function Get-WikiPageWithContentInternal {
    param([string] $Project, [string] $WikiId, [string] $Path)
    try {
        return Get-WikiPageInternal -Project $Project -WikiId $WikiId -Path $Path -IncludeContent
    } catch {
        Write-Verbose "Exact page path '$Path' failed ($($_.Exception.Message)); searching for a normalized match."
    }
    $found = Find-WikiNormalizedPathInternal -Project $Project -WikiId $WikiId -Path $Path
    try {
        Get-WikiPageInternal -Project $Project -WikiId $WikiId -Path $found -IncludeContent
    } catch {
        throw "Failed to get page: $Path"
    }
}

function Resolve-WikiInternal {
    param([string] $Project, [string] $Wiki, [string] $Option = '-Wiki')
    $wikis = @(Get-AzDoWiki -Project $Project)
    if ($wikis.Count -eq 0) { throw "No wikis found in project $Project" }
    if ($Wiki) {
        foreach ($w in $wikis) { if ($w.id -and [string]$w.id -eq $Wiki) { return $w } }
        foreach ($w in $wikis) { if ($w.name -and $w.name -ceq $Wiki) { return $w } }
        $n = ConvertTo-WikiNormalizedNameInternal $Wiki
        foreach ($w in $wikis) { if ($w.name -and (ConvertTo-WikiNormalizedNameInternal $w.name) -ceq $n) { return $w } }
        throw "Wiki '$Wiki' not found"
    }
    if ($wikis.Count -eq 1) { return $wikis[0] }
    throw "Multiple wikis found. Please specify which one to use with $Option"
}

function Resolve-WikiIdInternal {
    param([string] $Project, [string] $Wiki)
    $w = Resolve-WikiInternal -Project $Project -Wiki $Wiki
    if (-not $w.id) { throw 'Wiki ID is missing' }
    [string]$w.id
}

function Get-AzDoWiki {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki list
    .DESCRIPTION
    Lists the wikis of a project (default project when -Project is omitted).
    .EXAMPLE
    Get-AzDoWiki | Select-Object id, name, type
    #>
    [CmdletBinding()]
    param([string] $Project)
    $proj = Resolve-AzDoProject $Project
    $data = Invoke-AzDoRequest -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/wiki/wikis')
    if ($null -ne $data -and $data.PSObject.Properties['value']) { $data.value }
}

function Resolve-AzDoWiki {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki show
    .DESCRIPTION
    Shows one wiki by ID or name (exact, then case-insensitive with dashes and spaces treated alike).
    Without -Id it auto-resolves only when the project has exactly one wiki.
    .EXAMPLE
    Resolve-AzDoWiki
    .EXAMPLE
    Resolve-AzDoWiki MyWiki
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)] [Alias('Wiki')] [string] $Id,
        [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    Resolve-WikiInternal -Project $proj -Wiki $Id
}

function Get-AzDoWikiPage {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki page list
    .DESCRIPTION
    Lists the direct sub pages of -Path (default '/'). Falls back to a normalized path search
    (case-insensitive, dashes and spaces alike) when the exact path does not exist.
    .EXAMPLE
    Get-AzDoWikiPage
    .EXAMPLE
    Get-AzDoWikiPage /Home -Wiki MyWiki
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)] [string] $Path = '/',
        [string] $Wiki,
        [string] $Project
    )
    if (-not $Path) { $Path = '/' }
    $proj = Resolve-AzDoProject $Project
    $wikiId = Resolve-WikiIdInternal -Project $proj -Wiki $Wiki
    $page = $null
    try {
        $page = Get-WikiPageInternal -Project $proj -WikiId $wikiId -Path $Path -OneLevel
    } catch {
        if ($Path -eq '/') { throw "Failed to list pages at path: $Path ($($_.Exception.Message))" }
        $found = Find-WikiNormalizedPathInternal -Project $proj -WikiId $wikiId -Path $Path
        $page = Get-WikiPageInternal -Project $proj -WikiId $wikiId -Path $found -OneLevel
    }
    $subPages = Get-WikiPropertyInternal $page 'subPages'
    if ($subPages) { $subPages }
}

function Get-AzDoWikiPageContent {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki page show
    .DESCRIPTION
    Returns the page (path, id, content, remoteUrl...). The page text is in .content.
    -Web opens the page in the browser and returns its URL.
    .EXAMPLE
    (Get-AzDoWikiPageContent /Getting-Started).content
    .EXAMPLE
    Get-AzDoWikiPageContent /Getting-Started -Web
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string] $Path,
        [string] $Wiki,
        [string] $Project,
        [switch] $Web
    )
    $proj = Resolve-AzDoProject $Project
    $wikiId = Resolve-WikiIdInternal -Project $proj -Wiki $Wiki
    $page = Get-WikiPageWithContentInternal -Project $proj -WikiId $wikiId -Path $Path
    if ($Web) {
        $url = Get-WikiPropertyInternal $page 'remoteUrl'
        if (-not $url) { Write-Warning 'Web URL not available for this page.'; return }
        Start-Process -FilePath $url
        return $url
    }
    if ($null -eq (Get-WikiPropertyInternal $page 'content')) { Write-Warning 'No content available for this page.' }
    $page
}

function Save-AzDoWikiPage {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki page download
    .DESCRIPTION
    Writes the page content (UTF-8, no BOM) to -Dir (default: current location, created if missing).
    The file name defaults to the last path segment plus '.md' ('index.md' for '/'); -Name overrides it.
    Refuses to replace an existing file unless -Overwrite is given. Returns the file.
    .EXAMPLE
    Save-AzDoWikiPage /Getting-Started -Dir ./docs
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string] $Path,
        [string] $Dir = '.',
        [string] $Name,
        [switch] $Overwrite,
        [string] $Wiki,
        [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    $wikiId = Resolve-WikiIdInternal -Project $proj -Wiki $Wiki
    $page = Get-WikiPageWithContentInternal -Project $proj -WikiId $wikiId -Path $Path
    $content = Get-WikiPropertyInternal $page 'content'
    if ($null -eq $content) { throw "Page $Path has no content" }

    if ($Name) { $fileName = $Name }
    else {
        $pageName = $Path.TrimStart('/').TrimEnd('/')
        if (-not $pageName -or $Path -eq '/') { $fileName = 'index.md' }
        else {
            $last = $pageName.Split('/')[-1]
            if ($last.EndsWith('.md')) { $fileName = $last } else { $fileName = "$last.md" }
        }
    }
    if (-not $Dir) { $Dir = '.' }
    $dirPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Dir)
    if (-not (Test-Path -LiteralPath $dirPath)) { [void](New-Item -ItemType Directory -Path $dirPath -Force) }
    $filePath = Join-Path $dirPath $fileName
    if ((Test-Path -LiteralPath $filePath) -and -not $Overwrite) {
        throw "File already exists: $filePath. Use -Overwrite to replace it."
    }
    [IO.File]::WriteAllText($filePath, [string]$content, (New-Object System.Text.UTF8Encoding($false)))
    Write-Verbose "Downloaded: $Path -> $filePath"
    Get-Item -LiteralPath $filePath
}

function Search-AzDoWiki {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki page search
    .DESCRIPTION
    Searches wiki content in a project (Azure DevOps Search). Returns Path and Wiki per hit, at most -Limit (default 3).
    -ShowContents adds de-duplicated content Snippets with highlight markup removed.
    .EXAMPLE
    Search-AzDoWiki 'API key'
    .EXAMPLE
    Search-AzDoWiki deploy -ShowContents -Limit 10
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string] $Query,
        [switch] $ShowContents,
        [ValidateRange(1, [int]::MaxValue)] [int] $Limit = 3,
        [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    $body = [ordered]@{ searchText = $Query; '$top' = $Limit }
    try {
        $data = Invoke-AzDoRequest -Method POST -Service almsearch -Path ((ConvertTo-AzDoSegment $proj) + '/_apis/search/wikisearchresults') -Body $body
    } catch {
        throw "Search failed: $($_.Exception.Message)"
    }
    $count = Get-WikiPropertyInternal $data 'count'
    if ($null -ne $count -and [int]$count -eq 0) { Write-Verbose 'No results found.'; return }
    foreach ($r in @(Get-WikiPropertyInternal $data 'results')) {
        if ($null -eq $r) { continue }
        $result = [ordered]@{
            Path = Get-WikiPropertyInternal $r 'path'
            Wiki = Get-WikiPropertyInternal (Get-WikiPropertyInternal $r 'wiki') 'name'
        }
        if ($ShowContents) {
            $snippets = New-Object System.Collections.ArrayList
            foreach ($hit in @(Get-WikiPropertyInternal $r 'hits')) {
                foreach ($h in @(Get-WikiPropertyInternal $hit 'highlights')) {
                    if ($null -eq $h) { continue }
                    $clean = ([string]$h).Replace('<highlighthit>', '').Replace('</highlighthit>', '').Trim()
                    if ($clean -and -not $snippets.Contains($clean)) { [void]$snippets.Add($clean) }
                }
            }
            $result.Snippets = $snippets.ToArray()
        }
        [pscustomobject]$result
    }
}

function Move-AzDoWikiPage {
    <#
    .SYNOPSIS
    Equivalent of: azdocli wiki page move
    .DESCRIPTION
    Moves or renames a page. The source path falls back to a normalized match; -NewPath is used as given.
    Returns the page move result.
    .EXAMPLE
    Move-AzDoWikiPage /Old-Name /New-Name
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string] $Path,
        [Parameter(Mandatory, Position = 1)] [string] $NewPath,
        [string] $Wiki,
        [string] $Project
    )
    $proj = Resolve-AzDoProject $Project
    $wikiId = Resolve-WikiIdInternal -Project $proj -Wiki $Wiki
    $resolved = $Path
    try {
        [void](Get-WikiPageInternal -Project $proj -WikiId $wikiId -Path $Path)
    } catch {
        $resolved = Find-WikiNormalizedPathInternal -Project $proj -WikiId $wikiId -Path $Path
    }
    $body = [ordered]@{ path = $resolved; newPath = $NewPath }
    $p = (ConvertTo-AzDoSegment $proj) + '/_apis/wiki/wikis/' + (ConvertTo-AzDoSegment $wikiId) + '/pagemoves'
    try {
        $result = Invoke-AzDoRequest -Method POST -Path $p -Body $body
    } catch {
        throw "Failed to move page: $($_.Exception.Message)"
    }
    Write-Verbose "Page moved from $resolved to $NewPath."
    $result
}
