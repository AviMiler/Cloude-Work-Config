# Wiki.psm1: local, Hebrew-aware search index over the TFS (Azure DevOps Server 2020) wiki for Windows PowerShell 5.1. Uses Invoke-Tfs from the tfs-access skill.
# The index lives outside the repo, per wiki, in WikiIndexRoot from the shared TFS config ~\.claude\tfs-config.psd1 (default M:\ClaudeWikiIndex, the team's shared drive; $env:CLAUDE_WIKI_INDEX overrides it, for tests), under <wikiId>\ : meta.txt, pages.tsv, catalog.tsv, content\<objectId>.md, downloads\ (attachments, deleted after use).
# The index is the map for search; pages and attachments are read live from the server.

$script:TfsModule = Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tfs-access') 'scripts') 'Tfs.psm1'
if (-not (Get-Command Invoke-Tfs -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $script:TfsModule)) { throw 'Wiki.psm1 needs the tfs-access skill next to it (skills\tfs-access\scripts\Tfs.psm1)' }
    Import-Module $script:TfsModule -Global
}

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:IndexVersion = '#wiki-index v1'
$script:MaxAgeDays = 7
# Document-side Hebrew prefixes (vav, bet, kaf, lamed, mem, shin, he), up to 3 stacked: ve-she-ba...
$script:HePrefix = '[\u05D5\u05D1\u05DB\u05DC\u05DE\u05E9\u05D4]{0,3}'
# Hebrew suffixes after final-letter folding (yod-mem, vav-tav, he, tav, yod, vav, ...), longest first.
$script:HeSuffix = '(?:\u05D9\u05D5\u05EA|\u05D9\u05D9\u05DE|\u05D9\u05DE|\u05D5\u05EA|\u05D9\u05D4|\u05D9\u05D5|\u05E0\u05D5|\u05DB\u05DE|\u05D4\u05DE|\u05D4\u05E0|\u05D4|\u05EA|\u05D9|\u05D5)?'
# Query-side suffixes stripped to get a stem (only when at least 3 letters remain).
$script:HeStemSuffixes = @(
    ([string][char]0x05D9 + [char]0x05D5 + [char]0x05EA),
    ([string][char]0x05D9 + [char]0x05D9 + [char]0x05DE),
    ([string][char]0x05D5 + [char]0x05EA),
    ([string][char]0x05D9 + [char]0x05DE),
    ([string][char]0x05D4),
    ([string][char]0x05EA)
)
# Stop words (normalized): shel, et, al, im, el, o, gam, ki, lo, yesh, ein, ze, zo, ma, eich, eifo, lama, mi, kol, hu, hi, im(if), and English ones.
$script:StopWords = @(
    '\u05E9\u05DC', '\u05D0\u05EA', '\u05E2\u05DC', '\u05E2\u05DE', '\u05D0\u05DC', '\u05D0\u05D5', '\u05D2\u05DE', '\u05DB\u05D9',
    '\u05DC\u05D0', '\u05D9\u05E9', '\u05D0\u05D9\u05E0', '\u05D6\u05D4', '\u05D6\u05D5', '\u05DE\u05D4', '\u05D0\u05D9\u05DB',
    '\u05D0\u05D9\u05E4\u05D4', '\u05DC\u05DE\u05D4', '\u05DE\u05D9', '\u05DB\u05DC', '\u05D4\u05D5\u05D0', '\u05D4\u05D9\u05D0',
    '\u05D0\u05DE', 'the', 'a', 'an', 'of', 'to', 'in', 'for', 'and', 'or', 'is', 'how', 'what', 'on'
) | ForEach-Object { [regex]::Unescape($_) }

#region Text helpers

function ConvertTo-WikiNorm {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $t = $Text.ToLowerInvariant()
    # Maqaf (Hebrew hyphen) separates words; then drop niqqud/cantillation, bidi marks, geresh/gershayim and ASCII quotes.
    $t = $t.Replace([string][char]0x05BE, ' ')
    $t = [regex]::Replace($t, '[\u0591-\u05C7\u200E\u200F\u202A-\u202E\u2066-\u2069\u05F3\u05F4''"`\u2018\u2019\u201C\u201D]', '')
    # Final letters -> regular letters, so one pattern matches every form.
    $t = $t.Replace([char]0x05DA, [char]0x05DB).Replace([char]0x05DD, [char]0x05DE).Replace([char]0x05DF, [char]0x05E0).Replace([char]0x05E3, [char]0x05E4).Replace([char]0x05E5, [char]0x05E6)
    $t = [regex]::Replace($t, '[^\p{L}\p{N}]+', ' ')
    return $t.Trim()
}

function ConvertTo-WikiPlain {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Markdown)

    if ([string]::IsNullOrEmpty($Markdown)) { return '' }
    $t = $Markdown
    $t = [regex]::Replace($t, '!\[[^\]]*\]\([^)]*\)', ' ')
    $t = [regex]::Replace($t, '\[([^\]]*)\]\([^)]*\)', '$1')
    $t = [regex]::Replace($t, '\[\[_TOC_\]\]|\[\[_TOSP_\]\]', ' ')
    $t = [regex]::Replace($t, '<[^>]+>', ' ')
    return [Net.WebUtility]::HtmlDecode($t)
}

function Get-WikiHeading {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][AllowEmptyString()][string]$Markdown)

    $list = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrEmpty($Markdown)) { return $list.ToArray() }
    $lines = $Markdown -split "`r?`n"
    $inFence = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s{0,3}(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        $m = [regex]::Match($lines[$i], '^\s{0,3}(#{1,6})\s+(.+?)\s*#*\s*$')
        if ($m.Success) {
            $list.Add([pscustomobject]@{ Line = $i; Level = $m.Groups[1].Value.Length; Text = (ConvertTo-WikiPlain $m.Groups[2].Value).Trim() })
        }
    }
    return $list.ToArray()
}

function ConvertTo-WikiPagePath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$GitPath, [string]$Scope = '/')

    # Wiki git files: '/Folder-Name/Sub%2DPage.md' is page '/Folder Name/Sub-Page' ('-' means space, %XX is an escaped character).
    $p = $GitPath
    $root = ''
    if ($Scope) { $root = $Scope.TrimEnd('/') }
    if ($root -and $p.StartsWith($root + '/', [StringComparison]::OrdinalIgnoreCase)) { $p = $p.Substring($root.Length) }
    if ($p.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase)) { $p = $p.Substring(0, $p.Length - 3) }
    $segments = foreach ($s in $p.Trim('/').Split('/')) { [uri]::UnescapeDataString($s.Replace('-', ' ')) }
    return '/' + (@($segments) -join '/')
}

function Get-WikiTermPattern {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Term)

    if ($Term -match '[\u05D0-\u05EA]') {
        $stem = $Term
        if ($stem.Length -ge 4) {
            foreach ($suf in $script:HeStemSuffixes) {
                if ($stem.EndsWith($suf) -and ($stem.Length - $suf.Length) -ge 3) { $stem = $stem.Substring(0, $stem.Length - $suf.Length); break }
            }
        }
        return '(?<![\p{L}\p{N}])' + $script:HePrefix + [regex]::Escape($stem) + $script:HeSuffix + '(?![\p{L}\p{N}])'
    }
    # Latin words and numbers: match at a word start, any ending (deploy -> deployment).
    return '(?<![\p{L}\p{N}])' + [regex]::Escape($Term)
}

function Get-WikiQueryTerm {
    [CmdletBinding()]
    [OutputType([string[]], [object[]])]
    param([AllowEmptyString()][string]$Query)

    $terms = @((ConvertTo-WikiNorm $Query) -split ' ' | Where-Object { $_.Length -ge 2 -and $script:StopWords -notcontains $_ } | Select-Object -Unique)
    return $terms
}

function ConvertTo-WikiCell {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { return '' }
    return [regex]::Replace($Text, '[\t\r\n]+', ' ')
}

#endregion Text helpers

#region Storage

function Get-WikiIndexRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # WikiIndexRoot in the shared TFS config (default M:\ClaudeWikiIndex, the team's shared drive). CLAUDE_WIKI_INDEX overrides it (tests).
    if ($env:CLAUDE_WIKI_INDEX) { $root = $env:CLAUDE_WIKI_INDEX }
    else { $root = [string](Get-TfsSetting -Name WikiIndexRoot) }
    # A shared folder (network drive) may be unreachable: say so instead of failing later on a missing path.
    $parent = Split-Path -Path $root -Parent
    if ($root -match '^[A-Za-z]:\\[^\\]+\\?$') { $parent = $root.Substring(0, 3) }
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { throw "The wiki index folder is not reachable: $root. Check that the drive or share is connected." }
    return $root
}

function Read-WikiMeta {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Dir)

    $file = Join-Path $Dir 'meta.txt'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    $meta = @{ Dir = $Dir }
    foreach ($line in [IO.File]::ReadAllLines($file, $script:Utf8)) {
        $i = $line.IndexOf('=')
        if ($i -gt 0) { $meta[$line.Substring(0, $i)] = $line.Substring($i + 1) }
    }
    return $meta
}

function Write-WikiMeta {
    [CmdletBinding()]
    [OutputType([void])]
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][System.Collections.IDictionary]$Meta)

    $lines = foreach ($k in @($Meta.Keys | Where-Object { $_ -ne 'Dir' } | Sort-Object)) { $k + '=' + (ConvertTo-WikiCell ([string]$Meta[$k])) }
    [IO.File]::WriteAllLines((Join-Path $Dir 'meta.txt'), [string[]]$lines, $script:Utf8)
}

function Get-WikiLocal {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([string]$Wiki)

    $root = Get-WikiIndexRoot
    $all = @()
    if (Test-Path -LiteralPath $root) {
        $all = @(Get-ChildItem -LiteralPath $root -Directory | ForEach-Object { Read-WikiMeta -Dir $_.FullName } | Where-Object { $_ })
    }
    if (-not $Wiki) { return $all }
    $hit = @($all | Where-Object { $_.'Name' -eq $Wiki -or $_.WikiId -eq $Wiki })
    if ($hit.Count -eq 0) {
        $names = (@($all | ForEach-Object { $_.'Name' }) -join ', ')
        if (-not $names) { $names = 'none' }
        throw "No local index for wiki '$Wiki'. Indexed wikis: $names. Build one with Update-WikiIndex -Wiki <name>."
    }
    return $hit
}

function Read-WikiRows {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string]$Dir)

    $file = Join-Path $Dir 'pages.tsv'
    $list = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $file)) { return $list.ToArray() }
    foreach ($line in [IO.File]::ReadAllLines($file, $script:Utf8)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $c = $line.Split("`t")
        if ($c.Count -lt 9) { continue }
        $list.Add([pscustomobject]@{
                Page = $c[0]; GitPath = $c[1]; ObjectId = $c[2]; ContentId = $c[3]; Title = $c[4]; Headings = $c[5]
                NTitle = $c[6]; NHead = $c[7]; NBody = $c[8]
            })
    }
    return $list.ToArray()
}

function Write-WikiRows {
    [CmdletBinding()]
    [OutputType([void])]
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add($script:IndexVersion)
    foreach ($r in ($Rows | Sort-Object Page)) {
        $cells = foreach ($n in 'Page', 'GitPath', 'ObjectId', 'ContentId', 'Title', 'Headings', 'NTitle', 'NHead', 'NBody') { ConvertTo-WikiCell ([string]$r.$n) }
        $lines.Add(($cells -join "`t"))
    }
    $file = Join-Path $Dir 'pages.tsv'
    $tmp = $file + '.tmp'
    [IO.File]::WriteAllLines($tmp, $lines.ToArray(), $script:Utf8)
    Move-WikiFile -Source $tmp -Destination $file
}

function Move-WikiFile {
    [CmdletBinding()]
    [OutputType([void])]
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)

    # On a shared folder another user may be reading the file for a moment: retry for up to 10 seconds.
    for ($i = 0; $i -lt 50; $i++) {
        try { Move-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop; return }
        catch { if ($i -eq 49) { throw } ; Start-Sleep -Milliseconds 200 }
    }
}

function Lock-WikiIndex {
    [CmdletBinding()]
    [OutputType([IO.FileStream])]
    param([Parameter(Mandatory)][string]$Dir)

    # One updater at a time per wiki (the folder may be shared). The OS drops the lock if the process dies.
    try {
        return [IO.File]::Open((Join-Path $Dir 'update.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    }
    catch [System.IO.IOException] { return $null }
}

function Read-WikiCatalog {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Dir)

    # catalog.tsv: ObjectId, Page, Summary, Keywords. Appended by parallel writers; the last line per ObjectId wins.
    $map = @{}
    $file = Join-Path $Dir 'catalog.tsv'
    if (-not (Test-Path -LiteralPath $file)) { return $map }
    foreach ($line in [IO.File]::ReadAllLines($file, $script:Utf8)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $c = $line.Split("`t")
        if ($c.Count -lt 4) { continue }
        $map[$c[0]] = [pscustomobject]@{ ObjectId = $c[0]; Page = $c[1]; Summary = $c[2]; Keywords = $c[3] }
    }
    return $map
}

function Add-WikiCatalogLine {
    [CmdletBinding()]
    [OutputType([void])]
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string[]]$Lines)

    $bytes = $script:Utf8.GetBytes((($Lines -join "`n") + "`n"))
    for ($i = 0; $i -lt 100; $i++) {
        $fs = $null
        try {
            $fs = [IO.File]::Open($File, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $fs.Write($bytes, 0, $bytes.Length)
            return
        }
        catch [System.IO.IOException] { Start-Sleep -Milliseconds 100 }
        finally { if ($fs) { $fs.Dispose() } }
    }
    throw 'catalog.tsv stayed locked for 10 seconds'
}

function Get-WikiContent {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Dir, [AllowEmptyString()][string]$ContentId)

    if (-not $ContentId) { return $null }
    $file = Join-Path (Join-Path $Dir 'content') ($ContentId + '.md')
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    return [IO.File]::ReadAllText($file, $script:Utf8)
}

function Find-WikiRow {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string]$Page)

    # Returns @{ Row = <row> } or @{ Candidates = <pages> }.
    $p = $Page.Trim()
    if (-not $p.StartsWith('/')) { $p = '/' + $p }
    $exact = @($Rows | Where-Object { $_.'Page' -eq $p -or $_.GitPath -eq $Page })
    if ($exact.Count -ge 1) { return @{ Row = $exact[0] } }
    $n = ConvertTo-WikiNorm $Page
    $last = ConvertTo-WikiNorm (($Page.Trim('/') -split '/')[-1])
    $byTitle = @($Rows | Where-Object { (ConvertTo-WikiNorm $_.Title) -eq $last })
    if ($byTitle.Count -eq 1) { return @{ Row = $byTitle[0] } }
    if ($byTitle.Count -gt 1) { return @{ Candidates = @($byTitle | ForEach-Object { $_.'Page' } | Select-Object -First 15) } }
    $contains = @($Rows | Where-Object { (ConvertTo-WikiNorm $_.'Page').Contains($n) })
    if ($contains.Count -eq 1) { return @{ Row = $contains[0] } }
    return @{ Candidates = @($contains | ForEach-Object { $_.'Page' } | Select-Object -First 15) }
}

#endregion Storage

#region Server

function Get-WikiProj {
    [CmdletBinding()]
    [OutputType([string])]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Tfs.psm1 publishes the project name as $global:Proj on purpose (see the DECISIONS file); this is the one place Wiki.psm1 reads it.')]
    param()

    if (-not $global:Proj) { throw 'The TFS project is not set: check ~\.claude\tfs-config.psd1 (run Test-TfsSetup).' }
    return [string]$global:Proj
}

<#
.SYNOPSIS
Lists the wikis of the project (live): Name, Id, Type (projectWiki or codeWiki), RepoId, Version (branch), MappedPath.
#>
function Get-Wiki {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    foreach ($w in @((Invoke-Tfs "$(Get-WikiProj)/_apis/wiki/wikis").value)) {
        $ver = 'wikiMaster'
        $v = @($w.versions | Where-Object { $_ })
        if ($v.Count -gt 0 -and $v[0].version) { $ver = $v[0].version }
        $mapped = '/'
        if ($w.mappedPath) { $mapped = $w.mappedPath }
        [pscustomobject]@{ Name = $w.'name'; Id = $w.'id'; Type = $w.type; RepoId = $w.repositoryId; Version = $ver; MappedPath = $mapped }
    }
}

function Resolve-WikiLive {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Wiki)

    $all = @(Get-Wiki)
    if ($all.Count -eq 0) { throw 'The project has no wiki' }
    if ($Wiki) {
        $hit = @($all | Where-Object { $_.'Name' -eq $Wiki -or $_.'Id' -eq $Wiki })
        if ($hit.Count -eq 1) { return $hit[0] }
        throw "Wiki '$Wiki' not found. Wikis: $((@($all | ForEach-Object { $_.'Name' }) -join ', '))"
    }
    if ($all.Count -eq 1) { return $all[0] }
    throw "Several wikis, pass -Wiki <name>: $((@($all | ForEach-Object { $_.'Name' }) -join ', '))"
}

function Get-WikiBlobText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$RepoId, [Parameter(Mandatory)][string]$ObjectId, [Parameter(Mandatory)][string]$GitPath, [Parameter(Mandatory)][string]$VersionQuery)

    try {
        $text = Invoke-Tfs "$(Get-WikiProj)/_apis/git/repositories/$RepoId/blobs/${ObjectId}?`$format=text" -Raw
    }
    catch {
        # Fallback: the items endpoint returns the file as JSON with .content.
        $item = Invoke-Tfs "$(Get-WikiProj)/_apis/git/repositories/$RepoId/items?path=$([uri]::EscapeDataString($GitPath))&includeContent=true&$VersionQuery"
        $text = $item.content
    }
    if ($null -eq $text) { return '' }
    return ([string]$text).TrimStart([char]0xFEFF)
}

function ConvertTo-WikiRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Page, [Parameter(Mandatory)][string]$GitPath, [Parameter(Mandatory)][string]$ObjectId, [AllowEmptyString()][string]$ContentId, [AllowNull()][AllowEmptyString()][string]$Markdown)

    $title = ($Page.Trim('/') -split '/')[-1]
    $heads = @(Get-WikiHeading $Markdown | ForEach-Object { $_.Text })
    $pathText = ($Page.Trim('/') -split '/') -join ' '
    return [pscustomobject]@{
        Page = $Page; GitPath = $GitPath; ObjectId = $ObjectId; ContentId = $ContentId; Title = $title
        Headings = ($heads -join ' | '); NTitle = (ConvertTo-WikiNorm $pathText); NHead = (ConvertTo-WikiNorm ($heads -join ' '))
        NBody = (ConvertTo-WikiNorm (ConvertTo-WikiPlain $Markdown))
    }
}

<#
.SYNOPSIS
Builds or refreshes the local index of one wiki (incremental: only pages whose git blob changed are downloaded).
.DESCRIPTION
Lists the wiki's git files in one call, downloads new or changed pages (up to -MaxPages within -MaxSeconds), removes deleted pages, and saves after every run, so a stopped run resumes. Pending > 0 means: run it again. Writes only under the index folder; reads TFS only.
#>
function Update-WikiIndex {
    [CmdletBinding()]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes only the local index cache; it never changes TFS.')]
    [OutputType([pscustomobject])]
    param([string]$Wiki, [int]$MaxPages = 400, [int]$MaxSeconds = 240, [switch]$Full)

    $w = Resolve-WikiLive -Wiki $Wiki
    $dir = Join-Path (Get-WikiIndexRoot) $w.'Id'
    $contentDir = Join-Path $dir 'content'
    if (-not (Test-Path -LiteralPath $contentDir)) { New-Item -ItemType Directory -Path $contentDir -Force | Out-Null }
    $lock = Lock-WikiIndex -Dir $dir
    if (-not $lock) {
        return [pscustomobject]@{ Wiki = $w.'Name'; Pages = $null; Downloaded = 0; Pending = $null; Failed = 0; RemovedFiles = 0; Seconds = 0; FirstError = ''; Message = 'Another update of this index is running (maybe by another user). Search works on the current index; try again in a few minutes.' }
    }
    try { return (Update-WikiIndexLocked -Wiki $w -Dir $dir -ContentDir $contentDir -MaxPages $MaxPages -MaxSeconds $MaxSeconds -Full:$Full) }
    finally { $lock.Dispose() }
}

function Update-WikiIndexLocked {
    [CmdletBinding()]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes only the local index cache; it never changes TFS.')]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Wiki, [Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$ContentDir, [int]$MaxPages, [int]$MaxSeconds, [switch]$Full)

    $w = $Wiki
    $dir = $Dir
    $contentDir = $ContentDir
    $scope = '/'
    if ($w.Type -eq 'codeWiki' -and $w.MappedPath) { $scope = $w.MappedPath }
    $verQ = 'versionDescriptor.version=' + [uri]::EscapeDataString($w.Version) + '&versionDescriptor.versionType=branch'
    $repoPath = "$(Get-WikiProj)/_apis/git/repositories/$($w.RepoId)"
    $items = @((Invoke-Tfs "$repoPath/items?scopePath=$([uri]::EscapeDataString($scope))&recursionLevel=Full&$verQ").value | Where-Object {
            -not $_.isFolder -and $_.gitObjectType -ne 'tree' -and $_.path -like '*.md' -and $_.path -notmatch '/\.'
        })
    $commitId = ''
    try { $commitId = [string]@((Invoke-Tfs "$repoPath/commits?searchCriteria.itemVersion.version=$([uri]::EscapeDataString($w.Version))&searchCriteria.`$top=1").value)[0].commitId }
    catch { Write-Verbose 'latest commit not available' }

    $old = @{}
    foreach ($r in @(Read-WikiRows -Dir $dir)) { $old[$r.GitPath] = $r }
    $rows = New-Object System.Collections.Generic.List[object]
    $todo = New-Object System.Collections.Generic.List[object]
    foreach ($it in $items) {
        $page = ConvertTo-WikiPagePath -GitPath $it.path -Scope $scope
        $prev = $old[$it.path]
        $hasFile = $prev -and $prev.ContentId -and (Test-Path -LiteralPath (Join-Path $contentDir ($prev.ContentId + '.md')))
        if ($prev -and $hasFile -and $prev.ContentId -eq $it.objectId -and -not $Full) {
            $rows.Add($prev)
            continue
        }
        $todo.Add(@{ Item = $it; Page = $page; Prev = $prev; HasFile = $hasFile })
    }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    $fetched = 0
    $failed = 0
    $firstError = ''
    foreach ($t in $todo) {
        $it = $t.Item
        $done = $false
        if ($fetched -lt $MaxPages -and $clock.Elapsed.TotalSeconds -lt $MaxSeconds) {
            try {
                $md = Get-WikiBlobText -RepoId $w.RepoId -ObjectId $it.objectId -GitPath $it.path -VersionQuery $verQ
                [IO.File]::WriteAllText((Join-Path $contentDir ($it.objectId + '.md')), $md, $script:Utf8)
                $rows.Add((ConvertTo-WikiRow -Page $t.'Page' -GitPath $it.path -ObjectId $it.objectId -ContentId $it.objectId -Markdown $md))
                $fetched++
                $done = $true
            }
            catch {
                $failed++
                if (-not $firstError) { $firstError = $_.Exception.Message }
            }
        }
        if (-not $done) {
            if ($t.Prev -and $t.HasFile) {
                # Keep the older text searchable until the new version is downloaded.
                $keep = $t.Prev
                $keep.ObjectId = $it.objectId
                $keep.'Page' = $t.'Page'
                $rows.Add($keep)
            }
            else {
                $rows.Add((ConvertTo-WikiRow -Page $t.'Page' -GitPath $it.path -ObjectId $it.objectId -ContentId '' -Markdown ''))
            }
        }
    }

    Write-WikiRows -Dir $dir -Rows $rows.ToArray()
    $used = @{}
    foreach ($r in $rows) { if ($r.ContentId) { $used[$r.ContentId] = $true } }
    $removedFiles = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $contentDir -Filter '*.md' -File)) {
        if (-not $used.ContainsKey($f.BaseName)) { Remove-Item -LiteralPath $f.FullName -Force; $removedFiles++ }
    }
    # Compact the catalog: keep the latest entry of pages whose stored text still exists.
    $cat = Read-WikiCatalog -Dir $dir
    if ($cat.Count -gt 0) {
        $keepLines = foreach ($e in $cat.Values) { if ($used.ContainsKey($e.ObjectId)) { (@($e.ObjectId, $e.'Page', $e.Summary, $e.Keywords) | ForEach-Object { ConvertTo-WikiCell $_ }) -join "`t" } }
        $catFile = Join-Path $dir 'catalog.tsv'
        [IO.File]::WriteAllLines($catFile + '.tmp', [string[]]@($keepLines), $script:Utf8)
        Move-WikiFile -Source ($catFile + '.tmp') -Destination $catFile
    }
    $pending = @($rows | Where-Object { $_.ContentId -ne $_.ObjectId }).Count
    $meta = @{
        WikiId = $w.'Id'; Name = $w.'Name'; Type = $w.Type; RepoId = $w.RepoId; Version = $w.Version; MappedPath = $scope
        CommitId = $commitId; Updated = [DateTime]::UtcNow.ToString('o'); Pages = $rows.Count; Pending = $pending
    }
    Write-WikiMeta -Dir $dir -Meta $meta
    $msg = 'Index is complete.'
    if ($pending -gt 0) { $msg = "Run Update-WikiIndex again: $pending pages are not downloaded yet." }
    return [pscustomobject]@{
        Wiki = $w.'Name'; Pages = $rows.Count; Downloaded = $fetched; Pending = $pending; Failed = $failed
        RemovedFiles = $removedFiles; Seconds = [int]$clock.Elapsed.TotalSeconds; FirstError = $firstError; Message = $msg
    }
}

<#
.SYNOPSIS
Shows the local indexes: Wiki, Pages, Pending, Catalog (pages with a summary), AgeDays; -CheckServer also asks TFS whether the wiki changed since.
#>
function Get-WikiIndexInfo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Wiki, [switch]$CheckServer)

    $locals = @(Get-WikiLocal -Wiki $Wiki)
    if ($locals.Count -eq 0) {
        return [pscustomobject]@{ Wiki = '(none)'; Pages = 0; Pending = 0; Catalog = 0; AgeDays = $null; ServerChanged = $null; IndexFolder = (Get-WikiIndexRoot) }
    }
    foreach ($m in $locals) {
        $rows = @(Read-WikiRows -Dir $m.Dir)
        $cat = Read-WikiCatalog -Dir $m.Dir
        $withCat = @($rows | Where-Object { $_.ContentId -and $cat.ContainsKey($_.ContentId) }).Count
        $age = $null
        if ($m.Updated) { $age = [math]::Round(([DateTime]::UtcNow - [DateTime]::Parse($m.Updated).ToUniversalTime()).TotalDays, 1) }
        $changed = $null
        if ($CheckServer) {
            try {
                $repoPath = "$(Get-WikiProj)/_apis/git/repositories/$($m.RepoId)"
                $latest = [string]@((Invoke-Tfs "$repoPath/commits?searchCriteria.itemVersion.version=$([uri]::EscapeDataString($m.Version))&searchCriteria.`$top=1").value)[0].commitId
                $changed = ($latest -ne $m.CommitId)
            }
            catch { $changed = 'unknown: ' + $_.Exception.Message }
        }
        [pscustomobject]@{
            Wiki = $m.'Name'; Pages = $rows.Count; Pending = @($rows | Where-Object { $_.ContentId -ne $_.ObjectId }).Count
            Catalog = $withCat; AgeDays = $age; ServerChanged = $changed; IndexFolder = $m.Dir
        }
    }
}

<#
.SYNOPSIS
Server-side wiki search (TFS Search extension). Fallback only: often not installed (404), and it does not handle Hebrew prefixes.
#>
function Search-WikiLive {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Query, [int]$Top = 10)

    $body = @{ searchText = $Query; '$skip' = 0; '$top' = $Top; filters = @{ Project = @(Get-WikiProj) }; includeFacets = $false }
    $r = Invoke-Tfs "$(Get-WikiProj)/_apis/search/wikisearchresults" -Method POST -Body $body -Ver '6.0-preview.1'
    foreach ($x in @($r.results)) {
        $hits = @($x.hits | ForEach-Object { $_.highlights } | ForEach-Object { [Net.WebUtility]::HtmlDecode(($_ -replace '<[^>]+>', '')) } | Select-Object -First 2) -join ' ... '
        [pscustomobject]@{ Wiki = $x.'wiki'.'name'; Page = (ConvertTo-WikiPagePath -GitPath ([string]$x.path)); Snippet = $hits }
    }
}

#endregion Server

#region Search and read

function Resolve-WikiPage {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Page, [string]$Wiki)

    # Finds the page in the local index (title or part of the path allowed). Returns Page, WikiName, WikiId, RepoId, Version, MappedPath, LocalText,
    # or Message when several pages match. No index or no match: the path is used as given and the wiki is resolved on the server.
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($m in @(Get-WikiLocal -Wiki $Wiki)) {
        $f = Find-WikiRow -Rows @(Read-WikiRows -Dir $m.Dir) -Page $Page
        if ($f.Row) {
            return @{
                Page = $f.'Row'.'Page'; WikiName = $m.'Name'; WikiId = $m.WikiId; RepoId = $m.RepoId; Version = $m.Version; MappedPath = $m.MappedPath
                LocalText = (Get-WikiContent -Dir $m.Dir -ContentId $f.Row.ContentId); Dir = $m.Dir
            }
        }
        foreach ($c in @($f.Candidates)) { if ($c) { $cands.Add($m.'Name' + ': ' + $c) } }
    }
    if ($cands.Count -gt 0) { return @{ Message = "Several pages match '$Page'. Pick one and call again with its full path:`n" + ($cands -join "`n") } }
    $w = Resolve-WikiLive -Wiki $Wiki
    $p = $Page.Trim()
    if (-not $p.StartsWith('/')) { $p = '/' + $p }
    $dir = $null
    try { $dir = Join-Path (Get-WikiIndexRoot) $w.'Id' } catch { Write-Verbose 'no index folder' }
    return @{ Page = $p; WikiName = $w.'Name'; WikiId = $w.'Id'; RepoId = $w.RepoId; Version = $w.Version; MappedPath = $w.MappedPath; LocalText = $null; Dir = $dir }
}

function Get-WikiLivePage {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WikiId, [Parameter(Mandatory)][string]$Page)

    $resp = Invoke-Tfs "$(Get-WikiProj)/_apis/wiki/wikis/$WikiId/pages?path=$([uri]::EscapeDataString($Page))&includeContent=true"
    return [string]$resp.content
}

function Get-WikiSnippet {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][string]$Markdown, [Parameter(Mandatory)][regex[]]$Patterns, [int]$Width = 200)

    if (-not $Markdown) { return '' }
    $best = $null
    $bestCount = 0
    $bestPos = 0
    foreach ($line in ($Markdown -split "`r?`n")) {
        if ($line.Trim().Length -lt 3) { continue }
        $plain = (ConvertTo-WikiPlain $line).Trim()
        $n = ConvertTo-WikiNorm $plain
        $count = 0
        $pos = -1
        foreach ($p in $Patterns) {
            $m = $p.Match($n)
            if ($m.Success) { $count++; if ($pos -lt 0) { $pos = $m.Index } }
        }
        # A heading line is the page structure, already shown by the title: prefer a body line with the same words.
        $isHeading = $line -match '^\s{0,3}#'
        $rank = $count
        if ($isHeading) { $rank = $count - 0.5 }
        if ($count -gt 0 -and $rank -gt $bestCount) {
            $best = $plain; $bestCount = $rank
            $bestPos = 0
            if ($n.Length -gt 0) { $bestPos = [int]($pos / $n.Length * $plain.Length) }
            if ($count -eq $Patterns.Count -and -not $isHeading) { break }
        }
    }
    if (-not $best) { return '' }
    $best = [regex]::Replace($best, '\s+', ' ')
    if ($best.Length -le $Width) { return $best }
    $start = [math]::Max(0, [math]::Min($bestPos - [int]($Width / 3), $best.Length - $Width))
    return '...' + $best.Substring($start, $Width) + '...'
}

<#
.SYNOPSIS
Searches the local wiki index (Hebrew-aware: prefixes, final letters, plural/feminine endings, niqqud, geresh). Several -Query values = alternative phrasings, searched in one call.
.DESCRIPTION
Each query is split into words (stop words dropped). A page must contain all words unless -Any; with fewer full matches than -Top, partial matches are added (Match shows found/total). Scores: title and path > catalog keywords > headings > body.
#>
function Search-Wiki {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string[]]$Query, [string]$Wiki, [int]$Top = 8, [string]$Under, [switch]$Any)

    $locals = @(Get-WikiLocal -Wiki $Wiki)
    if ($locals.Count -eq 0) { throw "No wiki index yet (folder $(Get-WikiIndexRoot)). Build it with Update-WikiIndex (tfs-wiki-index skill), or use Search-WikiLive / Get-WikiTree -Live meanwhile." }
    $queries = @(foreach ($q in $Query) {
            $terms = @(Get-WikiQueryTerm $q)
            if ($terms.Count -gt 0) {
                $opt = [Text.RegularExpressions.RegexOptions]::Compiled -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
                @{ Text = $q; Terms = $terms; Patterns = [regex[]]@($terms | ForEach-Object { New-Object regex((Get-WikiTermPattern $_), $opt) }); Phrase = ($terms -join ' ') }
            }
        })
    if ($queries.Count -eq 0) { throw 'The query has no searchable words (only stop words or single letters).' }

    $results = @{}
    foreach ($m in $locals) {
        if ($m.Updated) {
            $age = ([DateTime]::UtcNow - [DateTime]::Parse($m.Updated).ToUniversalTime()).TotalDays
            if ($age -gt $script:MaxAgeDays) { Write-Warning ("Index of wiki '{0}' is {1:N0} days old: run Update-WikiIndex -Wiki '{0}' (incremental)." -f $m.'Name', $age) }
        }
        if ([int]$m.Pending -gt 0) { Write-Warning "Wiki '$($m.'Name')': $($m.Pending) pages are indexed by title only (run Update-WikiIndex again)." }
        $cat = Read-WikiCatalog -Dir $m.Dir
        foreach ($r in @(Read-WikiRows -Dir $m.Dir)) {
            if ($Under -and -not $r.Page.StartsWith($Under, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $entry = $null
            if ($r.ContentId -and $cat.ContainsKey($r.ContentId)) { $entry = $cat[$r.ContentId] }
            $nCat = ''
            if ($entry) { $nCat = ConvertTo-WikiNorm ($entry.Summary + ' ' + $entry.Keywords) }
            foreach ($q in $queries) {
                $found = 0
                $score = 0
                foreach ($p in $q.Patterns) {
                    $t = [math]::Min($p.Matches($r.NTitle).Count, 3)
                    $h = [math]::Min($p.Matches($r.NHead).Count, 3)
                    $c = 0
                    if ($nCat) { $c = [math]::Min($p.Matches($nCat).Count, 3) }
                    $b = [math]::Min($p.Matches($r.NBody).Count, 10)
                    if ($t + $h + $c + $b -gt 0) { $found++ }
                    $score += 10 * $t + 6 * $c + 4 * $h + $b
                }
                if ($found -eq 0) { continue }
                $score += 8 * $found * $found
                $all = ($found -eq $q.Patterns.Count)
                if ($all) { $score += 20 }
                if ($q.Terms.Count -gt 1 -and ($r.NBody.Contains($q.Phrase) -or $r.NTitle.Contains($q.Phrase))) { $score += 15 }
                $key = $m.WikiId + '|' + $r.'Page'
                $prev = $results[$key]
                if (-not $prev -or ($all -and -not $prev.All) -or ($all -eq $prev.All -and $score -gt $prev.Score)) {
                    $results[$key] = @{ Score = $score; All = $all; Found = $found; Total = $q.Patterns.Count; Query = $q; Row = $r; Meta = $m; Cat = $entry }
                }
            }
        }
    }

    $sorted = @($results.Values | Sort-Object @{ e = { $_.All }; Descending = $true }, @{ e = { $_.Score }; Descending = $true })
    $full = @($sorted | Where-Object { $_.All })
    $pick = $full
    if ($Any -or $full.Count -lt $Top) { $pick = $sorted }
    $multi = ($locals.Count -gt 1)
    foreach ($x in ($pick | Select-Object -First $Top)) {
        $summary = ''
        if ($x.'Cat') { $summary = $x.Cat.Summary }
        $md = Get-WikiContent -Dir $x.Meta.Dir -ContentId $x.Row.ContentId
        $o = [ordered]@{ Score = $x.Score; Match = "$($x.Found)/$($x.'Total')" }
        if ($multi) { $o.'Wiki' = $x.'Meta'.'Name' }
        $o.'Page' = $x.'Row'.'Page'
        $o.Summary = $summary
        $o.Snippet = Get-WikiSnippet -Markdown $md -Patterns $x.Query.Patterns
        if ($Query.Count -gt 1) { $o.Query = $x.Query.Text }
        [pscustomobject]$o
    }
}

<#
.SYNOPSIS
Reads one wiki page live from the server (the local index only finds the page): full text (capped by -MaxChars), -Outline (headings with sizes) or one -Section. -Local reads the indexed copy instead.
.DESCRIPTION
-Page may be the full page path ('/A/B'), the title alone, or a part of the path; when several pages match, the candidates are listed instead. If the server fails, the indexed copy is used and the header says so.
#>
function Get-WikiPage {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Page, [string]$Wiki, [string]$Section, [switch]$Outline, [int]$MaxChars = 6000, [switch]$Local)

    $found = Resolve-WikiPage -Page $Page -Wiki $Wiki
    if ($found.Message) { return $found.Message }
    $pagePath = $found.'Page'
    $wikiName = $found.WikiName
    $md = $null
    $source = 'server'
    if ($Local) {
        $md = $found.LocalText
        $source = 'local copy'
        if ($null -eq $md) { return "Page $pagePath has no local copy yet (not downloaded). Read it without -Local." }
    }
    else {
        try {
            $md = Get-WikiLivePage -WikiId $found.WikiId -Page $pagePath
        }
        catch {
            if ($null -eq $found.LocalText) { throw }
            $md = $found.LocalText
            $source = 'local copy, the server failed (' + $_.Exception.Message + '); the text may be out of date'
        }
    }
    if ($null -eq $md) { $md = '' }

    $lines = @($md -split "`r?`n")
    $heads = @(Get-WikiHeading $md)
    if ($Outline) {
        $out = New-Object System.Collections.Generic.List[string]
        $out.Add("Page: $pagePath | Wiki: $wikiName | Source: $source | $($md.Length) chars | $($heads.Count) headings")
        for ($i = 0; $i -lt $heads.Count; $i++) {
            $end = $lines.Count
            for ($j = $i + 1; $j -lt $heads.Count; $j++) { if ($heads[$j].Level -le $heads[$i].Level) { $end = $heads[$j].Line; break } }
            $size = (($lines[$heads[$i].Line..($end - 1)]) -join "`n").Length
            $out.Add(('{0}{1} ({2} chars)' -f ('  ' * ($heads[$i].Level - 1)), $heads[$i].Text, $size))
        }
        return ($out -join "`n")
    }
    $text = $md
    $label = ''
    if ($Section) {
        $want = ConvertTo-WikiNorm $Section
        $hit = @($heads | Where-Object { (ConvertTo-WikiNorm $_.Text).Contains($want) })
        if ($hit.Count -eq 0) { return "No heading contains '$Section' in $pagePath. Use -Outline to see the headings." }
        $h = $hit[0]
        $end = $lines.Count
        foreach ($n in $heads) { if ($n.Line -gt $h.Line -and $n.Level -le $h.Level) { $end = $n.Line; break } }
        $text = ($lines[$h.Line..($end - 1)]) -join "`n"
        $label = " | Section: $($h.Text)"
        if ($hit.Count -gt 1) { $label += " (first of $($hit.Count) matching headings)" }
    }
    $note = ''
    if ($text.Length -gt $MaxChars) {
        $text = $text.Substring(0, $MaxChars)
        $note = "`n[truncated at $MaxChars chars: use -Outline and -Section, or a larger -MaxChars]"
    }
    return "Page: $pagePath | Wiki: $wikiName | Source: $source$label`n$text$note"
}

<#
.SYNOPSIS
Shows the page tree under -Under (default root) to -Depth levels, with the number of pages below each node. Local index, or -Live.
#>
function Get-WikiTree {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Wiki, [string]$Under = '/', [int]$Depth = 2, [switch]$Live)

    $paths = New-Object System.Collections.Generic.List[string]
    $locals = @()
    if (-not $Live) { $locals = @(Get-WikiLocal -Wiki $Wiki) }
    if ($locals.Count -gt 1 -and -not $Wiki) { throw "Several wikis are indexed, pass -Wiki <name>: $((@($locals | ForEach-Object { $_.'Name' }) -join ', '))" }
    if ($locals.Count -eq 1) {
        foreach ($r in @(Read-WikiRows -Dir $locals[0].Dir)) { $paths.Add($r.'Page') }
    }
    else {
        $w = Resolve-WikiLive -Wiki $Wiki
        $u = $Under
        if (-not $u.StartsWith('/')) { $u = '/' + $u }
        $root = Invoke-Tfs "$(Get-WikiProj)/_apis/wiki/wikis/$($w.'Id')/pages?path=$([uri]::EscapeDataString($u))&recursionLevel=Full"
        $stack = New-Object System.Collections.Stack
        $stack.Push($root)
        while ($stack.Count -gt 0) {
            $n = $stack.Pop()
            if ($n.path) { $paths.Add([string]$n.path) }
            foreach ($s in @($n.subPages)) { if ($s) { $stack.Push($s) } }
        }
    }
    $base = '/' + $Under.Trim('/')
    if ($base -eq '/') { $base = '' }
    $counts = @{}
    foreach ($p in $paths) {
        if ($base -and -not ($p -eq $base -or $p.StartsWith($base + '/', [StringComparison]::OrdinalIgnoreCase))) { continue }
        $rel = $p.Substring($base.Length).Trim('/')
        if (-not $rel) { continue }
        $segs = $rel.Split('/')
        for ($d = 1; $d -le [math]::Min($Depth, $segs.Count); $d++) {
            $node = ($segs[0..($d - 1)]) -join '/'
            if (-not $counts.ContainsKey($node)) { $counts[$node] = 0 }
            $counts[$node]++
        }
    }
    $out = New-Object System.Collections.Generic.List[string]
    $total = @($paths | Where-Object { -not $base -or $_.StartsWith($base + '/', [StringComparison]::OrdinalIgnoreCase) }).Count
    $out.Add("Tree under '$Under' ($total pages, depth $Depth; the number is pages at and below the node):")
    foreach ($k in ($counts.Keys | Sort-Object)) {
        $segs = $k.Split('/')
        $out.Add(('{0}{1} ({2})' -f ('  ' * ($segs.Count - 1)), $segs[-1], $counts[$k]))
    }
    return ($out -join "`n")
}

#endregion Search and read

#region Attachments

$script:TextExtensions = @('txt', 'md', 'csv', 'log', 'json', 'xml', 'yml', 'yaml', 'ini', 'config', 'sql', 'ps1', 'psm1', 'cs', 'js', 'ts', 'html', 'htm', 'bat', 'cmd', 'sh')
$script:OfficeExtensions = @('docx', 'pptx', 'xlsx')
$script:DownloadMaxAgeHours = 2

function Get-WikiAttachmentLink {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Markdown)

    # Markdown links/images and HTML href/src that point into .attachments/ (the wiki stores uploads there).
    if ([string]::IsNullOrEmpty($Markdown)) { return }
    $seen = @{}
    $rx = '(?:\]\(\s*<?|(?:href|src)\s*=\s*["''])([^)"''<>\s]*?\.attachments/[^)"''<>\s]+)'
    foreach ($m in [regex]::Matches($Markdown, $rx, 'IgnoreCase')) {
        $link = $m.Groups[1].Value
        $rest = [uri]::UnescapeDataString(($link -split '\.attachments/', 2)[1])
        $rest = ($rest -split '[?#]', 2)[0]
        if (-not $rest -or $seen.ContainsKey($rest)) { continue }
        $seen[$rest] = $true
        $name = ($rest -split '/')[-1]
        $ext = ''
        if ($name.Contains('.')) { $ext = ($name -split '\.')[-1].ToLowerInvariant() }
        [pscustomobject]@{ Name = $name; Type = $ext; RepoPath = '.attachments/' + $rest }
    }
}

function ConvertFrom-WikiOfficeFile {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Type)

    # docx/pptx/xlsx are zip files of XML: read the text parts with .NET only (no Office, no extra library).
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $parts = @()
        if ($Type -eq 'docx') { $parts = @($zip.Entries | Where-Object { $_.FullName -eq 'word/document.xml' }) }
        elseif ($Type -eq 'pptx') {
            $parts = @($zip.Entries | Where-Object { $_.FullName -match '^ppt/slides/slide(\d+)\.xml$' } |
                    Sort-Object { [int]([regex]::Match($_.FullName, '(\d+)\.xml$').Groups[1].Value) })
        }
        elseif ($Type -eq 'xlsx') { $parts = @($zip.Entries | Where-Object { $_.FullName -eq 'xl/sharedStrings.xml' }) }
        $out = New-Object System.Collections.Generic.List[string]
        $n = 0
        foreach ($e in $parts) {
            $n++
            $reader = New-Object IO.StreamReader($e.'Open'(), $script:Utf8)
            try { $xml = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $t = [regex]::Replace($xml, '<w:tab/>', "`t")
            $t = [regex]::Replace($t, '</w:p>|</a:p>|</si>|<w:br/>|<a:br/>', "`n")
            $t = [regex]::Replace($t, '<[^>]+>', '')
            $t = [Net.WebUtility]::HtmlDecode($t)
            $t = [regex]::Replace($t, '(\r?\n\s*){3,}', "`n`n").Trim()
            if ($Type -eq 'pptx') { $out.Add("--- slide $n ---") }
            $out.Add($t)
        }
        return ($out -join "`n")
    }
    finally { $zip.Dispose() }
}

function Clear-WikiStaleDownload {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$DownloadDir, [double]$OlderThanHours = $script:DownloadMaxAgeHours)

    if (-not (Test-Path -LiteralPath $DownloadDir)) { return 0 }
    $limit = [DateTime]::UtcNow.AddHours(-$OlderThanHours)
    $n = 0
    foreach ($d in @(Get-ChildItem -LiteralPath $DownloadDir -Directory | Where-Object { $_.LastWriteTimeUtc -lt $limit })) {
        if ($PSCmdlet.ShouldProcess($d.'Name', 'remove old download')) {
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
            $n++
        }
    }
    return $n
}

<#
.SYNOPSIS
Lists the attachments a wiki page links to, or downloads one live from the server (-Name) and returns its text.
.DESCRIPTION
Text files and Word/PowerPoint/Excel (docx, pptx, xlsx) come back as Text and the download is deleted at once. Other files (PDF, images, old .doc/.xls) are kept and Path is returned: read the file (for example with the Read tool), then remove it with Remove-WikiDownload -Path. Downloads go to <index folder>\<wikiId>\downloads\ and anything older than 2 hours there is removed on the next call.
#>
function Get-WikiAttachment {
    [CmdletBinding()]
    [OutputType([pscustomobject], [string])]
    param([Parameter(Mandatory)][string]$Page, [string]$Wiki, [string]$Name, [int]$MaxChars = 20000)

    $found = Resolve-WikiPage -Page $Page -Wiki $Wiki
    if ($found.Message) { return $found.Message }
    $links = @(Get-WikiAttachmentLink (Get-WikiLivePage -WikiId $found.WikiId -Page $found.'Page'))
    if ($links.Count -eq 0) { return "Page $($found.'Page') links to no attachments." }
    if (-not $Name) { return $links }
    $hit = @($links | Where-Object { $_.'Name' -eq $Name })
    if ($hit.Count -eq 0) { $hit = @($links | Where-Object { $_.'Name' -like "*$Name*" }) }
    if ($hit.Count -ne 1) {
        $what = 'No attachment'
        if ($hit.Count -gt 1) { $what = 'Several attachments' }
        return "$what of $($found.'Page') match '$Name'. Attachments: " + (@($links | ForEach-Object { $_.'Name' }) -join ' | ')
    }
    $a = $hit[0]

    $dir = $found.Dir
    if (-not $dir) { $dir = Join-Path (Get-WikiIndexRoot) $found.WikiId }
    $downloads = Join-Path $dir 'downloads'
    $null = Clear-WikiStaleDownload -DownloadDir $downloads
    $folder = Join-Path $downloads ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $file = Join-Path $folder ($a.'Name' -replace '[\\/:*?"<>|]', '_')

    $mapped = '/'
    if ($found.MappedPath) { $mapped = $found.MappedPath }
    $gitPath = $mapped.TrimEnd('/') + '/' + $a.RepoPath
    $verQ = 'versionDescriptor.version=' + [uri]::EscapeDataString($found.Version) + '&versionDescriptor.versionType=branch'
    try {
        $null = Invoke-Tfs "$(Get-WikiProj)/_apis/git/repositories/$($found.RepoId)/items?path=$([uri]::EscapeDataString($gitPath))&download=true&`$format=octetStream&$verQ" -OutFile $file
    }
    catch {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    $size = (Get-Item -LiteralPath $file).Length
    $text = $null
    if ($script:TextExtensions -contains $a.Type) { $text = [IO.File]::ReadAllText($file, $script:Utf8).TrimStart([char]0xFEFF) }
    elseif ($script:OfficeExtensions -contains $a.Type) {
        try { $text = ConvertFrom-WikiOfficeFile -Path $file -Type $a.Type }
        catch { $text = $null; Write-Verbose ('cannot read the office file: ' + $_.Exception.Message) }
    }
    $result = [ordered]@{ Name = $a.'Name'; Type = $a.Type; Bytes = $size; Page = $found.'Page'; Chars = $null; Text = $null; Path = $null; Note = '' }
    if ($null -ne $text) {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        $result.Chars = $text.Length
        if ($text.Length -gt $MaxChars) {
            $text = $text.Substring(0, $MaxChars)
            $result.Note = "truncated at $MaxChars chars: call again with a larger -MaxChars"
        }
        $result.Text = $text
    }
    else {
        $result.Path = $file
        $result.Note = 'Not readable here: read the file at Path (PDF and images with the Read tool), then Remove-WikiDownload -Path <Path>.'
    }
    return [pscustomobject]$result
}

<#
.SYNOPSIS
Deletes a file downloaded by Get-WikiAttachment (-Path), or every download older than 2 hours (no -Path). Only touches the index folder's downloads\.
#>
function Remove-WikiDownload {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([string]$Path)

    $root = [IO.Path]::GetFullPath((Get-WikiIndexRoot))
    if ($Path) {
        $full = [IO.Path]::GetFullPath($Path)
        $folder = Split-Path -Path $full -Parent
        $downloads = Split-Path -Path $folder -Parent
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or (Split-Path -Path $downloads -Leaf) -ne 'downloads') {
            throw "Not a wiki download: $Path"
        }
        $removed = 0
        if ((Test-Path -LiteralPath $folder) -and $PSCmdlet.ShouldProcess($full, 'remove download')) {
            Remove-Item -LiteralPath $folder -Recurse -Force
            $removed = 1
        }
        return [pscustomobject]@{ Removed = $removed }
    }
    $total = 0
    if (Test-Path -LiteralPath $root) {
        foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory)) {
            $total += Clear-WikiStaleDownload -DownloadDir (Join-Path $d.FullName 'downloads')
        }
    }
    return [pscustomobject]@{ Removed = $total }
}

#endregion Attachments

#region Catalog

<#
.SYNOPSIS
Pages that still need a catalog entry (summary + keywords), with their plain text capped at -MaxChars. -Part i -Of n splits the work between parallel agents.
#>
function Get-WikiCatalogTodo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Wiki, [int]$Top = 5, [int]$MaxChars = 2500, [string]$Under, [int]$Part = 1, [int]$Of = 1, [switch]$Count)

    $locals = @(Get-WikiLocal -Wiki $Wiki)
    if ($locals.Count -ne 1) { throw 'Pass -Wiki <name> (exactly one indexed wiki is needed).' }
    if ($Of -lt 1 -or $Part -lt 1 -or $Part -gt $Of) { throw '-Part must be between 1 and -Of' }
    $m = $locals[0]
    $cat = Read-WikiCatalog -Dir $m.Dir
    $rows = @(Read-WikiRows -Dir $m.Dir | Where-Object { $_.ContentId -and -not $cat.ContainsKey($_.ContentId) } | Sort-Object Page)
    if ($Under) { $rows = @($rows | Where-Object { $_.Page.StartsWith($Under, [StringComparison]::OrdinalIgnoreCase) }) }
    $mine = @(for ($i = 0; $i -lt $rows.Count; $i++) { if (($i % $Of) -eq ($Part - 1)) { $rows[$i] } })
    if ($Count) { return [pscustomobject]@{ Wiki = $m.'Name'; Todo = $mine.Count; TodoAllParts = $rows.Count } }
    foreach ($r in ($mine | Select-Object -First $Top)) {
        $plain = [regex]::Replace((ConvertTo-WikiPlain (Get-WikiContent -Dir $m.Dir -ContentId $r.ContentId)), '\s+', ' ').Trim()
        $len = $plain.Length
        if ($plain.Length -gt $MaxChars) { $plain = $plain.Substring(0, $MaxChars) + ' [...]' }
        [pscustomobject]@{ Page = $r.'Page'; Chars = $len; Headings = $r.Headings; Text = $plain }
    }
}

<#
.SYNOPSIS
Saves catalog entries: -Entries @(@{ Page = '/A/B'; Summary = '...'; Keywords = 'k1, k2' }, ...) or one entry with -Page -Summary -Keywords. Safe for parallel callers.
#>
function Set-WikiCatalog {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([string]$Wiki, [object[]]$Entries, [string]$Page, [string]$Summary, [string]$Keywords)

    $locals = @(Get-WikiLocal -Wiki $Wiki)
    if ($locals.Count -ne 1) { throw 'Pass -Wiki <name> (exactly one indexed wiki is needed).' }
    $m = $locals[0]
    if (-not $Entries) {
        if (-not $Page) { throw 'Pass -Entries or -Page with -Summary and -Keywords' }
        $Entries = @(@{ Page = $Page; Summary = $Summary; Keywords = $Keywords })
    }
    $rows = @(Read-WikiRows -Dir $m.Dir)
    $byPage = @{}
    foreach ($r in $rows) { $byPage[$r.'Page'] = $r }
    $lines = New-Object System.Collections.Generic.List[string]
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($e in $Entries) {
        $r = $byPage[[string]$e.'Page']
        if (-not $r -or -not $r.ContentId) { $missing.Add([string]$e.'Page'); continue }
        $lines.Add(((@($r.ContentId, $r.'Page', [string]$e.Summary, [string]$e.Keywords) | ForEach-Object { ConvertTo-WikiCell $_ }) -join "`t"))
    }
    if ($lines.Count -gt 0 -and $PSCmdlet.ShouldProcess('catalog.tsv', "add $($lines.Count) entries")) {
        Add-WikiCatalogLine -File (Join-Path $m.Dir 'catalog.tsv') -Lines $lines.ToArray()
    }
    return [pscustomobject]@{ Saved = $lines.Count; NotFound = ($missing -join ' | ') }
}

#endregion Catalog

Export-ModuleMember -Function Get-Wiki, Update-WikiIndex, Get-WikiIndexInfo, Search-Wiki, Search-WikiLive, Get-WikiPage, Get-WikiTree, Get-WikiAttachment, Remove-WikiDownload, Get-WikiCatalogTodo, Set-WikiCatalog
