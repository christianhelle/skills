# Migration - PowerShell backend

Migration is experimental. The project and batch helpers implement all documented phases at the upstream migration's limited fidelity, but have only been exercised with local fixtures. Live Azure DevOps interoperability and non-Windows execution have not been verified.

| azdocli | PowerShell |
|---------|------------|
| `migrate project` | `Invoke-AzDoMigrateProject -SourceProfile S -TargetProfile T -Source P [-Target P]` |
| `migrate batch` | `Invoke-AzDoMigrateBatch -Config manifest.json` |

Use separately configured source and target profiles as described in [setup](../../POWERSHELL.md#signing-in-equivalent-of-azdocli-login). A dry run still reads the configured services and writes local reports and exports; it does not write to the target. For example, with permission to read the projects:

```powershell
Import-Module '<skill-dir>/scripts/AzDo'
Invoke-AzDoMigrateProject -SourceProfile src -TargetProfile dst `
    -Source 'OldProject' -Target 'NewProject' -DryRun -OutputDir .\migration-dry-run
```

`-Phases` and `-SkipPhases` accept phase names as arrays or comma-separated strings. Some phases require earlier phases or saved ID maps. `-CreateTarget` allows a missing target project to be created using a compatible existing target process. Real runs require prior user confirmation and `-Yes`; inspect the target before retrying any write whose outcome is unknown.

The output directory contains a source-specific folder with `report.md`, `report.json` (state by default), and exports. Treat these files as sensitive: exports may contain project data and unmarked secrets. `-Resume` requires the original `-OutputDir` or `-StateFile`; state is bound to the project identities and dry-run mode, so a dry-run state cannot be reused for a real migration. The `-Concurrency` option is accepted as a bound, but processing currently runs sequentially.

Batch manifests use source/target profiles, a `projects` array, optional `default_options`, and per-project `options`. For example:

```json
{
  "source_profile": "src",
  "target_profile": "dst",
  "output_dir": "migration-batch",
  "default_options": { "phases": ["process", "areas"] },
  "projects": [{ "source": "OldProject", "target": "NewProject" }]
}
```

Run `Invoke-AzDoMigrateBatch -Config .\manifest.json -DryRun` after obtaining permission for the service reads. `-FailFast`, `-Resume`, and `-Yes` are also supported; batch resume requires `output_dir` in the manifest.

## Important limitations

- Process customization is a placeholder export, not an import. Service connections, test plans, and dashboards are exported for manual recreation. Team memberships, permissions, identities, and full work-item history are not migrated.
- Repositories and project wikis are copied only to empty targets using atomic Git pushes. The target server must support atomic pushes; a newly created wiki may already be nonempty and therefore be refused. Git LFS objects and published code wikis are not migrated.
- Attachment URLs must match the source organization authority and path; legitimate Azure DevOps aliases may be rejected. A failed attachment phase blocks dependent comments.
- Active pull requests are recreated without their reviews, discussions, labels, links, or completion options; closed pull requests are archived. Pipelines need manual dependency and secret review. Classic definitions retain triggers that may start runs on the target, and exports can contain unmarked sensitive values.
- Review the reports and warnings for omissions and manual follow-up. The [parity contract](../POWERSHELL-PARITY.md#experimental-migration) lists each phase and upstream exclusions; matching those exclusions is not a full-fidelity migration.
