# Pester tests for plugins/tfs/skills/tfs-git/scripts/Git.psm1 against a mocked Invoke-Tfs and the real tfs-core module for config and helpers (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:CoreSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-core/scripts/Tfs.psm1'
    $script:ModuleSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-git/scripts/Git.psm1'
    $script:SettingsFile = Join-Path $script:RepoRoot 'tests/tfs-core/PSScriptAnalyzerSettings.psd1'
    $script:TBase = 'https://tfs.test.invalid/tfs/Coll'
    $cfg = Join-Path ([IO.Path]::GetTempPath()) ('tfs-git-test-' + [guid]::NewGuid().ToString('N') + '.psd1')
    Set-Content -LiteralPath $cfg -Value "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj' }" -Encoding UTF8
    $script:CfgFile = $cfg
    $env:CLAUDE_TFS_CONFIG = $cfg
    Remove-Module Tfs, Git -Force -ErrorAction SilentlyContinue
    Import-Module $script:CoreSrc -Force -Global
    Import-Module $script:ModuleSrc -Force

    $script:Calls = [System.Collections.Generic.List[object]]::new()
    $script:Reply = $null
    Mock -ModuleName Git Invoke-Tfs {
        $script:Calls.Add([pscustomobject]@{ Path = $Path; Method = $Method })
        return $script:Reply
    }
    function Assert-NoHost { param($Value) (ConvertTo-Json -InputObject $Value -Depth 10) | Should -Not -Match 'tfs\.test\.invalid' }
}

AfterAll {
    Remove-Module Git, Tfs -Force -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_TFS_CONFIG -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:CfgFile -ErrorAction SilentlyContinue
}

Describe 'Static checks' {
    It 'PSScriptAnalyzer reports zero findings with the 5.1 compatibility settings' {
        if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) { Set-ItResult -Skipped -Because 'PSScriptAnalyzer not installed'; return }
        $findings = @(Invoke-ScriptAnalyzer -Path $script:ModuleSrc -Settings $script:SettingsFile)
        ($findings | ForEach-Object { "$($_.RuleName) $($_.ScriptName):$($_.Line) $($_.Message)" }) | Should -BeNullOrEmpty
    }

    It 'ships Git.psm1 as UTF-8 BOM and ASCII-only' {
        $bytes = [System.IO.File]::ReadAllBytes($script:ModuleSrc)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        @($bytes[3..($bytes.Length - 1)] | Where-Object { $_ -gt 127 }) | Should -BeNullOrEmpty
    }

    It 'never writes a variable followed by ? inside a URL string' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '(?<!\{)\$[A-Za-z_]\w*\?') | Should -BeNullOrEmpty
    }

    It 'contains no file-writing, certificate-bypass or other forbidden commands' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '\b(Out-File|Set-Content|Add-Content|New-Item|Export-Csv|Write-Host|SkipCertificateCheck|ServerCertificateValidationCallback)\b') | Should -BeNullOrEmpty
    }

    It 'contains no domain-like member access (mail-safe script)' {
        $lines = Get-Content -LiteralPath $script:ModuleSrc | Where-Object { $_ -notmatch '^\s*#' }
        @($lines | Where-Object { $_ -match '\w\.(name|id|page|zip|new|app|dev|io|md|sh|to|is|in|me|co|info|net|com|org)\b' }) | Should -BeNullOrEmpty
    }

    It 'exports exactly the 4 documented functions' {
        @((Get-Module Git).ExportedFunctions.Keys | Sort-Object) | Should -Be @('Find-TfsRepo', 'Get-TfsCommitChanges', 'Get-TfsCommits', 'Get-TfsPR')
    }
}

Describe 'Find-TfsRepo' {
    BeforeEach { $script:Calls.Clear() }

    It 'filters by wildcard case-insensitively, sorts by name and returns Name, Id, DefaultBranch only' {
        $script:Reply = [pscustomobject]@{ value = @(
                [pscustomobject]@{ id = 'id-z'; name = 'zeta'; defaultBranch = 'refs/heads/main'; url = "$($script:TBase)/x" }
                [pscustomobject]@{ id = 'id-a'; name = 'Alpha'; defaultBranch = 'refs/heads/develop'; url = "$($script:TBase)/y" }
                [pscustomobject]@{ id = 'id-l'; name = 'alpine' }
                [pscustomobject]@{ id = 'id-b'; name = 'beta'; defaultBranch = 'refs/heads/main' }
            ) }
        $r = @(Find-TfsRepo -Name 'al*')
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories'
        @($r.Name) | Should -Be @('Alpha', 'alpine')
        $r[0].PSObject.Properties.Name | Should -Be @('Name', 'Id', 'DefaultBranch')
        $r[0].DefaultBranch | Should -Be 'develop'
        $r[1].DefaultBranch | Should -BeNullOrEmpty
        Assert-NoHost $r
    }

    It 'returns only the first N after sorting, defaulting to the configured top' {
        $script:Reply = [pscustomobject]@{ value = @(1..30 | ForEach-Object { [pscustomobject]@{ id = "id$_"; name = ('repo{0:D2}' -f $_) } }) }
        @(Find-TfsRepo).Count | Should -Be 20
        @((Find-TfsRepo -Top 3).Name) | Should -Be @('repo01', 'repo02', 'repo03')
    }

    It 'returns nothing when no repository matches' {
        $script:Reply = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'x'; name = 'beta' }) }
        @(Find-TfsRepo -Name 'zzz*').Count | Should -Be 0
    }
}

Describe 'Get-TfsPR' {
    BeforeEach { $script:Calls.Clear() }

    BeforeAll {
        function New-PrFixture {
            param([int]$Id)
            [pscustomobject]@{
                pullRequestId = $Id; title = "PR $Id"; status = 'active'; isDraft = $true; mergeStatus = 'succeeded'
                creationDate = '2026-11-02T13:05:09.5Z'; sourceRefName = 'refs/heads/feature/x'; targetRefName = 'refs/heads/main'
                repository = [pscustomobject]@{ id = 'rid'; name = 'svc'; url = "$($script:TBase)/Proj/_apis/git/repositories/rid" }
                createdBy = [pscustomobject]@{ displayName = 'Dana Levi'; uniqueName = 'dana@example.invalid' }
            }
        }
    }

    It 'lists active PRs project-wide by default and returns the documented fields without the creator' {
        $script:Reply = [pscustomobject]@{ value = @(New-PrFixture 12) }
        $r = @(Get-TfsPR)
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/pullrequests?searchCriteria.status=active&$top=20'
        $r[0].PSObject.Properties.Name | Should -Be @('Id', 'Title', 'Repo', 'Source', 'Target', 'Status', 'IsDraft', 'Created', 'MergeStatus')
        $r[0].Id | Should -Be 12
        $r[0].Repo | Should -Be 'svc'
        $r[0].Source | Should -Be 'feature/x'
        $r[0].Target | Should -Be 'main'
        $r[0].IsDraft | Should -BeTrue
        $r[0].Created | Should -Be '2026-11-02 13:05'
        $r[0].MergeStatus | Should -Be 'succeeded'
        (ConvertTo-Json -InputObject $r) | Should -Not -Match 'example\.invalid|Dana'
        Assert-NoHost $r
    }

    It 'uses the per-repository path with an escaped repo name, the status, the target branch and top' {
        $script:Reply = [pscustomobject]@{ value = @() }
        $null = Get-TfsPR -Repo 'my repo' -Status completed -TargetBranch 'release/1.0' -Top 5
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories/my%20repo/pullrequests?searchCriteria.status=completed&searchCriteria.targetRefName=refs/heads/release%2F1.0&$top=5'
    }

    It '-Active is a switch that means status active' {
        $script:Reply = [pscustomobject]@{ value = @() }
        $null = Get-TfsPR -Active
        $script:Calls[0].Path | Should -BeLike '*searchCriteria.status=active&*'
    }

    It '-Active together with another -Status throws instead of guessing' {
        { Get-TfsPR -Active -Status completed } | Should -Throw '*-Active*-Status*'
        $script:Calls.Count | Should -Be 0
    }

    It 'rejects a status outside active, completed, abandoned and all' {
        { Get-TfsPR -Status deleted } | Should -Throw
    }

    It 'defaults IsDraft to false when the server omits it' {
        $pr = New-PrFixture 3
        $pr.PSObject.Properties.Remove('isDraft')
        $script:Reply = [pscustomobject]@{ value = @($pr) }
        @(Get-TfsPR)[0].IsDraft | Should -BeFalse
    }
}

Describe 'Get-TfsCommits' {
    BeforeEach { $script:Calls.Clear() }

    BeforeAll {
        function New-CommitFixture {
            param([string]$Sha, [string]$Comment)
            [pscustomobject]@{ commitId = $Sha; comment = $Comment; committer = [pscustomobject]@{ name = 'Dana'; email = 'dana@example.invalid'; date = '2026-11-02T13:05:09Z' } }
        }
    }

    It 'sends the escaped branch as searchCriteria.itemVersion.version and the top as searchCriteria.$top' {
        $script:Reply = [pscustomobject]@{ value = @() }
        $null = Get-TfsCommits -Repo 'my repo' -Branch 'feature/x' -Top 7
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories/my%20repo/commits?searchCriteria.itemVersion.version=feature%2Fx&searchCriteria.$top=7'
    }

    It 'omits the version criteria without -Branch so the server uses the default branch' {
        $script:Reply = [pscustomobject]@{ value = @() }
        $null = Get-TfsCommits -Repo 'svc'
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories/svc/commits?searchCriteria.$top=20'
    }

    It 'returns an 8-character sha, the first comment line and a UTC date, with no committer data' {
        $script:Reply = [pscustomobject]@{ value = @(New-CommitFixture '0123456789abcdef0123456789abcdef01234567' "Fix the bug`n`nLong body text") }
        $r = @(Get-TfsCommits -Repo 'svc')
        $r[0].PSObject.Properties.Name | Should -Be @('Sha', 'Comment', 'Date')
        $r[0].Sha | Should -Be '01234567'
        $r[0].Comment | Should -Be 'Fix the bug'
        $r[0].Date | Should -Be '2026-11-02 13:05'
        (ConvertTo-Json -InputObject $r) | Should -Not -Match 'example\.invalid|Dana'
        Assert-NoHost $r
    }

    It 'cuts a long first line to 200 characters and survives a missing comment' {
        $script:Reply = [pscustomobject]@{ value = @((New-CommitFixture 'aaaaaaaabbbbbbbb' ('x' * 300)), (New-CommitFixture 'ccccccccdddddddd' $null)) }
        $r = @(Get-TfsCommits -Repo 'svc')
        $r[0].Comment.Length | Should -Be 200
        $r[1].Comment | Should -Be ''
    }
}

Describe 'Path segment safety' {
    BeforeEach { $script:Calls.Clear(); $script:Reply = [pscustomobject]@{ value = @() } }

    It '<Name> rejects dot segments before any call' -ForEach @(
        @{ Name = 'Get-TfsPR -Repo ..'; Call = { Get-TfsPR -Repo '..' } }
        @{ Name = 'Get-TfsPR -Repo a/../b'; Call = { Get-TfsPR -Repo 'a/../b' } }
        @{ Name = 'Get-TfsPR -TargetBranch ..'; Call = { Get-TfsPR -TargetBranch '..' } }
        @{ Name = 'Get-TfsCommits -Repo .'; Call = { Get-TfsCommits -Repo '.' } }
        @{ Name = 'Get-TfsCommits -Branch ..'; Call = { Get-TfsCommits -Repo svc -Branch '..' } }
        @{ Name = 'Get-TfsCommits -Branch x\..\y'; Call = { Get-TfsCommits -Repo svc -Branch 'x\..\y' } }
    ) {
        $Call | Should -Throw '*path segment*'
        $script:Calls.Count | Should -Be 0
    }

    It 'still accepts dots inside a normal name' {
        { Get-TfsCommits -Repo 'my.repo' -Branch 'release/1.2.3' } | Should -Not -Throw
    }
}

Describe 'Get-TfsCommits -Author and Get-TfsCommitChanges' {
    BeforeEach { $script:Calls.Clear() }

    It 'adds only the author display name with -Author, never the email' {
        $script:Reply = [pscustomobject]@{ value = @([pscustomobject]@{ commitId = '0123456789abcdef'; comment = 'x'; author = [pscustomobject]@{ name = 'Dana'; email = 'dana@example.invalid' }; committer = [pscustomobject]@{ date = '2026-11-02T13:05:09Z' } }) }
        $r = @(Get-TfsCommits -Repo 'svc' -Author)
        $r[0].PSObject.Properties.Name | Should -Be @('Sha', 'Comment', 'Date', 'Author')
        $r[0].Author | Should -Be 'Dana'
        (ConvertTo-Json -InputObject $r) | Should -Not -Match 'example\.invalid'
    }

    It 'returns only blob entries with ChangeType and Path, skipping folders' {
        $script:Reply = [pscustomobject]@{ changes = @(
                [pscustomobject]@{ changeType = 'edit'; item = [pscustomobject]@{ path = '/src'; isFolder = $true; gitObjectType = 'tree' } }
                [pscustomobject]@{ changeType = 'edit'; item = [pscustomobject]@{ path = '/src/A.cs'; gitObjectType = 'blob' } }
            ) }
        $r = @(Get-TfsCommitChanges -Repo 'svc' -Sha 'abc123')
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories/svc/commits/abc123/changes?$top=20'
        $r.Count | Should -Be 1
        $r[0].Path | Should -Be '/src/A.cs'
        $r[0].ChangeType | Should -Be 'edit'
    }

    It 'resolves a short sha against the commit list and sends the full 40-character sha' {
        $full = 'a51429291510aca092b0d35c9d0ebc9dad358f54'
        $script:Reply = [pscustomobject]@{ value = @([pscustomobject]@{ commitId = $full }); changes = @() }
        $null = Get-TfsCommitChanges -Repo 'svc' -Sha 'a5142929'
        $script:Calls.Count | Should -Be 2
        $script:Calls[0].Path | Should -Be 'Proj/_apis/git/repositories/svc/commits?searchCriteria.$top=500'
        $script:Calls[1].Path | Should -Be "Proj/_apis/git/repositories/svc/commits/$full/changes?`$top=20"
    }

    It 'throws on a non-hex sha and when a short sha matches no commit' {
        { Get-TfsCommitChanges -Repo 'svc' -Sha 'zz' } | Should -Throw '*hex*'
        $script:Reply = [pscustomobject]@{ value = @() }
        { Get-TfsCommitChanges -Repo 'svc' -Sha 'a5142929' } | Should -Throw '*matched 0*'
    }
}
