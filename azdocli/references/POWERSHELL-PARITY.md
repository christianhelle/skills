# PowerShell fallback parity contract

**Status: partial implementation; full fallback parity is not delivered.**

This inventory defines the compatibility target, not proof that every operation
works. The domain helpers and experimental migration have offline fixture
coverage, but full parity and live interoperability remain unverified. Do not
advertise full parity or select an unimplemented operation.

| Delivered area | Implementation | Recipe | Offline evidence |
|---|---|---|---|
| Connection/configuration and transport | `scripts/AzDo/Core.ps1` | [Setup](../POWERSHELL.md) | `tests/Core.Tests.ps1` (20 scenarios) |
| Projects, teams, members and processes | `scripts/AzDo/Projects.ps1` | [Projects](powershell/projects.md) | `tests/Projects.Tests.ps1` (10 scenarios) |
| User entitlements | `scripts/AzDo/Users.ps1` | [Users](powershell/users.md) | `tests/Users.Tests.ps1` (9 scenarios) |
| Wiki | `scripts/AzDo/Wiki.ps1` | [Wiki](powershell/wiki.md) | `tests/Wiki.Tests.ps1` (8 scenarios) |
| Repositories and Git clone | `scripts/AzDo/Repos.ps1` | [Repositories](powershell/repos.md) | `tests/Repos.Tests.ps1` (13 scenarios) |
| Pull requests, review and linked work items | `scripts/AzDo/PullRequests.ps1` | [Pull requests](powershell/pull-requests.md) | `tests/PullRequests.Tests.ps1` (17 scenarios) |
| Pipelines, runs and configuration reads | `scripts/AzDo/Pipelines.ps1` | [Pipelines](powershell/pipelines.md) | `tests/Pipelines.Tests.ps1` (12 scenarios) |
| Classic releases and build selection | `scripts/AzDo/Releases.ps1` | [Releases](powershell/releases.md) | `tests/Releases.Tests.ps1` (5 scenarios) |
| Artifact browsing and native Universal Package download | `scripts/AzDo/Artifacts.ps1`, `scripts/AzDo/Xpress.ps1` | [Artifacts](powershell/artifacts.md) | `tests/Artifacts.Tests.ps1` (11 scenarios, including an explicit unsupported-publish gate) |
| Work items, attachments, links, history, queries and backlogs | `scripts/AzDo/Boards.ps1` | [Boards](powershell/boards.md) | `tests/Boards.Tests.ps1` (19 scenarios) |
| Sprint summaries/capacity and project/team area/iteration settings | `scripts/AzDo/Planning.ps1` | [Planning](powershell/planning.md) | `tests/Planning.Tests.ps1` (15 scenarios) |
| Experimental project and batch migration | `scripts/AzDo/Migration*.ps1` | [Migration](powershell/migration.md) | `tests/Migration.Tests.ps1` (43 scenarios) |

All 182 offline scenarios pass locally on PowerShell 7.7.0 and Windows
PowerShell 5.1. This records tested behavior, not exhaustive option coverage or
live interoperability. Universal Package publishing remains unimplemented.

Connection evidence: `scripts/AzDo/Core.ps1` and `tests/Core.Tests.ps1` cover PAT
sign-in, named profiles, protected Windows persistence, default projects,
credential isolation, empty binary uploads, response content headers and
connection-aware paging and credential-echo redaction. All 20 core scenarios pass locally on PowerShell 7.7.0
and Windows PowerShell 5.1. Live-service and macOS/Linux runs are **not run**.
Universal Package publishing remains blocked by the protocol feasibility gate
below.

## Baseline

- Application reference: [REFERENCE.md](../REFERENCE.md).
- Reference's last modifying commit: `851c24219c5d144bb5d29b788797d4b136092d28`.
- Reference Git blob: `024b74d08b3ab9ba6120bfcf19fbea40cb134b1e`.
- Upstream implementation inspected: `christianhelle/azdocli` at
  `f36a02f5f88da00e35a13e72803ed71a6a552737`.
- Coverage means equivalent conversational workflows, defaults, filters,
  confirmations, errors, and results, not an identical command parser or
  byte-for-byte terminal/JSON/YAML/Markdown output.
- Application installation and self-update are backend-specific, not
  PowerShell features to reimplement.

Every command below inherits **all** arguments, options, aliases, defaults,
validation rules, and limitations in its linked reference section. The
behavior column highlights risks; it does not narrow that option contract.
Grouped reference tables are expanded into individual operations here.

Unless evidence is explicitly recorded, rows have implementation, example and
behavioral-test evidence **pending**, and live-service verification **not run**.
Replace those statuses with actual file/entry-point/test references as vertical
slices are completed. A successful documentation inventory check is not
behavioral parity.

## Cross-cutting behavior

| Requirement | Contract |
|---|---|
| Runtime | PowerShell 7 on Windows/macOS/Linux; Windows PowerShell 5.1 |
| Backend selection | Prefer a runnable azdocli; fallback when missing, demonstrably execution-blocked, or explicitly requested |
| No installation loop | Do not try installers or package managers before fallback on managed machines |
| Service failures | Authentication, authorization, network, and server failures remain visible; do not disguise them by switching backends |
| Writes | Choose backend before writing; never automatically replay an ambiguous mutation |
| Credentials | PAT, locally prompted, session-only by default; named profiles; optional available OS-protected persistence; no plaintext store |
| Isolation | Separate credential/config store; never modify azdocli's encrypted files |
| Deployments | Services and Server within the same feature limitations as the application |
| HTTP | Correct service host/collection/project paths, encoding, API versions, paging, UTF-8 bodies, and sanitized failures |
| Enterprise policy | Honor proxies, certificates, execution policy, and approved PowerShell/.NET; no policy bypass, elevation, TLS bypass, or downloaded helpers |
| Git | Existing approved Git for clone/mirror workflows; no credentials in process arguments or migration artifacts |
| Results | Native PowerShell objects or JSON may represent equivalent results; do not expose secrets |
| Validation | Public recipes and helper entry points exercised through local HTTP fixtures and filesystem effects; independent protocol vectors for packages |

## Connection and configuration

Contract: [Authentication and config](../REFERENCE.md#authentication--config).

| Operation | Behavior to preserve |
|---|---|
| `login` | Organization/collection URL and locally prompted PAT; default or named profile |
| `logout` | Remove fallback credentials/config without touching application credentials |
| `project` | Show or set default project; project survives login and is cleared by logout |
| `check-update`, `update`, `--version` | Application-only; fallback must not install/update applications |
| `--output`, `--no-update-check` | Equivalent consumable results; no fallback self-update check or renderer-compatibility promise |

## Repositories and pull requests

| Operation | Reference contract | Behavior to preserve |
|---|---|---|
| `repos create` | [create](../REFERENCE.md#azdocli-repos-create) | Required name; configured project |
| `repos list` | [list](../REFERENCE.md#azdocli-repos-list) | Project scope |
| `repos show` | [show](../REFERENCE.md#azdocli-repos-show) | Documented repository-name input |
| `repos delete` | [delete](../REFERENCE.md#azdocli-repos-delete) | Soft/hard deletion; confirmation |
| `repos clone` | [clone](../REFERENCE.md#azdocli-repos-clone) | Target directory, confirmation, parallel mode, concurrency 1-8, default 4 |
| `repos branches` | [branches](../REFERENCE.md#azdocli-repos-branches) | Name/ID resolution, default marker, substring filter, top |
| `repos commits` | [commits](../REFERENCE.md#azdocli-repos-commits) | Default branch, author/path filters, default top 25 |
| `repos files` | [files](../REFERENCE.md#azdocli-repos-files) | Default branch/root, recursive listing |
| `repos file` | [file](../REFERENCE.md#azdocli-repos-file) | Required path, branch selection, raw contents |
| `repos pr list` | [list](../REFERENCE.md#azdocli-repos-pr-list) | Optional repo, status, creator/reviewer, source/target, top; mine sections and votes; conflicting filters rejected |
| `repos pr show` | [show](../REFERENCE.md#azdocli-repos-pr-show) | Repo and numeric ID; browser option |
| `repos pr create` | [create](../REFERENCE.md#azdocli-repos-pr-create) | Branch prefixes, target main, title default, draft, repeatable reviewers/items/labels, autocomplete and branch deletion |
| `repos pr update` | [update](../REFERENCE.md#azdocli-repos-pr-update) | At least one edit; description file takes precedence |
| `repos pr commits` | [commits](../REFERENCE.md#azdocli-repos-pr-commits) | PR commit list |
| `repos pr work-item list` | [work-item](../REFERENCE.md#azdocli-repos-pr-work-item) | Linked item type/state/title |
| `repos pr work-item add` | [work-item](../REFERENCE.md#azdocli-repos-pr-work-item) | Repeated/comma-separated IDs; already-linked items reported/skipped |
| `repos pr work-item remove` | [work-item](../REFERENCE.md#azdocli-repos-pr-work-item) | Remove selected links |
| `repos pr complete` | [complete](../REFERENCE.md#azdocli-repos-pr-complete) | Source commit, merge strategy, deletion, autocomplete, policy bypass/reason, confirmation |
| `repos pr abandon` | [abandon](../REFERENCE.md#azdocli-repos-pr-abandon) | Confirmation |
| `repos pr reactivate` | [reactivate](../REFERENCE.md#azdocli-repos-pr-reactivate) | Reopen abandoned PR |
| `repos pr reviewers list` | [reviewers](../REFERENCE.md#azdocli-repos-pr-reviewers) | Reviewers and votes |
| `repos pr reviewers add` | [reviewers](../REFERENCE.md#azdocli-repos-pr-reviewers) | Email, identity ID, or @me; repeatable; required reviewer |
| `repos pr reviewers remove` | [reviewers](../REFERENCE.md#azdocli-repos-pr-reviewers) | Identity resolution |
| `repos pr reviewers vote` | [reviewers](../REFERENCE.md#azdocli-repos-pr-reviewers) | Current-user vote; all five documented vote values |
| `repos pr threads` | [threads](../REFERENCE.md#azdocli-repos-pr-threads) | Hide system threads unless all requested |
| `repos pr comment add` | [comment](../REFERENCE.md#azdocli-repos-pr-comment) | Plain or file/line-anchored thread |
| `repos pr comment reply` | [comment](../REFERENCE.md#azdocli-repos-pr-comment) | Existing thread, not disconnected top-level comment |
| `repos pr comment resolve` | [comment](../REFERENCE.md#azdocli-repos-pr-comment) | All documented thread statuses |

## Pipelines, releases, and artifacts

The [pipeline boundary](../REFERENCE.md#pipelines) excludes pipeline-definition
CRUD and other unsupported `az pipelines` commands from ordinary pipeline
workflows. Migration has its own creation requirements below.

| Operation | Reference contract | Behavior to preserve |
|---|---|---|
| `pipelines list` | [list](../REFERENCE.md#azdocli-pipelines-list) | Wildcard name, folder, top/order, repository/type validation |
| `pipelines show` | [show](../REFERENCE.md#azdocli-pipelines-show) | ID preferred over name; folder disambiguation; open/web |
| `pipelines run` | [run](../REFERENCE.md#azdocli-pipelines-run) | Branch/tag/commit; variables versus template parameters; open |
| `pipelines runs list` | [runs](../REFERENCE.md#azdocli-pipelines-runs) | Pipeline IDs, branch, top/order/reason/result/status/requester/tags; default first-page notice |
| `pipelines runs show` | [runs](../REFERENCE.md#azdocli-pipelines-runs) | Run ID; open/web |
| `pipelines runs artifact list` | [runs](../REFERENCE.md#azdocli-pipelines-runs) | Download URLs |
| `pipelines runs tag list` | [runs](../REFERENCE.md#azdocli-pipelines-runs) | Run tags |
| `pipelines runs logs` | [runs](../REFERENCE.md#azdocli-pipelines-runs) | Log list or raw log by ID |
| `pipelines folder list` | [folders](../REFERENCE.md#azdocli-pipelines-folder-list) | Path and order |
| `pipelines variable list` | [variables](../REFERENCE.md#azdocli-pipelines-variable-list) | Definition variables, not YAML; ID/name resolution; no secret values |
| `pipelines variable-group list` | [groups](../REFERENCE.md#azdocli-pipelines-variable-group) | Name alias, substring/wildcard filter, top/order/action |
| `pipelines variable-group show` | [groups](../REFERENCE.md#azdocli-pipelines-variable-group) | ID alias; unknown ID fails; secrets redacted |
| `pipelines service-connection list` | [connections](../REFERENCE.md#azdocli-pipelines-service-connection) | Optional type filter |
| `pipelines service-connection show` | [connections](../REFERENCE.md#azdocli-pipelines-service-connection) | ID |
| `releases definitions` | [releases](../REFERENCE.md#releases-classic) | Name substring |
| `releases list` | [releases](../REFERENCE.md#releases-classic) | Definition and top filters |
| `releases show` | [releases](../REFERENCE.md#releases-classic) | Stages and statuses |
| `releases create` | [releases](../REFERENCE.md#releases-classic) | Pin specific build to primary/selected build artifact; report valid aliases on failure |
| `artifacts feeds list` | [artifacts](../REFERENCE.md#artifacts) | Organization default; explicit project implies project scope |
| `artifacts packages list` | [artifacts](../REFERENCE.md#artifacts) | Required feed; protocol/name filter; feed scope |
| `artifacts packages versions` | [artifacts](../REFERENCE.md#artifacts) | Exact name resolution; protocol disambiguation; feed scope |
| `artifacts universal download` | [artifacts](../REFERENCE.md#artifacts) | Required feed/name/version/path; file filter; native transfer; path containment; Services only |
| `artifacts universal publish` | [artifacts](../REFERENCE.md#artifacts) | Required feed/name/version/path; description; dependency-free transfer required in fallback; Services only |

## Boards and planning

| Operation | Reference contract | Behavior to preserve |
|---|---|---|
| `boards work-item list` | [list](../REFERENCE.md#azdocli-boards-work-item-list) | Mine by default; assignee versus all; state/type; default limit 50 |
| `boards work-item show` | [show](../REFERENCE.md#azdocli-boards-work-item-show) | Numeric ID, browser, fields and acceptance criteria |
| `boards work-item create` | [create](../REFERENCE.md#azdocli-boards-work-item-create) | Type aliases/custom types; all content fields, file conflicts, tags, priority, arbitrary fields, attachments, parent/child tasks |
| `boards work-item update` | [update](../REFERENCE.md#azdocli-boards-work-item-update) | Repeated/comma-separated IDs; preserve unrelated fields/tags; remove tags; replace parent; aggregate failures |
| `boards work-item delete` | [delete](../REFERENCE.md#azdocli-boards-work-item-delete) | Permanent by default; soft-delete means Removed state |
| `boards work-item types` | [types](../REFERENCE.md#azdocli-boards-work-item-types) | Available project types |
| `boards work-item states` | [states](../REFERENCE.md#azdocli-boards-work-item-states) | Type aliases; state categories; unknown type error |
| `boards work-item comment list` | [comments](../REFERENCE.md#azdocli-boards-work-item-comment) | Optional top |
| `boards work-item comment add` | [comments](../REFERENCE.md#azdocli-boards-work-item-comment) | Required message |
| `boards work-item attachment list` | [attachments](../REFERENCE.md#azdocli-boards-work-item-attachment) | Sizes and IDs |
| `boards work-item attachment download` | [attachments](../REFERENCE.md#azdocli-boards-work-item-attachment) | Optional name, default directory, safe basename, never overwrite |
| `boards work-item link list` | [links](../REFERENCE.md#azdocli-boards-work-item-link) | Work-item links only, with target type/state/title |
| `boards work-item link add` | [links](../REFERENCE.md#azdocli-boards-work-item-link) | All seven documented link types; repeated/comma targets; comment; reject self-link |
| `boards work-item link remove` | [links](../REFERENCE.md#azdocli-boards-work-item-link) | Optional type; reject absent link |
| `boards work-item history` | [history](../REFERENCE.md#azdocli-boards-work-item-history) | Newest first; reference/short/display field names, case-insensitive; top; links; omit bookkeeping fields |
| `boards work-item move` | [move](../REFERENCE.md#azdocli-boards-work-item-move) | Exactly one of top/before/after; default team; new position |
| `boards query` | [query](../REFERENCE.md#azdocli-boards-query) | Exactly one WIQL/saved; case-insensitive path or ID; flat only; default limit 50 |
| `boards queries` | [queries](../REFERENCE.md#azdocli-boards-queries) | Tree with path/kind/ID; depth 1 or 2, default 2 |
| `boards backlog list` | [backlog](../REFERENCE.md#azdocli-boards-backlog) | Process product backlog level; ordered; exclude finished; default team; top |
| `boards sprint show` | [sprint](../REFERENCE.md#azdocli-boards-sprint) | Current sprint, group by state, effort/hour totals |
| `boards sprint capacity` | [sprint](../REFERENCE.md#azdocli-boards-sprint) | Local today through finish; team working days minus team/member days off; overallocated/unassigned work; missing dates |
| `boards sprint set-capacity` | [sprint](../REFERENCE.md#azdocli-boards-sprint) | Member identity; per-day or day-off required; activity requires per-day; preserve unspecified capacity; show updated team capacity |
| `boards sprint set-days-off` | [sprint](../REFERENCE.md#azdocli-boards-sprint) | Repeated single dates/ranges replace prior team days off; show updated capacity |

Create/update also require current-iteration resolution using the chosen or
default team, explicit unassignment, process-specific Effort/Story Points/Size
selection with unsupported-type errors, and the three task-hours fields.

## Area and iteration paths

All rows inherit [area](../REFERENCE.md#azdocli-boards-area) or
[iteration](../REFERENCE.md#azdocli-boards-iteration) option contracts, including
project selection, absolute/work-item/relative paths, and ID/path rules.

| Operation | Behavior to preserve |
|---|---|
| `boards area project list` | Optional path; depth default 1 |
| `boards area project show` | Required path |
| `boards area project create` | Required name; optional parent path |
| `boards area project update` | Required path; rename and/or child move; at least one change |
| `boards area project delete` | Required path; optional reclassify ID |
| `boards area team list` | Required team |
| `boards area team add` | Team/path; sub-area inclusion; default; reject existing assignment |
| `boards area team update` | Team/path; inclusion/default; at least one change |
| `boards area team remove` | Team/path; reject default-area removal |
| `boards iteration project list` | Optional path; depth default 1 |
| `boards iteration project show` | Required path |
| `boards iteration project create` | Name/parent; start and finish dates together |
| `boards iteration project update` | Required path; rename, move, date pair; at least one change |
| `boards iteration project delete` | Required path; optional reclassify ID |
| `boards iteration team list` | Required team; current timeframe |
| `boards iteration team add` | Team; ID or path |
| `boards iteration team remove` | Team; ID or path |
| `boards iteration team list-work-items` | Team; ID or path |
| `boards iteration team show-default-iteration` | Team settings |
| `boards iteration team set-default-iteration` | Team; ID, path, or default-iteration macro |
| `boards iteration team show-backlog-iteration` | Team settings |
| `boards iteration team set-backlog-iteration` | Team; ID or path |

## Projects, users, and wiki

| Operation | Reference contract | Behavior to preserve |
|---|---|---|
| `projects list` | [list](../REFERENCE.md#azdocli-projects-list) | Organization projects |
| `projects teams` | [teams](../REFERENCE.md#azdocli-projects-teams) | Project; mine and top |
| `projects members` | [members](../REFERENCE.md#azdocli-projects-members) | Required team name/ID; project; top; administrator indicator |
| `projects processes` | [processes](../REFERENCE.md#azdocli-projects-processes) | Template names/IDs |
| `projects show` | [show](../REFERENCE.md#azdocli-projects-show) | Required name/ID; open |
| `projects create` | [create](../REFERENCE.md#azdocli-projects-create) | Name, description, source control default Git, visibility default private, process name/ID, open |
| `projects delete` | [delete](../REFERENCE.md#azdocli-projects-delete) | GUID; confirmation |
| `user add` | [add](../REFERENCE.md#azdocli-user-add) | Email and license; default cloud host only |
| `user list` | [list](../REFERENCE.md#azdocli-user-list) | Exclude AAD group rule assignments |
| `user show` | [show](../REFERENCE.md#azdocli-user-show) | Exactly one ID/email |
| `user remove` | [remove](../REFERENCE.md#azdocli-user-remove) | Exactly one ID/email |
| `user update` | [update](../REFERENCE.md#azdocli-user-update) | Exactly one ID/email; all documented license values |
| `wiki list` | [list](../REFERENCE.md#azdocli-wiki-list) | Project wikis |
| `wiki show` | [show](../REFERENCE.md#azdocli-wiki-show) | ID/name; auto-resolve only when unique |
| `wiki page list` | [list](../REFERENCE.md#azdocli-wiki-page-list) | Root default; wiki resolution |
| `wiki page show` | [show](../REFERENCE.md#azdocli-wiki-page-show) | Required path; content or browser |
| `wiki page download` | [download](../REFERENCE.md#azdocli-wiki-page-download) | Required path; directory, derived/explicit name, explicit overwrite |
| `wiki page search` | [search](../REFERENCE.md#azdocli-wiki-page-search) | Query, content snippets, limit default 3 |
| `wiki page move` | [move](../REFERENCE.md#azdocli-wiki-page-move) | Required old/new paths; wiki selection |

## Experimental migration

Contracts: [project](../REFERENCE.md#azdocli-migrate-project),
[batch](../REFERENCE.md#azdocli-migrate-batch), and the pinned
[upstream fidelity contract](https://github.com/christianhelle/azdocli/blob/f36a02f5f88da00e35a13e72803ed71a6a552737/docs/migrate.md).
The PowerShell handlers for all listed phases are covered by local fixtures,
not live-service verification. See the [migration guide](powershell/migration.md)
for usage and safety limits.

Project runs require source/target profiles, source and optional target project,
optional target creation, phase inclusion/skipping, dry-run, fail-fast, resume,
state/output paths, bounded concurrency (default 4), and confirmations.
Batch runs require the manifest, default/project option merging, isolated
per-project state/artifacts, dry-run, fail-fast, resume, and confirmations.
The PowerShell implementation currently executes sequentially; `concurrency`
is a maximum bound, not a guarantee of parallel execution.

| Phase | Intended upstream fidelity |
|---|---|
| `project` | Create target only when requested; compatible existing process required |
| `process` | Upstream placeholder export only; no automatic process import |
| `areas` | Recreate tree and path maps |
| `iterations` | Recreate tree and dates/attributes |
| `teams_create` | Create/map teams; no cross-tenant memberships |
| `teams_configure` | Field values, iterations, settings, board columns/rows; warn on unmapped iterations |
| `repos` | Git mirror to empty target only; no Git LFS |
| `wikis` | Mirror project wiki backing repository to empty target only |
| `variable_groups` | Export/recreate non-secret values; blank secrets and warn |
| `service_connections` | Export only; manual recreation |
| `work_items` | Latest revision; supported standard/custom fields, path maps, plain-text identities, bypass rules; last-50-update summary, not history replay |
| `wi_links` | Recreate internal mapped links; warn/skip cross-project/external links |
| `wi_attachments` | Download/re-upload and rewrite inline references |
| `wi_comments` | Repost non-deleted comments in order with original author/date |
| `prs` | Recreate active PR title/draft/description; archive closed PRs and commits; no review/discussion/label/link/completion fidelity |
| `pipelines_yaml` | Recreate against mapped repos; variable groups; warn about service connections |
| `pipelines_classic` | Export/recreate build/release definitions; warn about unmapped pools/queues/connections/tasks/extensions |
| `test_plans` | Export only; manual import |
| `dashboards` | Export team dashboards only; manual import |

Dry-run cannot write to the target. Resume must bind state to the migration
identity, retain maps and outcomes durably, and never mark failed phases done
or blindly duplicate an uncertain creation. Reports must distinguish
recreated, exported, skipped, failed, and manual work.

Upstream excludes permissions/security groups, repository permissions,
branch policies, approvals/checks/environments, service hooks, artifacts/feeds,
shared queries, agent pools/queues, identity/group mapping, secrets, and LFS.
Matching upstream does not mean expanding these into full-fidelity migration.

## Universal Package feasibility gate

**Status: unresolved; no protocol implementation or interoperability claim.**

Confirmed evidence:

- The pinned [application publisher](https://github.com/christianhelle/azdocli/blob/f36a02f5f88da00e35a13e72803ed71a6a552737/src/artifacts/artifact_tool.rs)
  downloads/runs ArtifactTool rather than implementing uploads.
- The pinned [native downloader](https://github.com/christianhelle/azdocli/blob/f36a02f5f88da00e35a13e72803ed71a6a552737/src/artifacts/download.rs)
  handles manifests, dedup nodes/chunks, XPRESS-compressed blobs, signed download
  URLs, empty directories, filtering, and filesystem containment.
- Microsoft's [published Universal REST operations](https://learn.microsoft.com/en-us/rest/api/azure/devops/artifactspackagetypes/universal?view=azure-devops-rest-7.1)
  describe metadata/deletion/restoration, not content uploading.
- However, Microsoft's [Python packaging client](https://github.com/microsoft/azure-devops-python-api/blob/86c9a559fc4ab309df21e674b236a542f9e77f89/azure-devops/azure/devops/v7_1/upack_packaging/upack_packaging_client.py)
  **does expose package registration** (`add_package`, PUT, resource
  `4cdb2ced-0758-4651-8032-010f070dd7e5`, API `7.1-preview.1`).
  Its [push model](https://github.com/microsoft/azure-devops-python-api/blob/86c9a559fc4ab309df21e674b236a542f9e77f89/azure-devops/azure/devops/v7_1/upack_packaging/models.py)
  includes `manifestId`, `superRootId`, `proofNodes`, and `description`.
  Therefore, absence of a publish operation in the Learn catalog is **not**
  proof that pure-PowerShell publishing is impossible.
- The [Azure CLI implementation](https://github.com/Azure/azure-devops-cli-extension/blob/1c71d5a0985da33437c033527631a956f1a58f4c/azure-devops/azext_devops/dev/common/artifacttool.py)
  delegates transfers to ArtifactTool. That is not an allowed fallback here.
- BuildXL's [dedup writer](https://github.com/microsoft/BuildXL/blob/6f42ebd2a2a0f453ad14a3dad82263a43e3e57e1/Public/Src/Cache/ContentStore/Vsts/DedupContentSession.cs)
  supplies useful hashing/session context but delegates the upload wire
  implementation to `Microsoft.VisualStudio.Services.BlobStore.Client`.
  The inspected package version `20.268.36926-buildid30980399` has a
  [license](https://www.nuget.org/packages/Microsoft.VisualStudio.Services.BlobStore.Client/20.268.36926-buildid30980399/License)
  that expressly restricts decompilation/reverse engineering. No assembly was
  decompiled, loaded, or executed. Its accompanying XML documentation did not
  establish the missing upload/proof contract. Do not assume the open-source
  license of a caller applies to this separate SDK.

Still needed before implementing a reliable publisher:

1. A verified dedup content-upload/retention wire contract, including discovery,
   chunk/node serialization, identifiers, compression, and failure semantics.
2. The package super-root and proof-node construction/retention rules, not just
   the registration model's property names.
3. Independent known-good input/output vectors and request fixtures covering
   small/empty/large files, empty directories, and registration.

Do not invent these contracts, replace them with a generic binary PUT, download
ArtifactTool, or weaken parity. Resolve through reliable protocol sources or
explicitly authorized isolated service investigation. Keep service-level
interoperability unverified until the opt-in live checks actually run.

The implementation gate is currently blocked on those missing contracts and
independent fixtures, not a finding that PowerShell cannot implement the
protocol. No service credentials were requested and no live service mutations
were performed during this investigation.
