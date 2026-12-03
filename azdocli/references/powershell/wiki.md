# Wiki - PowerShell backend

Import the module and sign in as described in [POWERSHELL.md](../../POWERSHELL.md).
`-Project` defaults to the configured project. Omit `-Wiki` only when that project
has exactly one wiki.

| azdocli | PowerShell | Parameters and behavior |
|---|---|---|
| `azdocli wiki list` | `Get-AzDoWiki` | `-Project` |
| `azdocli wiki show [ID]` | `Resolve-AzDoWiki [[-Id] ID]` | `-Wiki` aliases `-Id`; `-Project` |
| `azdocli wiki page list [PATH]` | `Get-AzDoWikiPage [[-Path] PATH]` | Root `/` by default; `-Wiki`, `-Project`; direct children |
| `azdocli wiki page show PATH [--web]` | `Get-AzDoWikiPageContent PATH [-Web]` | `-Wiki`, `-Project`; text in `.content` |
| `azdocli wiki page download PATH` | `Save-AzDoWikiPage PATH` | `-Dir` (default `.`), `-Name`, `-Overwrite`, `-Wiki`, `-Project` |
| `azdocli wiki page search QUERY` | `Search-AzDoWiki QUERY` | `-ShowContents`, `-Limit` (default 3), `-Project` |
| `azdocli wiki page move PATH NEW_PATH` | `Move-AzDoWikiPage PATH NEW_PATH` | `-Wiki`, `-Project` |

```powershell
Get-AzDoWiki | Select-Object id, name, type
Resolve-AzDoWiki MyWiki
Get-AzDoWikiPage /Home
(Get-AzDoWikiPageContent /Getting-Started).content
Get-AzDoWikiPageContent /Getting-Started -Web
Save-AzDoWikiPage /Getting-Started -Dir ./docs
Search-AzDoWiki deploy -ShowContents -Limit 10
Move-AzDoWikiPage /Old-Name /New-Name
```

Wiki resolution tries ID, exact name, then case-insensitive dash/space-normalized
name. Missing `-Wiki` on a multi-wiki project is an error. Page reads try the
exact path, then search the tree with equivalent dash/space and case handling.
For moves, only the source is normalized; the new path is used as given.

Downloads use UTF-8 without a BOM. The default name is the final path segment
plus `.md`, or `index.md` for `/`. Existing files require `-Overwrite`; pages
without content fail explicitly.

Search uses `almsearch`. Results include `Path` and `Wiki`; `-ShowContents` adds
deduplicated snippets with highlight markup removed. A missing page web URL
produces a warning instead of opening a browser.

Offline evidence: `tests/Wiki.Tests.ps1`. Live service verification has not
been run.
