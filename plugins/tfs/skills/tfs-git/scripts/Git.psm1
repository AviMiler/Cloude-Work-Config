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
Lists recent commits of a repository (default branch unless -Branch): Sha (8 chars), Comment (first line), Date.
.EXAMPLE
Get-TfsCommits -Repo svc -Branch feature/x -Top 5
#>
function Get-TfsCommits {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$Branch,
        [int]$Top = 0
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
        [pscustomobject][ordered]@{
            Sha     = $sha
            Comment = $line
            Date    = Format-TfsDate -Value $c.committer.'date'
        }
    }
}

#endregion Git

Export-ModuleMember -Function Find-TfsRepo, Get-TfsPR, Get-TfsCommits
