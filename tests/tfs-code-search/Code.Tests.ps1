# Pester tests for plugins/tfs/skills/tfs-code-search/scripts/Code.psm1 against a mocked Invoke-Tfs (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ModuleSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-code-search/scripts/Code.psm1'
    $global:Proj = 'Proj'
    $global:Base = 'https://tfs.example/tfs/Coll'
    # A stand-in so Code.psm1 does not import the real Tfs module; every test mocks it.
    function global:Invoke-Tfs { param($Path, $Method, $Body, $Ver, [switch]$Raw, $OutFile, $TimeoutSec) throw "unmocked $Path" }
    # Stand-in for the shared-config reader in Tfs.psm1 (default values only).
    function global:Get-TfsSetting { param($Name) if ($Name -eq 'CodeCacheRoot') { return '' } throw "unexpected setting $Name" }
    Import-Module $script:ModuleSrc -Force
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $script:Head = 'aaaaaaaa11111111'
    $script:Downloads = 0
    $script:ZipEntries = @{ 'src/App.cs' = 'class PaymentService {}'; 'README.md' = 'hello' }
    function New-FakeZip {
        param([string]$File, [hashtable]$Entries)
        $fs = [IO.File]::Open($File, [IO.FileMode]::Create)
        $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
        foreach ($k in $Entries.Keys) {
            $w = New-Object IO.StreamWriter($zip.CreateEntry($k).Open())
            $w.Write($Entries[$k]); $w.Dispose()
        }
        $zip.Dispose(); $fs.Dispose()
    }

    Mock -ModuleName Code Invoke-Tfs {
        if ($Path -like '*/_apis/git/repositories') {
            return @{ value = @(
                    @{ name = 'Billing.Api'; id = 'r1'; defaultBranch = 'refs/heads/main' },
                    @{ name = 'Billing.Worker'; id = 'r2'; defaultBranch = 'refs/heads/main' },
                    @{ name = 'Users'; id = 'r3'; defaultBranch = 'refs/heads/develop' },
                    @{ name = 'Empty'; id = 'r4' }
                ) }
        }
        if ($Path -match '/refs\?filter=') {
            return @{ value = @(@{ name = 'refs/heads/main'; objectId = $script:Head }, @{ name = 'refs/heads/main-old'; objectId = 'bbbbbbbb' }, @{ name = 'refs/heads/develop'; objectId = 'cccccccc22' }) }
        }
        if ($Path -match '/items\?.*format=zip') {
            $script:LastZipPath = $Path
            $script:LastTimeout = $TimeoutSec
            $script:Downloads++
            New-FakeZip -File $OutFile -Entries $script:ZipEntries
            return (Get-Item -LiteralPath $OutFile)
        }
        throw "unexpected $Path"
    }
}

AfterAll {
    Remove-Module Code -Force -ErrorAction SilentlyContinue
    Remove-Item function:global:Invoke-Tfs -ErrorAction SilentlyContinue
    Remove-Item function:global:Get-TfsSetting -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_CODE_CACHE -ErrorAction SilentlyContinue
}

Describe 'Cache folder' {
    BeforeEach { Remove-Item env:CLAUDE_CODE_CACHE -ErrorAction SilentlyContinue }

    It 'uses CodeCacheRoot from the shared config when it is set' {
        Mock -ModuleName Code Get-TfsSetting { 'X:\CodeCache' } -ParameterFilter { $Name -eq 'CodeCacheRoot' }
        InModuleScope Code { Get-CodeCacheRoot } | Should -Be 'X:\CodeCache'
    }

    It 'falls back to LOCALAPPDATA\ClaudeCodeSearch when CodeCacheRoot is empty' {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = Join-Path $TestDrive 'lad'
            InModuleScope Code { Get-CodeCacheRoot } | Should -Be (Join-Path (Join-Path $TestDrive 'lad') 'ClaudeCodeSearch')
        }
        finally { $env:LOCALAPPDATA = $saved }
    }
}

Describe 'Sync-CodeRepo' {
    BeforeEach {
        $env:CLAUDE_CODE_CACHE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:Downloads = 0
        $script:Head = 'aaaaaaaa11111111'
        $script:ZipEntries = @{ 'src/App.cs' = 'class PaymentService {}'; 'README.md' = 'hello' }
    }
    It 'downloads the default branch at its head commit and extracts it' {
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $s.Status | Should -Be 'Downloaded'
        $s.Branch | Should -Be 'main'
        $s.Commit | Should -Be 'aaaaaaaa'
        $s.Files | Should -Be 2
        Get-Content -LiteralPath (Join-Path $s.LocalPath 'src/App.cs') | Should -Be 'class PaymentService {}'
        $script:LastZipPath | Should -Match 'versionDescriptor.version=aaaaaaaa11111111'
        $script:LastZipPath | Should -Match 'path=%2F&'
        $script:LastTimeout | Should -BeGreaterThan 100
        Test-Path -LiteralPath (Join-Path (Split-Path $s.LocalPath -Parent) 'download.zip.tmp') | Should -BeFalse
    }
    It 'does not download again while the head commit is the same' {
        $null = Sync-CodeRepo -Repo 'Billing.Api'
        (Sync-CodeRepo -Repo 'Billing.Api').Status | Should -Be 'UpToDate'
        $script:Downloads | Should -Be 1
    }
    It 'downloads again after a new commit and drops deleted files' {
        $first = Sync-CodeRepo -Repo 'Billing.Api'
        $script:Head = 'dddddddd33333333'
        $script:ZipEntries = @{ 'src/App.cs' = 'v2' }
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $s.Status | Should -Be 'Downloaded'
        $s.LocalPath | Should -Be $first.LocalPath
        Test-Path -LiteralPath (Join-Path $s.LocalPath 'README.md') | Should -BeFalse
    }
    It 'downloads again with -Force' {
        $null = Sync-CodeRepo -Repo 'Billing.Api'
        (Sync-CodeRepo -Repo 'Billing.Api' -Force).Status | Should -Be 'Downloaded'
    }
    It 'takes a unique part of the name and lists candidates otherwise' {
        (Sync-CodeRepo -Repo 'Users').Branch | Should -Be 'develop'
        (Sync-CodeRepo -Repo 'worker').Repo | Should -Be 'Billing.Worker'
        { Sync-CodeRepo -Repo 'Billing' } | Should -Throw '*Billing.Api, Billing.Worker*'
        { Sync-CodeRepo -Repo 'Nothing' } | Should -Throw '*not found*'
        { Sync-CodeRepo -Repo 'Empty' } | Should -Throw '*empty*'
    }
    It 'needs an exact branch name and suggests near ones' {
        { Sync-CodeRepo -Repo 'Billing.Api' -Branch 'mai' } | Should -Throw "*Branch 'mai' not found*"
        (Sync-CodeRepo -Repo 'Billing.Api' -Branch 'refs/heads/develop').Commit | Should -Be 'cccccccc'
    }
    It 'keeps folder snapshots apart and records the repo prefix of the zip root' {
        $script:ZipEntries = @{ 'Billing.Api/Program.cs' = 'x' }
        $s = Sync-CodeRepo -Repo 'Billing.Api' -Path '/src/Billing.Api'
        $s.Path | Should -Be '/src/Billing.Api'
        $script:LastZipPath | Should -Match 'path=%2Fsrc%2FBilling.Api&'
        (Get-CodeCache).Count | Should -Be 1
        $link = Get-CodeLink -Repo 'Billing.Api' -File (Join-Path $s.LocalPath 'Billing.Api/Program.cs') -Line 7
        $link | Should -Match ([regex]::Escape('path=' + [uri]::EscapeDataString('/src/Billing.Api/Program.cs')))
        $link | Should -Match '&line=7&'
        $link | Should -Match '_git/Billing.Api\?'
        $link | Should -Match 'version=GBmain'
    }
    It 'rejects dot segments in -Path' {
        { Sync-CodeRepo -Repo 'Billing.Api' -Path '/src/../x' } | Should -Throw "*'..'*"
    }
    It 'never writes outside the snapshot and skips over-long paths' {
        $script:ZipEntries = @{ '../evil.txt' = 'x'; ('a/' + ('n' * 300) + '.cs') = 'x'; 'ok.cs' = 'x' }
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $s.Files | Should -Be 1
        @($s.Skipped).Count | Should -Be 2
        Test-Path -LiteralPath (Join-Path (Split-Path $s.LocalPath -Parent) 'evil.txt') | Should -BeFalse
    }
    It 'refuses a second download while the snapshot is locked' {
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $dir = Split-Path $s.LocalPath -Parent
        $fs = [IO.File]::Open((Join-Path $dir 'sync.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try { { Sync-CodeRepo -Repo 'Billing.Api' } | Should -Throw '*Another download*' }
        finally { $fs.Dispose() }
    }
    It 'keeps the old snapshot when the download fails' {
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $script:Head = 'eeeeeeee'
        Mock -ModuleName Code Invoke-Tfs { throw 'HTTP 404 GET items :: not found' } -ParameterFilter { $Path -match 'format=zip' }
        { Sync-CodeRepo -Repo 'Billing.Api' } | Should -Throw '*404*'
        Test-Path -LiteralPath (Join-Path $s.LocalPath 'README.md') | Should -BeTrue
        (Get-CodeCache).Commit | Should -Be 'aaaaaaaa'
    }
}

Describe 'Cache and links' {
    BeforeEach {
        $env:CLAUDE_CODE_CACHE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:Head = 'aaaaaaaa11111111'
        $script:ZipEntries = @{ 'src/App.cs' = 'x' }
    }
    It 'lists nothing without a cache folder' {
        @(Get-CodeCache).Count | Should -Be 0
    }
    It 'lists, links and removes snapshots' {
        $s = Sync-CodeRepo -Repo 'Billing.Api'
        $c = @(Get-CodeCache -Repo 'Billing*')
        $c.Count | Should -Be 1
        $c[0].AgeHours | Should -BeLessThan 1
        Get-CodeLink -Repo 'Billing.Api' -File 'src\App.cs' | Should -Be ('https://tfs.example/tfs/Coll/Proj/_git/Billing.Api?path=' + [uri]::EscapeDataString('/src/App.cs') + '&version=GBmain')
        Get-CodeLink -Repo 'Billing.Api' -File (Join-Path $s.LocalPath 'src/App.cs') | Should -Match 'path=%2Fsrc%2FApp.cs&'
        { Get-CodeLink -Repo 'Users' -File 'a' } | Should -Throw '*Sync-CodeRepo*'
        (Remove-CodeCache -Repo 'Billing.Api').Removed | Should -BeTrue
        @(Get-CodeCache).Count | Should -Be 0
    }
}

Describe 'Helpers' {
    It 'makes safe folder keys' {
        InModuleScope Code {
            ConvertTo-CodeKey -Text 'feature/abc def' | Should -Be 'feature_abc_def'
            ConvertTo-CodeKey -Text '/' | Should -Be 'root'
            (ConvertTo-CodeKey -Text ('x' * 100)).Length | Should -BeLessOrEqual 60
        }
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
