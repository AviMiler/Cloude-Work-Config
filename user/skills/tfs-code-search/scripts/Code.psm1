# Code.psm1: local snapshot of a TFS (Azure DevOps Server 2020) Git repository, for searching its code with the agent's own tools (Grep, Glob, Read). Windows PowerShell 5.1. Uses Invoke-Tfs from the tfs-access skill.
# A snapshot is one branch (optionally one folder) at one commit, downloaded as a zip over REST and extracted under
# CodeCacheRoot from the shared TFS config ~\.claude\tfs-config.psd1 (empty = %LOCALAPPDATA%\ClaudeCodeSearch; $env:CLAUDE_CODE_CACHE overrides it, for tests): <repo>\<branch key>\ meta.txt and src\ (the code).
# TFS is only read. Nothing is written outside the cache folder.

$script:TfsModule = Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tfs-access') 'scripts') 'Tfs.psm1'
if (-not (Get-Command Invoke-Tfs -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $script:TfsModule)) { throw 'Code.psm1 needs the tfs-access skill next to it (skills\tfs-access\scripts\Tfs.psm1)' }
    Import-Module $script:TfsModule -Global
}

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:MetaVersion = '#code-snapshot v1'
$script:ZipTimeoutSec = 900
# Windows PowerShell 5.1 (.NET Framework) cannot create paths of 260 characters or more without long-path support.
$script:MaxPathChars = 259

#region Helpers

function Get-CodeProj {
    [CmdletBinding()]
    [OutputType([string])]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Tfs.psm1 publishes the project name as $global:Proj on purpose (see the DECISIONS file); this is the one place Code.psm1 reads it.')]
    param()

    if (-not $global:Proj) { throw 'The TFS project is not set: check ~\.claude\tfs-config.psd1 (run Test-TfsSetup).' }
    return [string]$global:Proj
}

function Get-CodeCacheRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:CLAUDE_CODE_CACHE) { return $env:CLAUDE_CODE_CACHE }
    # CodeCacheRoot in the shared TFS config; empty means the per-user default below.
    $configured = [string](Get-TfsSetting -Name CodeCacheRoot)
    if ($configured.Trim()) { return $configured }
    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = [IO.Path]::GetTempPath() }
    return (Join-Path $base 'ClaudeCodeSearch')
}

function ConvertTo-CodeKey {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)

    # A folder name from a repo, branch or path: keep letters, digits, '.', '-', '_'; everything else becomes '_'.
    $key = ($Text.Trim('/') -replace '[^A-Za-z0-9._-]', '_') -replace '_{2,}', '_'
    $key = $key.Trim('_', '.')
    if (-not $key) { $key = 'root' }
    if ($key.Length -gt 60) { $key = $key.Substring(0, 50) + '_' + ('{0:x8}' -f $Text.GetHashCode()) }
    return $key
}

function Get-CodeSnapshotDir {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Branch, [string]$Path = '/')

    $key = ConvertTo-CodeKey -Text $Branch
    if ($Path -and $Path.Trim('/')) { $key = $key + '@' + (ConvertTo-CodeKey -Text $Path) }
    return (Join-Path (Join-Path (Get-CodeCacheRoot) (ConvertTo-CodeKey -Text $Repo)) $key)
}

function Read-CodeMeta {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Dir)

    $file = Join-Path $Dir 'meta.txt'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    $lines = [IO.File]::ReadAllLines($file, $script:Utf8)
    if ($lines.Count -eq 0 -or $lines[0] -ne $script:MetaVersion) { return $null }
    $meta = @{}
    foreach ($line in $lines) {
        $i = $line.IndexOf('=')
        if ($i -gt 0) { $meta[$line.Substring(0, $i)] = $line.Substring($i + 1) }
    }
    return $meta
}

function Write-CodeMeta {
    [CmdletBinding()]
    [OutputType([void])]
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][hashtable]$Meta)

    $lines = @($script:MetaVersion)
    foreach ($k in ($Meta.Keys | Sort-Object)) { $lines += ($k + '=' + $Meta[$k]) }
    [IO.File]::WriteAllLines((Join-Path $Dir 'meta.txt'), [string[]]$lines, $script:Utf8)
}

function Lock-CodeSnapshot {
    [CmdletBinding()]
    [OutputType([IO.FileStream])]
    param([Parameter(Mandatory)][string]$Dir)

    # One download at a time per snapshot (parallel agents may ask for the same repo). The OS drops the lock if the process dies.
    try { return [IO.File]::Open((Join-Path $Dir 'sync.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch [System.IO.IOException] { return $null }
}

function Resolve-CodeRepo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Repo)

    $all = @((Invoke-Tfs -Path ((Get-CodeProj) + '/_apis/git/repositories')).value)
    $hit = @($all | Where-Object { $_.'name' -eq $Repo -or $_.'id' -eq $Repo })
    if ($hit.Count -eq 0) {
        # Not exact: a unique partial match is taken; several are listed so the agent can ask the user.
        $hit = @($all | Where-Object { $_.'name' -like "*$Repo*" } | Sort-Object -Property name)
        if ($hit.Count -ne 1) {
            $words = @($Repo -split '[^A-Za-z0-9]+' | Where-Object { $_.Length -ge 3 })
            $close = @($all | Where-Object { $n = $_.'name'; @($words | Where-Object { $n -like "*$_*" }).Count -gt 0 } | Sort-Object -Property name)
            if ($hit.Count -gt 1) { $close = $hit }
            $names = ($close | Select-Object -First 15 | ForEach-Object { $_.'name' }) -join ', '
            if (-not $names) { $names = '(none; use Find-TfsRepo -Name ''*part*'')' }
            throw "Repo '$Repo' not found as one exact name. Candidates: $names"
        }
    }
    $r = $hit[0]
    if ($r.PSObject.'Properties'['isDisabled'] -and $r.isDisabled) { throw "Repo '$($r.'name')' is disabled on the server." }
    if (-not $r.defaultBranch) { throw "Repo '$($r.'name')' is empty (no branches)." }
    return [pscustomobject]@{ Name = $r.'name'; Id = $r.'id'; DefaultBranch = ($r.defaultBranch -replace '^refs/heads/', '') }
}

function Get-CodeBranchCommit {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$RepoId, [Parameter(Mandatory)][string]$Branch)

    $refs = @((Invoke-Tfs -Path ((Get-CodeProj) + "/_apis/git/repositories/$RepoId/refs?filter=" + [uri]::EscapeDataString('heads/' + $Branch))).value)
    $ref = @($refs | Where-Object { $_.'name' -eq ('refs/heads/' + $Branch) })
    if ($ref.Count -eq 0) {
        $near = ($refs | Select-Object -First 10 | ForEach-Object { $_.'name' -replace '^refs/heads/', '' }) -join ', '
        if (-not $near) { $near = '(none)' }
        throw "Branch '$Branch' not found. Branches starting with it: $near"
    }
    return [string]$ref[0].objectId
}

function Expand-CodeZip {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Target)

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($Target).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $files = 0
    $skipped = New-Object System.Collections.Generic.List[string]
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        foreach ($entry in $archive.Entries) {
            if (-not $entry.'Name') { continue }
            $dest = [IO.Path]::GetFullPath((Join-Path $root ($entry.FullName -replace '/', [IO.Path]::DirectorySeparatorChar)))
            # Never write outside the target (a crafted entry such as ..\x).
            if (-not $dest.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $skipped.Add($entry.FullName); continue }
            if ($dest.Length -gt $script:MaxPathChars) { $skipped.Add($entry.FullName); continue }
            $null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($dest)) -Force
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
            $files++
        }
    }
    finally { $archive.Dispose() }
    return [pscustomobject]@{ Files = $files; Skipped = $skipped }
}

function Get-CodeFolderSize {
    [CmdletBinding()]
    [OutputType([double])]
    param([Parameter(Mandatory)][string]$Dir)

    $sum = (Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if (-not $sum) { $sum = 0 }
    return [math]::Round($sum / 1MB, 1)
}

function Get-CodeZipPrefix {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$Path)

    # The repo path that the snapshot root stands for. A folder zip may hold the files directly, under the folder's own
    # name, or under its full path; links (Get-CodeLink) need to know which.
    $segs = @($Path.Trim('/') -split '/' | Where-Object { $_ })
    if ($segs.Count -eq 0) { return '' }
    $top = @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue)
    if ($top.Count -eq 1 -and $top[0].PSIsContainer) {
        if ($top[0].Name -eq $segs[0] -and (Test-Path -LiteralPath (Join-Path $Dir ($segs -join [IO.Path]::DirectorySeparatorChar)) -PathType Container)) { return '' }
        if ($top[0].Name -eq $segs[-1]) { return ('/' + (($segs | Select-Object -First ($segs.Count - 1)) -join '/')).TrimEnd('/') }
    }
    return $Path.TrimEnd('/')
}

#endregion Helpers

<#
.SYNOPSIS
Makes sure a local snapshot of a repository branch (or one folder of it) is current, and returns where it is.
.DESCRIPTION
Resolves the repo (exact name, id, or a unique part of the name; otherwise throws with candidates), reads the branch head
commit, and downloads the code as a zip only when the stored snapshot is older than that commit (or with -Force).
Output: Repo, Branch, Path, Commit (8 chars), Status (UpToDate or Downloaded), Files, SizeMB, Skipped, LocalPath.
Search the LocalPath with Grep, Glob and Read. Skipped lists files not extracted (path too long for Windows, or unsafe).
.EXAMPLE
Sync-CodeRepo -Repo Billing
.EXAMPLE
Sync-CodeRepo -Repo Billing -Branch develop -Path /src/Billing.Api
#>
function Sync-CodeRepo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Repo,
        [string]$Branch,
        [string]$Path = '/',
        [switch]$Force
    )

    if ($Path -match '(^|[/\\])\.\.?([/\\]|$)') { throw "-Path must not contain '.' or '..' segments" }
    $Path = '/' + ($Path -replace '\\', '/').Trim('/')
    $r = Resolve-CodeRepo -Repo $Repo
    if (-not $Branch) { $Branch = $r.DefaultBranch }
    $Branch = $Branch -replace '^refs/heads/', ''
    $commit = Get-CodeBranchCommit -RepoId $r.'Id' -Branch $Branch

    $dir = Get-CodeSnapshotDir -Repo $r.'Name' -Branch $Branch -Path $Path
    $src = Join-Path $dir 'src'
    $null = New-Item -ItemType Directory -Path $dir -Force
    $lock = Lock-CodeSnapshot -Dir $dir
    if (-not $lock) { throw "Another download of this snapshot is running ($($r.'Name') $Branch $Path). Try again in a minute." }
    try {
        $meta = Read-CodeMeta -Dir $dir
        $status = 'UpToDate'
        $skipped = @()
        if ($Force -or -not $meta -or $meta.Commit -ne $commit -or -not (Test-Path -LiteralPath $src)) {
            $zip = Join-Path $dir 'download.zip.tmp'
            $new = Join-Path $dir 'src_new'
            foreach ($old in @($zip, $new)) { if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force } }
            $q = 'path=' + [uri]::EscapeDataString($Path) + '&versionDescriptor.versionType=commit&versionDescriptor.version=' + $commit + '&recursionLevel=Full&download=true&$format=zip'
            try {
                $null = Invoke-Tfs -Path ((Get-CodeProj) + "/_apis/git/repositories/$($r.'Id')/items?" + $q) -OutFile $zip -TimeoutSec $script:ZipTimeoutSec
                $x = Expand-CodeZip -Zip $zip -Target $new
            }
            catch {
                if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Recurse -Force -ErrorAction SilentlyContinue }
                throw
            }
            finally {
                if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
            }
            if (Test-Path -LiteralPath $src) { Remove-Item -LiteralPath $src -Recurse -Force }
            Rename-Item -LiteralPath $new -NewName 'src'
            $skipped = @($x.Skipped)
            $meta = @{
                Repo = $r.'Name'; RepoId = $r.'Id'; Branch = $Branch; Path = $Path; Commit = $commit; RepoPrefix = (Get-CodeZipPrefix -Dir $src -Path $Path)
                Files = [string]$x.Files; Skipped = [string]$skipped.Count; SyncedUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
            }
            Write-CodeMeta -Dir $dir -Meta $meta
            $status = 'Downloaded'
        }
    }
    finally { $lock.Dispose() }

    [pscustomobject][ordered]@{
        Repo      = $r.'Name'
        Branch    = $Branch
        Path      = $Path
        Commit    = $commit.Substring(0, [math]::Min(8, $commit.Length))
        Status    = $status
        Files     = [int]$meta.Files
        SizeMB    = Get-CodeFolderSize -Dir $src
        Skipped   = @($skipped | Select-Object -First 10)
        LocalPath = $src
    }
}

<#
.SYNOPSIS
Lists the local snapshots: Repo, Branch, Path, Commit, Files, SyncedUtc, AgeHours, LocalPath.
#>
function Get-CodeCache {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Repo = '*')

    $root = Get-CodeCacheRoot
    if (-not (Test-Path -LiteralPath $root)) { return }
    foreach ($m in (Get-ChildItem -LiteralPath $root -Filter 'meta.txt' -Recurse -Depth 2 -File -ErrorAction SilentlyContinue)) {
        $meta = Read-CodeMeta -Dir $m.DirectoryName
        if (-not $meta -or $meta.Repo -notlike $Repo) { continue }
        $age = $null
        $t = [DateTime]::MinValue
        if ([DateTime]::TryParse($meta.SyncedUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$t)) {
            $age = [math]::Round(([DateTime]::UtcNow - $t).TotalHours, 1)
        }
        [pscustomobject][ordered]@{
            Repo      = $meta.Repo
            Branch    = $meta.Branch
            Path      = $meta.Path
            Commit    = ([string]$meta.Commit).Substring(0, [math]::Min(8, ([string]$meta.Commit).Length))
            Files     = [int]$meta.Files
            SyncedUtc = $meta.SyncedUtc
            AgeHours  = $age
            RepoPrefix = [string]$meta.RepoPrefix
            LocalPath = Join-Path $m.DirectoryName 'src'
        }
    }
}

<#
.SYNOPSIS
Deletes local snapshots of one repo (all branches, or one with -Branch). Only folders inside the cache root are touched.
#>
function Remove-CodeCache {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Repo, [string]$Branch)

    $root = [IO.Path]::GetFullPath((Get-CodeCacheRoot)).TrimEnd('\', '/')
    foreach ($s in @(Get-CodeCache | Where-Object { $_.Repo -eq $Repo -and (-not $Branch -or $_.Branch -eq $Branch) })) {
        $dir = [IO.Path]::GetFullPath((Split-Path -Path $s.LocalPath -Parent))
        if (-not $dir.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($PSCmdlet.ShouldProcess("$($s.Repo) $($s.Branch) $($s.Path)", 'Remove snapshot')) {
            Remove-Item -LiteralPath $dir -Recurse -Force
            [pscustomobject]@{ Repo = $s.Repo; Branch = $s.Branch; Path = $s.Path; Removed = $true }
        }
    }
}

<#
.SYNOPSIS
Builds the TFS web link to a file (and line) of a snapshot, for the sources of an answer.
.PARAMETER File
Path of the file inside the snapshot: relative to LocalPath, or the full local path Grep returned.
#>
function Get-CodeLink {
    [CmdletBinding()]
    [OutputType([string])]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Tfs.psm1 publishes the collection URL as $global:Base on purpose (see the DECISIONS file).')]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$File,
        [int]$Line = 0,
        [string]$Branch
    )

    if (-not $global:Base) { throw 'The TFS collection URL is not set: check ~\.claude\tfs-config.psd1.' }
    $snap = @(Get-CodeCache | Where-Object { $_.Repo -eq $Repo -and (-not $Branch -or $_.Branch -eq $Branch) })
    if ($snap.Count -eq 0) { throw "No local snapshot of '$Repo'. Run Sync-CodeRepo first." }
    $s = $snap[0]
    $rel = $File -replace '\\', '/'
    foreach ($cand in $snap) {
        $lp = ($cand.LocalPath -replace '\\', '/').TrimEnd('/') + '/'
        if ($rel.StartsWith($lp, [StringComparison]::OrdinalIgnoreCase)) { $s = $cand; $rel = $rel.Substring($lp.Length); break }
    }
    $rel = $rel.TrimStart('/')
    # RepoPrefix (from Sync-CodeRepo) is the repo path the snapshot root stands for.
    $full = [string]$s.RepoPrefix + '/' + $rel
    $url = $global:Base + '/' + [uri]::EscapeDataString((Get-CodeProj)) + '/_git/' + [uri]::EscapeDataString($s.Repo) +
        '?path=' + [uri]::EscapeDataString($full) + '&version=' + [uri]::EscapeDataString('GB' + $s.Branch)
    if ($Line -gt 0) { $url += "&line=$Line&lineEnd=$Line&lineStartColumn=1&lineEndColumn=1&lineStyle=plain" }
    return $url
}

Export-ModuleMember -Function Sync-CodeRepo, Get-CodeCache, Remove-CodeCache, Get-CodeLink
