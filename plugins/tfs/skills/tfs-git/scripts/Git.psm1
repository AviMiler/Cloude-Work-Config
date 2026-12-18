# Git.psm1: Git repositories, pull requests and commits of the TFS (Azure DevOps Server 2020) for Windows PowerShell 5.1. Read only. Uses Invoke-Tfs and the helpers from the tfs-core skill.

$script:TfsModule = Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tfs-core') 'scripts') 'Tfs.psm1'
if (-not (Get-Command Invoke-Tfs -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $script:TfsModule)) { throw 'Git.psm1 needs the tfs-core skill next to it (skills\tfs-core\scripts\Tfs.psm1)' }
    Import-Module $script:TfsModule -Global
}

#region Git

<#
.SYNOPSIS
Finds Git repositories by wildcard name (client-side filter, sorted, first N): Name, Id, DefaultBranch.
.EXAMPLE
Find-TfsRepo -Name '*billing*' -Top 10
#>
function Find-TfsRepo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Position = 0)][string]$Name = '*',
        [int]$Top = 0
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $n = Get-TfsTop -Top $Top
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/git/repositories')
    $found = foreach ($r in $resp.value) { if ($r.'name' -like $Name) { $r } }
    foreach ($r in ($found | Sort-Object -Property name | Select-Object -First $n)) {
        [pscustomobject][ordered]@{
            Name          = $r.'name'
            Id            = $r.'id'
            DefaultBranch = Format-TfsRef -Ref $r.defaultBranch
        }
    }
}

<#
.SYNOPSIS
Lists pull requests (project-wide, or one repository): Id, Title, Repo, Source, Target, Status, IsDraft, Created, MergeStatus.
.PARAMETER Active
Switch kept for the form 'Get-TfsPR -Active'; same as -Status active, and an error together with another -Status.
.EXAMPLE
Get-TfsPR -Repo svc -Status completed -Top 5
#>
function Get-TfsPR {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Repo,
        [ValidateSet('active', 'completed', 'abandoned', 'all')][string]$Status = 'active',
        [switch]$Active,
        [string]$TargetBranch,
        [int]$Top = 0
    )

    if ($Active -and $PSBoundParameters.ContainsKey('Status') -and $Status -ne 'active') {
        throw "-Active cannot be combined with -Status $Status; use -Status alone"
    }
    Assert-TfsConfig
    $ctx = Get-TfsContext
    Assert-TfsSafeSegment -Value $Repo -Name '-Repo'
    Assert-TfsSafeSegment -Value $TargetBranch -Name '-TargetBranch'
    $n = Get-TfsTop -Top $Top
    $query = 'searchCriteria.status=' + $Status
    if ($TargetBranch) { $query += '&searchCriteria.targetRefName=refs/heads/' + [uri]::EscapeDataString($TargetBranch) }
    $query += '&$top=' + $n
    if ($Repo) { $path = $ctx.Proj + '/_apis/git/repositories/' + [uri]::EscapeDataString($Repo) + '/pullrequests?' + $query }
    else { $path = $ctx.Proj + '/_apis/git/pullrequests?' + $query }
    $resp = Invoke-Tfs -Path $path
    foreach ($pr in $resp.value) {
        $draft = $false
        if ($pr.PSObject.'Properties'['isDraft']) { $draft = [bool]$pr.isDraft }
        [pscustomobject][ordered]@{
            Id          = [int]$pr.pullRequestId
            Title       = $pr.title
            Repo        = $pr.repository.'name'
            Source      = Format-TfsRef -Ref $pr.sourceRefName
            Target      = Format-TfsRef -Ref $pr.targetRefName
            Status      = $pr.status
            IsDraft     = $draft
            Created     = Format-TfsDate -Value $pr.creationDate
            MergeStatus = $pr.mergeStatus
        }
    }
}

<#
.SYNOPSIS
Lists recent commits of a repository (default branch unless -Branch): Sha (8 chars), Comment (first line), Date. With -Author also Author (display name only, no email); use it only when the task needs the author.
.EXAMPLE
Get-TfsCommits -Repo svc -Branch feature/x -Top 5
.EXAMPLE
Get-TfsCommits -Repo svc -Top 5 -Author
#>
function Get-TfsCommits {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$Branch,
        [int]$Top = 0,
        [switch]$Author
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    Assert-TfsSafeSegment -Value $Repo -Name '-Repo'
    Assert-TfsSafeSegment -Value $Branch -Name '-Branch'
    $n = Get-TfsTop -Top $Top
    $query = ''
    if ($Branch) { $query = 'searchCriteria.itemVersion.version=' + [uri]::EscapeDataString($Branch) + '&' }
    $query += 'searchCriteria.$top=' + $n
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/git/repositories/' + [uri]::EscapeDataString($Repo) + '/commits?' + $query)
    foreach ($c in $resp.value) {
        $sha = [string]$c.commitId
        if ($sha.Length -gt 8) { $sha = $sha.Substring(0, 8) }
        $line = ([string]$c.comment -split '\r?\n')[0].Trim()
        if ($line.Length -gt 200) { $line = $line.Substring(0, 200) }
        $row = [ordered]@{
            Sha     = $sha
            Comment = $line
            Date    = Format-TfsDate -Value $c.'committer'.'date'
        }
        if ($Author) { $row['Author'] = [string]$c.'author'.'name' }
        [pscustomobject]$row
    }
}

<#
.SYNOPSIS
Lists the files a commit changed: ChangeType and Path, only real files (folder entries are skipped). -Sha may be the 8-character Sha from Get-TfsCommits (7 to 40 characters): a short one is resolved against the last 500 commits of -Branch (default branch if omitted); the API itself needs 40 characters. A merge commit usually has none: compare the branch commits with the diffs API instead (see section 2 of the git-and-prs reference).
.EXAMPLE
Get-TfsCommitChanges -Repo svc -Sha 0123abcd -Top 50
#>
function Get-TfsCommitChanges {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Sha,
        [string]$Branch,
        [int]$Top = 0
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    Assert-TfsSafeSegment -Value $Repo -Name '-Repo'
    Assert-TfsSafeSegment -Value $Branch -Name '-Branch'
    if ($Sha -notmatch '^[0-9a-fA-F]{7,40}$') { throw '-Sha must be 7 to 40 hex characters' }
    $n = Get-TfsTop -Top $Top
    if ($Sha.Length -lt 40) {
        $q = ''
        if ($Branch) { $q = 'searchCriteria.itemVersion.version=' + [uri]::EscapeDataString($Branch) + '&' }
        $q += 'searchCriteria.$top=500'
        $list = Invoke-Tfs -Path ($ctx.Proj + '/_apis/git/repositories/' + [uri]::EscapeDataString($Repo) + '/commits?' + $q)
        $hit = @($list.value | Where-Object { ([string]$_.commitId).StartsWith($Sha, [System.StringComparison]::OrdinalIgnoreCase) })
        if ($hit.Count -ne 1) { throw "-Sha $Sha matched $($hit.Count) of the last 500 commits; pass the full 40-character sha or -Branch" }
        $Sha = [string]$hit[0].commitId
    }
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/git/repositories/' + [uri]::EscapeDataString($Repo) + '/commits/' + [uri]::EscapeDataString($Sha) + '/changes?$top=' + $n)
    $rows = foreach ($ch in @($resp.'changes')) {
        $item = $ch.'item'
        if ($null -eq $item) { continue }
        if ($item.'isFolder' -eq $true -or [string]$item.'gitObjectType' -eq 'tree') { continue }
        [pscustomobject][ordered]@{
            ChangeType = [string]$ch.'changeType'
            Path       = [string]$item.'path'
        }
    }
    @($rows) | Select-Object -First $n
}

#endregion Git

Export-ModuleMember -Function Find-TfsRepo, Get-TfsPR, Get-TfsCommits, Get-TfsCommitChanges
