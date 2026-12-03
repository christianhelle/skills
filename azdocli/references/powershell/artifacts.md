# Azure Artifacts - PowerShell backend

| azdocli | PowerShell |
|---|---|
| `artifacts feeds list` | `Get-AzDoArtifactFeed` |
| `artifacts packages list` | `Get-AzDoArtifactPackage -Feed F [-Protocol P] [-Name N]` |
| `artifacts packages versions` | `Get-AzDoArtifactPackageVersion -Feed F -Name N [-Protocol P]` |
| `artifacts universal download` | `Save-AzDoUniversalPackage -Feed F -Name N -Version V -Path P [-FileFilter G]` |
| `artifacts universal publish` | **Not implemented.** `Publish-AzDoUniversalPackage` always throws before uploading. |

Every function accepts `-Scope organization|project` and `-Project`.
Organization scope is the default even when a default project is configured.
An explicit project implies project scope; `-Scope project` alone uses the
configured project. Packages and versions follow skip pages. Version lookup
matches the whole package name case-insensitively and rejects ambiguity;
`-Protocol` disambiguates equal names across package types.

```powershell
Get-AzDoArtifactFeed -Project MyProject
Get-AzDoArtifactPackage -Feed tools -Protocol upack -Name cli
Get-AzDoArtifactPackageVersion -Feed tools -Name cli
Save-AzDoUniversalPackage -Feed tools -Name cli -Version 1.2.3 -Path .\cli -FileFilter '*.dll'
```

Native download needs Azure DevOps Services, not Server. It uses no
ArtifactTool, Azure CLI, downloaded libraries or executables.
It resolves the manifest and dedup nodes, reassembles chunks, and decompresses
plain LZ77 XPRESS blobs. Signed download URLs receive no PAT. Discovered
service authorities must match the organization's standard `pkgs` and `vsblob`
service hosts; unexpected hosts fail explicitly rather than receiving credentials.
Custom service-host discovery is not supported.

Filters use case-sensitive `*` (including directory separators) and `?`
against package-relative paths. No matches are an error.
Empty files/directories are preserved; directories are omitted with a filter.
Unsafe manifest paths and writes through symbolic links/junctions are refused.
Each file is downloaded to a temporary sibling and its declared length checked
before replacing the destination. A failure can leave earlier completed files,
but never reports a successful package transfer. Content hashes are not
validated, matching upstream. Referenced manifests and nested dedup nodes are
outside upstream's current download support.

Publishing remains blocked on a verified upload/retention wire contract and
independent fixtures. Use azdocli only where permitted; do not download helpers
or attempt to bypass enterprise policy.

Offline evidence: `tests/Artifacts.Tests.ps1`, including a published MS-XCA
example and a Windows-compressed independent vector. Azure service
interoperability, realistic package sizes and non-Windows execution remain
unverified locally; fixtures are not a substitute for authorized live checks.
