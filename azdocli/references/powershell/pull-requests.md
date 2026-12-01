# Pull requests - PowerShell backend

Every function accepts `-Project`, falling back to the configured project.
Identities accept email, identity GUID or `@me`. Branch names are automatically
prefixed with `refs/heads/`.

| azdocli `repos pr` operation | PowerShell |
|---|---|
| `list` | `Get-AzDoPullRequest [-Repo R] [-Status S] [-Creator I] [-Reviewer I] [-Source B] [-Target B] [-Top N]` |
| `list --mine` | `Get-AzDoPullRequest -Mine` |
| `show --repo R --id N` | `Get-AzDoPullRequest -Repo R -Id N [-Web]` |
| `create` | `New-AzDoPullRequest -Repo R -Source B [-Target B] [-Title T] [-Description D] [-DescriptionFile F] [-Draft] [-Reviewer I[]] [-WorkItem N[]] [-Label L[]] [-AutoComplete] [-DeleteSourceBranch]` |
| `update` | `Update-AzDoPullRequest -Repo R -Id N [-Title T] [-Description D] [-DescriptionFile F]` |
| `commits` | `Get-AzDoPullRequestCommit -Repo R -Id N` |
| `work-item list` | `Get-AzDoPullRequestWorkItem -Repo R -Id N` |
| `work-item add` | `Add-AzDoPullRequestWorkItem -Repo R -Id N -WorkItem 42,43` |
| `work-item remove` | `Remove-AzDoPullRequestWorkItem -Repo R -Id N -WorkItem 42` |
| `complete` | `Complete-AzDoPullRequest -Repo R -Id N [-MergeStrategy S] [-DeleteSourceBranch] [-MergeCommitMessage M] [-AutoComplete] [-BypassPolicy] [-BypassReason T] -Yes` |
| `abandon` | `Close-AzDoPullRequest -Repo R -Id N -Yes` |
| `reactivate` | `Open-AzDoPullRequest -Repo R -Id N` |
| `reviewers list` | `Get-AzDoPullRequestReviewer -Repo R -Id N` |
| `reviewers add` | `Add-AzDoPullRequestReviewer -Repo R -Id N -Reviewer I[] [-Required]` |
| `reviewers remove` | `Remove-AzDoPullRequestReviewer -Repo R -Id N -Reviewer I` |
| `reviewers vote` | `Set-AzDoPullRequestVote -Repo R -Id N -Vote V` |
| `threads` | `Get-AzDoPullRequestThread -Repo R -Id N [-All]` |
| `comment add` | `Add-AzDoPullRequestComment -Repo R -Id N -Message M [-File P -Line L]` |
| `comment reply` | `Add-AzDoPullRequestReply -Repo R -Id N -Thread T -Message M` |
| `comment resolve` | `Set-AzDoPullRequestThreadStatus -Repo R -Id N -Thread T [-Status S]` |

```powershell
Get-AzDoPullRequest -Mine -Status completed
New-AzDoPullRequest -Repo api -Source feature/x -Title 'Add search' -Draft -Reviewer '@me'
Update-AzDoPullRequest -Repo api -Id 123 -DescriptionFile ./description.md
Add-AzDoPullRequestComment -Repo api -Id 123 -Message 'Check this' -File /src/main.rs -Line 42
Set-AzDoPullRequestVote -Repo api -Id 123 -Vote approve
Complete-AzDoPullRequest -Repo api -Id 123 -MergeStrategy squash -DeleteSourceBranch -Yes
```

List defaults to active status; other statuses default to top 50. `-Mine` cannot
combine with creator/reviewer filters. Its `Created` and `Assigned` sections
apply top separately, omitting self-created PRs from the assigned section.
Assigned rows include `MyVote`. Empty lists emit a warning.

Show adds `WorkItemIds` and `OpenCommentThreads`. Description files override
inline descriptions; update requires at least one requested field. Creation
defaults to title `Pull Request` and target `main`.

Completion strategies: `no-fast-forward`, `squash`, `rebase`, `rebase-merge`.
Only explicitly requested options are sent. Completion checks current status,
draft state, conflicts, policy rejection, merge failures and the evaluated
source commit. A bypass reason requires `-BypassPolicy`. Complete/auto-complete
and abandon require `-Yes` after conversational confirmation. If PR creation
succeeds but enabling auto-complete fails, inspect the created PR; never retry
creation automatically.

Votes: `approve`, `approve-with-suggestions`, `reset`, `wait-for-author`, `reject`.
Thread statuses: `fixed` (default), `wont-fix`, `closed`, `by-design`, `active`,
`pending`. System/deleted threads are hidden unless `-All`. Inline comments
require both `-File` and a positive `-Line`.

Work-item IDs may be comma-separated. Already-linked items warn and are skipped.
Unavailable linked item details warn rather than disappearing silently.
Removing a missing link reports an error after other requested links have been
removed. Link removal checks the revision when supplied by the service.

Offline evidence: `tests/PullRequests.Tests.ps1`. Live service verification has
not been run.
