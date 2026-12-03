Describe 'Wiki' {
    $wikiId = 'wwwwwwww-0000-0000-0000-000000000001'
    $oneWiki = @{ count = 1; value = @(@{ id = $wikiId; name = 'proj.wiki'; type = 'projectWiki'; remoteUrl = 'https://x/proj/_wiki/wikis/proj.wiki' }) }
    $twoWikis = @{ count = 2; value = @(
            @{ id = $wikiId; name = 'proj.wiki'; type = 'projectWiki' },
            @{ id = 'wwwwwwww-0000-0000-0000-000000000002'; name = 'Team Docs'; type = 'codeWiki' }
        ) }
    $pagesBase = "^/org/proj/_apis/wiki/wikis/$wikiId/pages\?"

    function Mock-StartProcess {
        $global:AzDoTestOpened = New-Object System.Collections.ArrayList
        function global:Start-Process { param($FilePath) [void]$global:AzDoTestOpened.Add($FilePath) }
    }
    function Remove-StartProcessMock {
        Remove-Item -Path Function:\Start-Process -ErrorAction SilentlyContinue
    }

    It 'lists the wikis of the default or given project' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $twoWikis
        Add-Route $Server -Pattern '^/org/Other Proj/_apis/wiki/wikis\?' -Body @{ value = @() }
        Assert-Equal 2 @(Get-AzDoWiki).Count
        Assert-Equal 0 @(Get-AzDoWiki -Project 'Other Proj').Count
    }

    It 'shows a wiki: auto-resolves only when unique, matches ID, exact or normalized name' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $oneWiki
        Assert-Equal 'proj.wiki' (Resolve-AzDoWiki).name
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $twoWikis
        Assert-Throws { Resolve-AzDoWiki } -Like '*Multiple wikis found*-Wiki*'
        Assert-Equal 'codeWiki' (Resolve-AzDoWiki 'team-docs').type
        Assert-Equal 'proj.wiki' (Resolve-AzDoWiki -Id $wikiId).name
        Assert-Throws { Resolve-AzDoWiki 'Nope' } -Like "*Wiki 'Nope' not found*"
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body @{ value = @() }
        Assert-Throws { Resolve-AzDoWiki } -Like '*No wikis found in project proj*'
    }

    It 'lists one level of sub pages from the root by default' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $oneWiki
        Add-Route $Server -Pattern $pagesBase -Body @{ id = 1; path = '/'; subPages = @(@{ id = 2; path = '/Home' }, @{ id = 3; path = '/Getting Started' }) }
        $pages = @(Get-AzDoWikiPage)
        Assert-Equal 2 $pages.Count
        Assert-Equal '/Getting Started' $pages[1].path
        $q = (Get-Requests $Server -Pattern '/pages')[0].PathAndQuery
        Assert-True ($q -match 'path=/(&|$)' -and $q -match 'recursionLevel=oneLevel') "query was $q"
    }

    It 'falls back to a normalized (dash/space, case-insensitive) path search when the exact path is missing' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $oneWiki
        Add-Route $Server -Pattern ($pagesBase + 'path=/&') -Body @{ path = '/'; subPages = @(@{ path = '/Docs' }) }
        Add-Route $Server -Pattern ($pagesBase + 'path=/Docs&') -Body @{ path = '/Docs'; subPages = @(@{ path = '/Docs/Getting Started' }) }
        Add-Route $Server -Pattern ($pagesBase + 'path=/Docs/Getting Started&recursionLevel=oneLevel') -Body @{ path = '/Docs/Getting Started'; subPages = @() }
        Add-Route $Server -Pattern ($pagesBase + 'path=/docs/getting-started&') -Status 404 -Body @{ message = 'not found' }
        Add-Route $Server -Pattern ($pagesBase + 'path=/Docs/Getting Started&includeContent=true') -Body @{ id = 7; path = '/Docs/Getting Started'; content = '# Hello'; remoteUrl = 'https://x/page/7' }
        $page = Get-AzDoWikiPageContent '/docs/getting-started'
        Assert-Equal '# Hello' $page.content
        Assert-Equal '/Docs/Getting Started' $page.path
        Mock-StartProcess
        try { $url = Get-AzDoWikiPageContent '/docs/getting-started' -Web } finally { Remove-StartProcessMock }
        Assert-Equal 'https://x/page/7' $url
        Assert-Equal 'https://x/page/7' $global:AzDoTestOpened[0]
        Assert-Throws { Get-AzDoWikiPageContent '/missing' } -Like '*Page not found: /missing*'
    }

    It 'downloads a page to a derived file name, refusing to overwrite unless asked' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $oneWiki
        Add-Route $Server -Pattern ($pagesBase + 'path=/Guides/Setup&includeContent=true') -Body @{ path = '/Guides/Setup'; content = "Caf$([char]0xE9) docs" }
        $dir = Join-Path $env:AZDO_PWSH_HOME 'wiki-out'
        $file = Save-AzDoWikiPage '/Guides/Setup' -Dir $dir
        $expected = Join-Path $dir 'Setup.md'
        Assert-Equal $expected $file.FullName
        $bytes = [IO.File]::ReadAllBytes($expected)
        Assert-Equal "Caf$([char]0xE9) docs" ([Text.Encoding]::UTF8.GetString($bytes))
        Assert-True ($bytes[0] -ne 0xEF) 'file must not start with a BOM'
        Assert-Throws { Save-AzDoWikiPage '/Guides/Setup' -Dir $dir } -Like '*File already exists*-Overwrite*'
        [IO.File]::WriteAllText($expected, 'old')
        Save-AzDoWikiPage '/Guides/Setup' -Dir $dir -Overwrite | Out-Null
        Assert-Equal "Caf$([char]0xE9) docs" ([IO.File]::ReadAllText($expected))
        Save-AzDoWikiPage '/Guides/Setup' -Dir $dir -Name 'custom.txt' | Out-Null
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'custom.txt'))
    }

    It 'downloads the root page as index.md and rejects pages without content' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $oneWiki
        Add-Route $Server -Pattern ($pagesBase + 'path=/&includeContent=true') -Body @{ path = '/'; content = 'root' }
        Add-Route $Server -Pattern ($pagesBase + 'path=/Empty&includeContent=true') -Body @{ path = '/Empty' }
        $dir = Join-Path $env:AZDO_PWSH_HOME 'wiki-root'
        Assert-Equal 'index.md' (Save-AzDoWikiPage '/' -Dir $dir).Name
        Assert-Throws { Save-AzDoWikiPage '/Empty' -Dir $dir } -Like '*Page /Empty has no content*'
    }

    It 'searches wiki content with the default limit and returns de-duplicated snippets' {
        Reset-Test
        Add-Route $Server -Method POST -Pattern '^/org/proj/_apis/search/wikisearchresults\?' -Body @{ count = 1; results = @(
                @{ path = '/Deploy'; wiki = @{ name = 'proj.wiki' }; hits = @(
                        @{ highlights = @('use the <highlighthit>API key</highlighthit>', 'use the <highlighthit>API key</highlighthit>') },
                        @{ highlights = @('  ') }
                    ) }
            ) }
        $r = @(Search-AzDoWiki 'API key')
        Assert-Equal 1 $r.Count
        Assert-Equal '/Deploy' $r[0].Path
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal 'API key' $body.searchText
        Assert-Equal 3 $body.'$top'
        $r = @(Search-AzDoWiki 'API key' -ShowContents -Limit 10)
        Assert-Equal 'proj.wiki' $r[0].Wiki
        Assert-Equal 1 @($r[0].Snippets).Count
        Assert-Equal 'use the API key' @($r[0].Snippets)[0]
        Assert-Equal 10 (Get-RequestJson (Get-Requests $Server -Method POST)[1]).'$top'
    }

    It 'moves a page from its resolved path to the new path' {
        Reset-Test
        Add-Route $Server -Pattern '^/org/proj/_apis/wiki/wikis\?' -Body $twoWikis
        $pages2 = '^/org/proj/_apis/wiki/wikis/wwwwwwww-0000-0000-0000-000000000002/pages\?'
        Add-Route $Server -Pattern ($pages2 + 'path=/Old-Name&') -Status 404 -Body @{ message = 'nope' }
        Add-Route $Server -Pattern ($pages2 + 'path=/&') -Body @{ path = '/'; subPages = @(@{ path = '/Old Name' }) }
        Add-Route $Server -Method POST -Pattern '^/org/proj/_apis/wiki/wikis/wwwwwwww-0000-0000-0000-000000000002/pagemoves\?' -Body @{ path = '/Old Name'; newPath = '/New-Name'; page = @{ path = '/New-Name' } }
        $m = Move-AzDoWikiPage '/Old-Name' '/New-Name' -Wiki 'Team Docs'
        Assert-Equal '/New-Name' $m.newPath
        $body = Get-RequestJson (Get-Requests $Server -Method POST)[0]
        Assert-Equal '/Old Name' $body.path
        Assert-Equal '/New-Name' $body.newPath
    }
}
