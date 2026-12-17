# Pester tests for plugins/tfs/skills/tfs-wiki/scripts/Wiki.psm1 against a mocked Invoke-Tfs (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ModuleSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-wiki/scripts/Wiki.psm1'
    $global:Proj = 'Proj'
    # A stand-in so Wiki.psm1 does not import the real Tfs module; every test mocks it.
    function global:Invoke-Tfs { param($Path, $Method, $Body, $Ver, [switch]$Raw, $OutFile) throw "unmocked $Path" }
    # Stand-in for the shared-config reader in Tfs.psm1 (default values only).
    function global:Get-TfsSetting { param($Name) if ($Name -eq 'WikiIndexRoot') { return 'M:\ClaudeWikiIndex' } throw "unexpected setting $Name" }
    Import-Module $script:ModuleSrc -Force

    $script:Files = @{}
    $script:Attach = @{}
    $script:LiveFails = $false
    function Set-FakeWiki {
        param([hashtable]$Files)
        $script:Files = $Files
        $script:Attach = @{}
        $script:LiveFails = $false
        $env:CLAUDE_WIKI_INDEX = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    function Get-FakeId { param([string]$Text) ('{0:x8}' -f $Text.GetHashCode()) }

    Mock -ModuleName Wiki Invoke-Tfs {
        if ($Path -like '*/_apis/wiki/wikis') { return @{ value = @(@{ name = 'Proj.wiki'; id = 'w1'; type = 'projectWiki'; repositoryId = 'r1'; versions = @(@{ version = 'wikiMaster' }) }) } }
        if ($Path -like '*/items?scopePath*') {
            $v = @(@{ path = '/'; isFolder = $true; gitObjectType = 'tree' }, @{ path = '/.attachments/a.png'; objectId = 'att'; gitObjectType = 'blob' })
            foreach ($k in $script:Files.Keys) { $v += @{ path = $k; objectId = (Get-FakeId $script:Files[$k]); gitObjectType = 'blob' } }
            return @{ value = $v }
        }
        if ($Path -like '*/commits?*') { return @{ value = @(@{ commitId = 'c1' }) } }
        if ($Path -match '/pages\?path=([^&]+)') {
            if ($script:LiveFails) { throw 'HTTP 0 GET pages :: NETWORK' }
            $git = [uri]::UnescapeDataString($Matches[1]).Replace(' ', '-') + '.md'
            if ($script:Files.ContainsKey($git)) { return @{ content = 'LIVE ' + $script:Files[$git] } }
            throw 'HTTP 404 GET pages :: not found'
        }
        if ($Path -match '/items\?path=([^&]+)&download=true') {
            $script:LastDownload = [uri]::UnescapeDataString($Matches[1])
            $name = ($script:LastDownload -split '/')[-1]
            [IO.File]::WriteAllBytes($OutFile, $script:Attach[$name])
            return (Get-Item -LiteralPath $OutFile)
        }
        if ($Path -match '/blobs/([0-9a-f]+)\?') {
            $id = $Matches[1]
            foreach ($k in $script:Files.Keys) { if ((Get-FakeId $script:Files[$k]) -eq $id) { return $script:Files[$k] } }
        }
        throw "unexpected $Path"
    }
}

AfterAll {
    Remove-Module Wiki -Force -ErrorAction SilentlyContinue
    Remove-Item function:global:Invoke-Tfs -ErrorAction SilentlyContinue
    Remove-Item function:global:Get-TfsSetting -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_WIKI_INDEX -ErrorAction SilentlyContinue
}

Describe 'Text helpers' {
    It 'normalizes final letters, niqqud, bidi marks, geresh and maqaf' {
        InModuleScope Wiki {
            ConvertTo-WikiNorm "שָׁלוֹם" | Should -Be 'שלומ'
            ConvertTo-WikiNorm "ת`"ז" | Should -Be 'תז'
            ConvertTo-WikiNorm "צ׳ק" | Should -Be 'צק'
            ConvertTo-WikiNorm ("abc" + [char]0x200F + "DEF") | Should -Be 'abcdef'
            ConvertTo-WikiNorm ("בית" + [char]0x05BE + "ספר") | Should -Be 'בית ספר'
            ConvertTo-WikiNorm 'user_id, API!' | Should -Be 'user id api'
        }
    }
    It 'maps git file paths to page paths' {
        InModuleScope Wiki {
            ConvertTo-WikiPagePath -GitPath '/Folder-Name/Sub%2DPage.md' | Should -Be '/Folder Name/Sub-Page'
            ConvertTo-WikiPagePath -GitPath '/docs/wiki/A-B.md' -Scope '/docs/wiki' | Should -Be '/A B'
            ConvertTo-WikiPagePath -GitPath '/הרשאות-משתמשים.md' | Should -Be '/הרשאות משתמשים'
        }
    }
    It 'matches Hebrew words with prefixes, endings and final letters' -TestCases @(
        @{ Q = 'בדיקה'; Doc = 'ובבדיקות'; Hit = $true },
        @{ Q = 'בדיקות'; Doc = 'הבדיקה'; Hit = $true },
        @{ Q = 'משתמש'; Doc = 'למשתמשים'; Hit = $true },
        @{ Q = 'שרת'; Doc = 'השרתים'; Hit = $true },
        @{ Q = 'מערכת'; Doc = 'המערכות'; Hit = $true },
        @{ Q = 'שלום'; Doc = 'שלומי'; Hit = $true },
        @{ Q = 'שרת'; Doc = 'משרתת'; Hit = $true },
        @{ Q = 'שרת'; Doc = 'שרטוט'; Hit = $false },
        @{ Q = 'דוח'; Doc = 'דוחות'; Hit = $true },
        @{ Q = 'deploy'; Doc = 'deployment'; Hit = $true },
        @{ Q = 'deploy'; Doc = 'redeploy'; Hit = $false }
    ) {
        param($Q, $Doc, $Hit)
        InModuleScope Wiki -Parameters @{ Q = $Q; Doc = $Doc; Hit = $Hit } {
            param($Q, $Doc, $Hit)
            $p = Get-WikiTermPattern (ConvertTo-WikiNorm $Q)
            ([regex]::IsMatch((ConvertTo-WikiNorm $Doc), $p)) | Should -Be $Hit
        }
    }
    It 'drops stop words and one-letter words from queries' {
        InModuleScope Wiki {
            $t = Get-WikiQueryTerm 'איך מגדירים את ה API של השרת'
            $t | Should -Be @('מגדירימ', 'api', 'השרת')
        }
    }
}

Describe 'Update-WikiIndex' {
    BeforeEach {
        Set-FakeWiki @{
            '/הרשאות-משתמשים.md' = "# הרשאות`nכדי לקבל הרשאה למערכת פונים לצוות התשתיות.`n## בקשת הרשאות`nממלאים טופס."
            '/פריסה/התקנת-שרת.md' = "# התקנה`nבשרתי הבדיקות מתקינים עם deployment script.`n## שלבים`nלהעתיק קבצים."
            '/פריסה.md'            = "דף ראשי של פריסה"
        }
    }
    It 'indexes only .md pages, skipping folders and .attachments' {
        $r = Update-WikiIndex
        $r.Pages | Should -Be 3
        $r.Downloaded | Should -Be 3
        $r.Pending | Should -Be 0
    }
    It 'downloads only changed pages on a refresh and drops deleted ones' {
        Update-WikiIndex | Out-Null
        $script:Files['/פריסה.md'] = 'טקסט חדש'
        $script:Files.Remove('/הרשאות-משתמשים.md')
        $r = Update-WikiIndex
        $r.Downloaded | Should -Be 1
        $r.Pages | Should -Be 2
        $r.RemovedFiles | Should -Be 2
    }
    It 'stops at -MaxPages, keeps the rest pending and resumes' {
        $r = Update-WikiIndex -MaxPages 1
        $r.Pending | Should -Be 2
        $r.Message | Should -Match 'again'
        (Search-Wiki -Query 'התקנת') | Should -Not -BeNullOrEmpty
        $r2 = Update-WikiIndex
        $r2.Downloaded | Should -Be 2
        $r2.Pending | Should -Be 0
    }
}

Describe 'Search and read' {
    BeforeAll {
        Set-FakeWiki @{
            '/הרשאות-משתמשים.md' = "# הרשאות`nכדי לקבל הרשאה למערכת פונים לצוות התשתיות.`n## בקשת הרשאות`nממלאים טופס."
            '/פריסה/התקנת-שרת.md' = "# התקנה`nבשרתי הבדיקות מתקינים עם deployment script.`n## שלבים`nלהעתיק קבצים."
            '/כללי.md'             = "הרשאה אחת מוזכרת כאן בדרך אגב."
        }
        Update-WikiIndex | Out-Null
    }
    It 'ranks the title match first and returns a body snippet' {
        $r = @(Search-Wiki -Query 'הרשאה')
        $r[0].Page | Should -Be '/הרשאות משתמשים'
        $r[0].Snippet | Should -Match 'הרשאה למערכת'
        $r.Count | Should -Be 2
    }
    It 'prefers pages with all words and reports partial ones' {
        $r = @(Search-Wiki -Query 'שרת בדיקה')
        $r[0].Page | Should -Be '/פריסה/התקנת שרת'
        $r[0].Match | Should -Be '2/2'
    }
    It 'searches several phrasings in one call' {
        $r = @(Search-Wiki -Query 'deploy', 'פריסה')
        $r[0].Page | Should -Be '/פריסה/התקנת שרת'
    }
    It 'filters by -Under' {
        @(Search-Wiki -Query 'הרשאה' -Under '/פריסה').Count | Should -Be 0
    }
    It 'reads a page by title, an outline, and one section' {
        Get-WikiPage -Page 'התקנת שרת' | Should -Match 'LIVE # התקנה'
        Get-WikiPage -Page '/פריסה/התקנת שרת' -Outline | Should -Match 'שלבים'
        $s = Get-WikiPage -Page '/הרשאות משתמשים' -Section 'בקשת'
        $s | Should -Match 'ממלאים טופס'
        $s | Should -Not -Match 'צוות התשתיות'
    }
    It 'reads from the server by default and from the index with -Local' {
        Get-WikiPage -Page '/כללי' | Should -Match 'Source: server\n?.*LIVE'
        $l = Get-WikiPage -Page '/כללי' -Local
        $l | Should -Match 'Source: local copy'
        $l | Should -Not -Match 'LIVE'
    }
    It 'falls back to the indexed copy when the server fails, and says so' {
        $script:LiveFails = $true
        try { $r = Get-WikiPage -Page '/כללי' }
        finally { $script:LiveFails = $false }
        $r | Should -Match 'server failed'
        $r | Should -Match 'בדרך אגב'
    }
    It 'caps long pages' {
        Get-WikiPage -Page '/הרשאות משתמשים' -MaxChars 10 | Should -Match 'truncated'
    }
    It 'shows the tree with page counts' {
        $t = Get-WikiTree
        $t | Should -Match 'פריסה \(1\)'
        $t | Should -Match '3 pages'
    }
}

Describe 'Shared index folder' {
    BeforeEach {
        Set-FakeWiki @{ '/א.md' = 'טקסט' }
    }
    It 'lets only one update run at a time' {
        Update-WikiIndex | Out-Null
        $lockFile = Join-Path (Join-Path $env:CLAUDE_WIKI_INDEX 'w1') 'update.lock'
        $held = [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None')
        try { $r = Update-WikiIndex }
        finally { $held.Dispose() }
        $r.Message | Should -Match 'Another update'
        (Update-WikiIndex).Message | Should -Be 'Index is complete.'
    }
    It 'uses WikiIndexRoot from the shared config when CLAUDE_WIKI_INDEX is not set' {
        Remove-Item env:CLAUDE_WIKI_INDEX
        $script:CfgRoot = Join-Path $TestDrive 'from-config'
        Mock -ModuleName Wiki Get-TfsSetting { $script:CfgRoot } -ParameterFilter { $Name -eq 'WikiIndexRoot' }
        (Get-WikiIndexInfo).IndexFolder | Should -Be $script:CfgRoot
    }
    It 'uses M:\ClaudeWikiIndex (the config default) when CLAUDE_WIKI_INDEX is not set' {
        Remove-Item env:CLAUDE_WIKI_INDEX
        if (Test-Path 'M:\') { Set-ItResult -Skipped -Because 'an M: drive exists here' }
        { Get-WikiIndexInfo } | Should -Throw '*not reachable: M:\ClaudeWikiIndex*'
    }
    It 'says clearly when the index folder is not reachable' {
        $env:CLAUDE_WIKI_INDEX = Join-Path (Join-Path $TestDrive 'no-such-drive') 'ClaudeWikiIndex'
        { Get-WikiIndexInfo } | Should -Throw '*not reachable*'
    }
}

Describe 'Attachments' {
    BeforeAll {
        Set-FakeWiki @{ '/נהלים.md' = "# נהלים`nראה [הנוהל](/.attachments/נוהל%20גישה-1a2b.docx) ו-![תרשים](/.attachments/map.png) וגם <a href=`"/.attachments/spec.pdf`">pdf</a> ו-[קובץ](.attachments/notes.txt)." }
        Update-WikiIndex | Out-Null
        # A minimal docx: a zip with word/document.xml.
        Add-Type -AssemblyName System.IO.Compression
        $ms = New-Object IO.MemoryStream
        $zip = New-Object IO.Compression.ZipArchive($ms, [IO.Compression.ZipArchiveMode]::Create, $true)
        $w = New-Object IO.StreamWriter($zip.CreateEntry('word/document.xml').Open(), (New-Object Text.UTF8Encoding($false)))
        $w.Write('<w:document><w:body><w:p><w:r><w:t>שורה ראשונה &amp; עוד</w:t></w:r></w:p><w:p><w:r><w:t>שורה שנייה</w:t></w:r></w:p></w:body></w:document>')
        $w.Dispose(); $zip.Dispose()
        $script:Attach['נוהל גישה-1a2b.docx'] = $ms.ToArray()
        $script:Attach['notes.txt'] = [Text.Encoding]::UTF8.GetBytes('הערות בטקסט')
        $script:Attach['spec.pdf'] = [byte[]](37, 80, 68, 70)
    }
    It 'lists the attachments linked from the page' {
        $l = @(Get-WikiAttachment -Page '/נהלים')
        @($l.Name) | Should -Be @('נוהל גישה-1a2b.docx', 'map.png', 'spec.pdf', 'notes.txt')
        $l[0].Type | Should -Be 'docx'
    }
    It 'downloads a Word file from the repo, returns its text and deletes the file' {
        $r = Get-WikiAttachment -Page '/נהלים' -Name 'נוהל'
        $script:LastDownload | Should -Be '/.attachments/נוהל גישה-1a2b.docx'
        $r.Text | Should -Match 'שורה ראשונה & עוד\s+שורה שנייה'
        $r.Path | Should -BeNullOrEmpty
        @(Get-ChildItem -Path (Join-Path $env:CLAUDE_WIKI_INDEX 'w1/downloads') -Recurse -File).Count | Should -Be 0
    }
    It 'returns plain text files as text' {
        (Get-WikiAttachment -Page '/נהלים' -Name 'notes.txt').Text | Should -Be 'הערות בטקסט'
    }
    It 'keeps a PDF for the Read tool and removes it on request' {
        $r = Get-WikiAttachment -Page '/נהלים' -Name 'spec.pdf'
        $r.Text | Should -BeNullOrEmpty
        Test-Path -LiteralPath $r.Path | Should -BeTrue
        $r.Note | Should -Match 'Remove-WikiDownload'
        (Remove-WikiDownload -Path $r.Path).Removed | Should -Be 1
        Test-Path -LiteralPath (Split-Path $r.Path -Parent) | Should -BeFalse
    }
    It 'refuses to delete anything outside the downloads folder' {
        { Remove-WikiDownload -Path (Join-Path $TestDrive 'x.txt') } | Should -Throw '*Not a wiki download*'
    }
    It 'says which attachments exist when the name does not match' {
        Get-WikiAttachment -Page '/נהלים' -Name 'zzz' | Should -Match 'No attachment.*spec.pdf'
    }
    It 'clears downloads older than two hours' {
        $old = Join-Path $env:CLAUDE_WIKI_INDEX 'w1/downloads/old1'
        New-Item -ItemType Directory -Path $old -Force | Out-Null
        (Get-Item $old).LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-3)
        (Remove-WikiDownload).Removed | Should -Be 1
    }
}

Describe 'Catalog' {
    BeforeAll {
        Set-FakeWiki @{ '/א.md' = 'טקסט א'; '/ב.md' = 'טקסט ב'; '/ג.md' = 'טקסט ג' }
        Update-WikiIndex | Out-Null
    }
    It 'splits the todo list between parts' {
        $a = @(Get-WikiCatalogTodo -Wiki 'Proj.wiki' -Part 1 -Of 2 -Top 10)
        $b = @(Get-WikiCatalogTodo -Wiki 'Proj.wiki' -Part 2 -Of 2 -Top 10)
        ($a.Count + $b.Count) | Should -Be 3
        @($a.Page | Where-Object { $b.Page -contains $_ }).Count | Should -Be 0
    }
    It 'saves entries, makes them searchable and removes them from the todo list' {
        $r = Set-WikiCatalog -Wiki 'Proj.wiki' -Entries @(@{ Page = '/א'; Summary = 'הסבר על הרשאות'; Keywords = 'permissions, גישה' }, @{ Page = '/לא-קיים'; Summary = 'x'; Keywords = 'y' })
        $r.Saved | Should -Be 1
        $r.NotFound | Should -Be '/לא-קיים'
        (Get-WikiCatalogTodo -Wiki 'Proj.wiki' -Count).TodoAllParts | Should -Be 2
        $hit = @(Search-Wiki -Query 'permissions')
        $hit[0].Page | Should -Be '/א'
        $hit[0].Summary | Should -Be 'הסבר על הרשאות'
        (Get-WikiIndexInfo).Catalog | Should -Be 1
    }
    It 'drops the entry of a page whose text changed' {
        $script:Files['/א.md'] = 'טקסט חדש לגמרי'
        Update-WikiIndex | Out-Null
        (Get-WikiIndexInfo).Catalog | Should -Be 0
    }
}

Describe 'No index yet' {
    BeforeAll { Set-FakeWiki @{ '/א.md' = 'טקסט' } }
    It 'reports no index and tells how to build one' {
        (Get-WikiIndexInfo).Wiki | Should -Be '(none)'
        { Search-Wiki -Query 'טקסט' } | Should -Throw '*Update-WikiIndex*'
    }
    It 'reads the page from the server by its path' {
        Get-WikiPage -Page '/א' | Should -Match 'LIVE טקסט'
    }
}

Describe 'Static checks' {
    It 'is clean under PSScriptAnalyzer with the 5.1 compatibility rules' {
        if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) { Set-ItResult -Skipped -Because 'PSScriptAnalyzer not installed' }
        $settings = Join-Path $script:RepoRoot 'tests/tfs-core/PSScriptAnalyzerSettings.psd1'
        $issues = @(Invoke-ScriptAnalyzer -Path $script:ModuleSrc -Settings $settings)
        ($issues | ForEach-Object { "$($_.RuleName) L$($_.Line): $($_.Message)" }) -join "`n" | Should -BeNullOrEmpty
    }
    It 'has ASCII-only code after the BOM' {
        $bytes = [IO.File]::ReadAllBytes($script:ModuleSrc)
        ($bytes[0..2] -join ',') | Should -Be '239,187,191'
        @($bytes[3..($bytes.Length - 1)] | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
