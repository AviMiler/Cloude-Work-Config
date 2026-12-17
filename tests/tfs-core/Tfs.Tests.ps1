# Pester tests for plugins/tfs/skills/tfs-core/scripts/Tfs.psm1: static checks, config loading, shared helpers, Invoke-Tfs, Test-TfsSetup, and behaviour against a mocked Invoke-WebRequest (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ScriptsDir = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-core/scripts'
    $script:ModuleSrc = Join-Path $script:ScriptsDir 'Tfs.psm1'
    $script:ConfigSrc = Join-Path $script:RepoRoot 'user/tfs-config.template.psd1'
    $script:SettingsFile = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
    $script:TBase = 'https://tfs.test.invalid/tfs/Coll'
    $script:ValidConfig = "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj' }"
    $script:Hebrew = -join ([char[]](0x05E9, 0x05DC, 0x05D5, 0x05DD, 0x20, 0x05E2, 0x05D5, 0x05DC, 0x05DD))

    # Copies the module into a fresh folder under TestDrive, writes the given config text (or the shipped template) to a separate
    # config file named by CLAUDE_TFS_CONFIG, and imports the module. Returns the import warnings.
    function Import-TfsUnderTest {
        param([string]$ConfigBody = $script:ValidConfig, [switch]$UseShippedConfig)
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        Copy-Item -LiteralPath $script:ModuleSrc -Destination (Join-Path $dir 'Tfs.psm1')
        $cfgFile = Join-Path $dir 'shared-tfs-config.psd1'
        if ($UseShippedConfig) {
            Copy-Item -LiteralPath $script:ConfigSrc -Destination $cfgFile
        }
        else {
            Set-Content -LiteralPath $cfgFile -Value $ConfigBody -Encoding UTF8
        }
        $env:CLAUDE_TFS_CONFIG = $cfgFile
        Remove-Module Tfs -Force -ErrorAction SilentlyContinue
        $output = Import-Module (Join-Path $dir 'Tfs.psm1') -Force 3>&1
        return , @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] } | ForEach-Object { $_.Message })
    }

    function New-WebResponse {
        param([string]$Content)
        [pscustomobject]@{
            StatusCode       = 200
            Content          = $Content
            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($Content))
        }
    }

    function New-HttpError {
        param([int]$Code, [string]$Message = '')
        $ex = [System.Net.WebException]::new("The remote server returned an error: ($Code).")
        $resp = [pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]$Code }
        Add-Member -InputObject $ex -MemberType NoteProperty -Name Response -Value $resp -Force
        $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'WebCmdletWebResponseException', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
        $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((ConvertTo-Json -InputObject @{ message = $Message } -Compress))
        return $rec
    }

    function New-PlainError {
        param([string]$Message = 'boom', [System.Exception]$Exception)
        if ($null -eq $Exception) { $Exception = [System.Exception]::new($Message) }
        return [System.Management.Automation.ErrorRecord]::new($Exception, 'PlainError', [System.Management.Automation.ErrorCategory]::NotSpecified, $null)
    }

    function New-NetworkError {
        $ex = [System.Net.WebException]::new("The remote name could not be resolved: 'tfs.test.invalid'", [System.Net.WebExceptionStatus]::NameResolutionFailure)
        return [System.Management.Automation.ErrorRecord]::new($ex, 'WebCmdletWebResponseException', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
    }

    # Routes are matched in the order added against "METHOD URI" with -like. Unmatched calls throw, so tests are strict.
    function Add-Route {
        param([string]$Like, $Json, [string]$Text, [System.Management.Automation.ErrorRecord]$ErrorRecord, [scriptblock]$Handler, [switch]$Empty)
        $route = @{ Like = $Like; Response = $null; ErrorRecord = $ErrorRecord; Handler = $Handler }
        if ($PSBoundParameters.ContainsKey('Json')) { $route.Response = New-WebResponse (ConvertTo-Json -InputObject $Json -Depth 20 -Compress) }
        elseif ($PSBoundParameters.ContainsKey('Text')) { $route.Response = New-WebResponse $Text }
        elseif ($Empty) { $route.Response = New-WebResponse '' }
        $global:TfsTestRoutes.Add($route)
    }

    function Register-WebMock {
        $global:TfsTestRoutes = [System.Collections.Generic.List[object]]::new()
        $global:TfsTestCalls = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-WebRequest -ModuleName Tfs -MockWith {
            # [uri].ToString() unescapes, so use OriginalString to see what the module really asked for.
            $uriText = $Uri.OriginalString
            $bodyText = $null
            if ($Body -is [byte[]]) { $bodyText = [System.Text.Encoding]::UTF8.GetString($Body) }
            elseif ($null -ne $Body) { $bodyText = [string]$Body }
            $firstByte = $null
            if ($Body -is [byte[]] -and $Body.Length -gt 0) { $firstByte = $Body[0] }
            # pwsh 7.4 renamed the canonical parameter behind the TimeoutSec alias.
            $timeout = $null
            foreach ($name in 'TimeoutSec', 'ConnectionTimeoutSeconds', 'OperationTimeoutSeconds') {
                if ($null -eq $timeout -and $PesterBoundParameters.ContainsKey($name)) { $timeout = $PesterBoundParameters[$name] }
            }
            $global:TfsTestCalls.Add([pscustomobject]@{
                    Method = [string]$Method; Uri = $uriText; Body = $bodyText; BodyIsBytes = ($Body -is [byte[]])
                    FirstByte = $firstByte; ContentType = $PesterBoundParameters.ContentType; TimeoutSec = $timeout; MaxRedirect = $PesterBoundParameters['MaximumRedirection']; Bound = @($PesterBoundParameters.Keys)
                })
            # -OutFile downloads: write fixed bytes, as the real cmdlet saves the body to the file.
            if ($PesterBoundParameters.ContainsKey('OutFile')) { [IO.File]::WriteAllBytes($PesterBoundParameters.OutFile, [byte[]](0, 1, 255)) }
            foreach ($r in $global:TfsTestRoutes) {
                if ("$Method $uriText" -like $r.Like) {
                    if ($r.Handler) {
                        $out = & $r.Handler $uriText $Method $bodyText
                        if ($out -is [System.Management.Automation.ErrorRecord]) { throw $out }
                        return $out
                    }
                    if ($r.ErrorRecord) { throw $r.ErrorRecord }
                    return $r.Response
                }
            }
            throw "unexpected call: $Method $uriText"
        }
    }

    function Initialize-TfsTest {
        param([string]$ConfigBody = $script:ValidConfig)
        $null = Import-TfsUnderTest -ConfigBody $ConfigBody
        Register-WebMock
    }

    function Assert-NoHost {
        param($Value)
        (ConvertTo-Json -InputObject $Value -Depth 10) | Should -Not -Match 'tfs\.test\.invalid'
    }

    function Reset-TfsRoutes {
        $global:TfsTestRoutes.Clear()
        $global:TfsTestCalls.Clear()
    }
}

AfterAll {
    Remove-Variable -Name TfsTestRoutes, TfsTestCalls -Scope Global -ErrorAction SilentlyContinue
    Remove-Module Tfs -Force -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_TFS_CONFIG -ErrorAction SilentlyContinue
}

Describe 'Static checks' {
    It 'PSScriptAnalyzer reports zero findings with the 5.1 compatibility settings' {
        $findings = @(Invoke-ScriptAnalyzer -Path $script:ScriptsDir -Recurse -Settings $script:SettingsFile)
        ($findings | ForEach-Object { "$($_.RuleName) $($_.ScriptName):$($_.Line) $($_.Message)" }) | Should -BeNullOrEmpty
    }

    It 'ships <File> as UTF-8 BOM, CRLF and ASCII-only' -ForEach @(
        @{ File = 'plugins/tfs/skills/tfs-core/scripts/Tfs.psm1' }, @{ File = 'user/tfs-config.template.psd1' }
    ) {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:RepoRoot $File))
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        $body = $bytes[3..($bytes.Length - 1)]
        @($body | Where-Object { $_ -gt 127 }) | Should -BeNullOrEmpty
        $text = [System.Text.Encoding]::ASCII.GetString($body)
        ([regex]::Matches($text, "(?<!`r)`n")).Count | Should -Be 0
        $text | Should -Match "`r`n"
    }

    It 'never writes a variable followed by ? inside a URL string (PowerShell reads it as part of the name)' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '(?<!\{)\$[A-Za-z_]\w*\?') | Should -BeNullOrEmpty
    }

    It 'ships only the three documented placeholders and no organisation values' {
        $text = Get-Content -LiteralPath $script:ConfigSrc -Raw
        $found = [regex]::Matches($text, '<[A-Z][A-Z0-9_]*>') | ForEach-Object { $_.Value } | Sort-Object -Unique
        $found | Should -Be @('<COLLECTION>', '<PROJECT>', '<TFS_HOST>')
    }

    It 'contains no file-writing, certificate-bypass or other forbidden commands' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '\b(Out-File|Set-Content|Add-Content|New-Item|Export-Csv|Write-Host|SkipCertificateCheck|ServerCertificateValidationCallback)\b') | Should -BeNullOrEmpty
    }

    It 'exports exactly the documented core functions and nothing else' {
        $null = Import-TfsUnderTest
        $m = Get-Module Tfs
        @($m.ExportedFunctions.Keys | Sort-Object) | Should -Be @(
            'Assert-TfsConfig', 'Assert-TfsSafeSegment', 'ConvertFrom-TfsJson', 'ConvertTo-TfsPsObject', 'ConvertTo-TfsUtcIso',
            'Format-TfsDate', 'Format-TfsRef', 'Get-TfsAreaResult', 'Get-TfsContext', 'Get-TfsErrorInfo', 'Get-TfsException',
            'Get-TfsHttpException', 'Get-TfsResponseText', 'Get-TfsSetting', 'Get-TfsTop', 'Hide-TfsSecret', 'Invoke-Tfs', 'Test-TfsSetup')
        @($m.ExportedVariables.Keys) | Should -BeNullOrEmpty
        @($m.ExportedAliases.Keys) | Should -BeNullOrEmpty
    }
}

Describe 'Config loading' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'warns once on the shipped placeholder config and names the first placeholder with a relative path only' {
        $warnings = Import-TfsUnderTest -UseShippedConfig
        $warnings.Count | Should -Be 1
        "$($warnings[0])" | Should -BeLike '*placeholder <TFS_HOST> not replaced (key CollectionUrl) in the file named in CLAUDE_TFS_CONFIG*'
        "$($warnings[0])" | Should -Not -Match ([regex]::Escape($TestDrive))
    }

    It '<Name> throws the stored config message and makes no web call on the placeholder config' -ForEach @(
        @{ Name = 'Invoke-Tfs'; Call = { Invoke-Tfs -Path '_apis/projects' } }
        @{ Name = 'Assert-TfsConfig'; Call = { Assert-TfsConfig } }
    ) {
        $null = Import-TfsUnderTest -UseShippedConfig
        Register-WebMock
        $Call | Should -Throw '*placeholder <TFS_HOST> not replaced*'
        $global:TfsTestCalls.Count | Should -Be 0
    }

    It 'a valid config sets the globals Base and Proj with the trailing slash trimmed' {
        $null = Import-TfsUnderTest -ConfigBody "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll/'; Project = 'Proj' }"
        $global:Base | Should -Be 'https://tfs.test.invalid/tfs/Coll'
        $global:Proj | Should -Be 'Proj'
    }

    It 'merges unspecified keys from the defaults and lets the file override them' {
        $null = Import-TfsUnderTest -ConfigBody "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj'; DefaultTop = 5; MaxTop = 50 }"
        InModuleScope Tfs {
            $script:Cfg.DefaultTop | Should -Be 5
            $script:Cfg.MaxTop | Should -Be 50
            $script:Cfg.LogTailLines | Should -Be 40
            $script:Cfg.ClosedStates | Should -Be @('Closed', 'Done', 'Removed')
        }
    }

    It 'warns once that integrated auth is cleartext for an http CollectionUrl but still loads the config' {
        $warnings = Import-TfsUnderTest -ConfigBody "@{ CollectionUrl = 'http://tfs.test.invalid/tfs/Coll'; Project = 'Proj' }"
        $warnings.Count | Should -Be 1
        "$($warnings[0])" | Should -BeLike '*cleartext*'
        "$($warnings[0])" | Should -Not -Match 'tfs\.test\.invalid'
        $global:Base | Should -Be 'http://tfs.test.invalid/tfs/Coll'
    }

    It 'gives no warning for a valid https CollectionUrl' {
        (Import-TfsUnderTest).Count | Should -Be 0
    }

    It 'sets the console output encoding to UTF-8 without BOM on import so Hebrew output reads correctly' {
        try { [Console]::OutputEncoding = [System.Text.Encoding]::ASCII }
        catch { Set-ItResult -Skipped -Because 'console encoding cannot be changed in this host'; return }
        $null = Import-TfsUnderTest
        [Console]::OutputEncoding.CodePage | Should -Be 65001
        [Console]::OutputEncoding.GetPreamble().Length | Should -Be 0
    }

    It 'rejects <Name> with a message naming the key, and clears the globals' -ForEach @(
        @{ Name = 'a zero DefaultTop'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; DefaultTop = 0 }"; Expect = '*DefaultTop*' }
        @{ Name = 'a non-numeric TimeoutSec'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; TimeoutSec = 'abc' }"; Expect = '*TimeoutSec*' }
        @{ Name = 'MaxTop below DefaultTop'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; MaxTop = 5 }"; Expect = '*MaxTop*' }
        @{ Name = 'a CollectionUrl that is not a URL'; Body = "@{ CollectionUrl = 'not a url'; Project = 'P' }"; Expect = '*CollectionUrl*' }
        @{ Name = 'a missing Project'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll' }"; Expect = '*Project*' }
        @{ Name = 'an empty ClosedStates list'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; ClosedStates = @() }"; Expect = '*ClosedStates*' }
        @{ Name = 'a non-string WikiIndexRoot'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; WikiIndexRoot = 5 }"; Expect = '*WikiIndexRoot*' }
        @{ Name = 'an empty WikiIndexRoot'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; WikiIndexRoot = '' }"; Expect = '*WikiIndexRoot*' }
        @{ Name = 'a placeholder inside an array value'; Body = "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; ClosedStates = @('Closed', '<STATE>') }"; Expect = '*placeholder <STATE>*' }
    ) {
        $warnings = Import-TfsUnderTest -ConfigBody $Body
        $warnings.Count | Should -Be 1
        { Assert-TfsConfig } | Should -Throw $Expect
        Get-Variable -Name Base -Scope Global -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'Shared config location' {
    BeforeEach {
        $script:SavedProfile = $env:USERPROFILE
        $script:Home2 = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $script:Home2 '.claude') -Force | Out-Null
        $script:Mod2 = Join-Path $script:Home2 'mod'
        New-Item -ItemType Directory -Path $script:Mod2 | Out-Null
        Copy-Item -LiteralPath $script:ModuleSrc -Destination (Join-Path $script:Mod2 'Tfs.psm1')
        Remove-Item env:CLAUDE_TFS_CONFIG -ErrorAction SilentlyContinue
        $env:USERPROFILE = $script:Home2
        Remove-Module Tfs -Force -ErrorAction SilentlyContinue
    }
    AfterEach {
        $env:USERPROFILE = $script:SavedProfile
        Remove-Module Tfs -Force -ErrorAction SilentlyContinue
    }

    It 'reads %USERPROFILE%\.claude\tfs-config.psd1 when CLAUDE_TFS_CONFIG is not set' {
        Set-Content -LiteralPath (Join-Path $script:Home2 '.claude/tfs-config.psd1') -Value "@{ CollectionUrl = 'https://shared.test.invalid/tfs/C'; Project = 'Shared' }" -Encoding UTF8
        $w = @(Import-Module (Join-Path $script:Mod2 'Tfs.psm1') -Force 3>&1 | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        $w.Count | Should -Be 0
        $global:Proj | Should -Be 'Shared'
    }

    It 'names only ~\.claude\tfs-config.psd1, never the real folder, when no config exists' {
        $w = @(Import-Module (Join-Path $script:Mod2 'Tfs.psm1') -Force 3>&1 | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        "$($w[0].Message)" | Should -BeLike '*file not found: ~\.claude\tfs-config.psd1*'
        "$($w[0].Message)" | Should -Not -Match ([regex]::Escape($script:Home2))
    }
}

Describe 'Get-TfsSetting' {
    AfterEach { Remove-Module Tfs -Force -ErrorAction SilentlyContinue }

    It 'returns a value from the file, and the default for a key the file leaves out' {
        $null = Import-TfsUnderTest -ConfigBody "@{ CollectionUrl = 'https://tfs.test.invalid/tfs/Coll'; Project = 'P'; WikiIndexRoot = 'X:\Idx' }"
        Get-TfsSetting -Name WikiIndexRoot | Should -Be 'X:\Idx'
        Get-TfsSetting -Name CodeCacheRoot | Should -Be ''
        Get-TfsSetting -Name TimeoutSec | Should -Be 100
    }

    It 'returns local defaults while the server part is broken, but throws the config error for Project' {
        $null = Import-TfsUnderTest -UseShippedConfig
        Get-TfsSetting -Name WikiIndexRoot | Should -Be 'M:\ClaudeWikiIndex'
        { Get-TfsSetting -Name Project } | Should -Throw '*placeholder*'
    }

    It 'throws for an unknown name' {
        $null = Import-TfsUnderTest
        { Get-TfsSetting -Name NoSuchKey } | Should -Throw '*unknown setting NoSuchKey*'
    }
}

Describe 'Invoke-Tfs' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'appends api-version with ? when the path has no query' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/projects'
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/projects?api-version=6.0'
    }

    It 'appends api-version with & when the path already has a query, and honours -Ver' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path 'Proj/_apis/x?$top=1' -Ver '6.0-preview.3'
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/x?$top=1&api-version=6.0-preview.3'
    }

    It 'saves a binary download with -OutFile and returns the file without parsing it' {
        Add-Route -Like 'GET *' -Text 'binary'
        $f = Join-Path $TestDrive 'a.bin'
        $r = Invoke-Tfs -Path 'Proj/_apis/git/repositories/r/items?path=/x.pdf&download=true' -OutFile $f
        $r.FullName | Should -Be (Get-Item $f).FullName
        ([IO.File]::ReadAllBytes($f) -join ',') | Should -Be '0,1,255'
        $global:TfsTestCalls[0].Bound | Should -Contain 'OutFile'
        $global:TfsTestCalls[0].Bound | Should -Contain 'UseDefaultCredentials'
    }

    It 'trims a leading slash from the path' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '/_apis/projects'
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/projects?api-version=6.0'
    }

    It 'sends integrated auth, basic parsing and no certificate bypass' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/projects'
        $c = $global:TfsTestCalls[0]
        $c.Bound | Should -Contain 'UseDefaultCredentials'
        $c.Bound | Should -Contain 'UseBasicParsing'
        $c.Bound | Should -Not -Contain 'SkipCertificateCheck'
    }

    It 'sends a Hebrew body as BOM-less UTF-8 bytes with a charset' {
        Add-Route -Like 'POST *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/x' -Method POST -Body @{ title = $script:Hebrew }
        $c = $global:TfsTestCalls[0]
        $c.BodyIsBytes | Should -BeTrue
        $c.FirstByte | Should -Be 0x7B
        $c.Body | Should -Be ('{"title":"' + $script:Hebrew + '"}')
        $c.ContentType | Should -Be 'application/json; charset=utf-8'
    }

    It 'keeps a one-element array body a JSON array' {
        Add-Route -Like 'PATCH *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/x' -Method PATCH -Body @([ordered]@{ op = 'add'; path = '/fields/System.Title'; value = 'a' }) -ContentType 'application/json-patch+json'
        $c = $global:TfsTestCalls[0]
        $c.Body | Should -Be '[{"op":"add","path":"/fields/System.Title","value":"a"}]'
        $c.ContentType | Should -Be 'application/json-patch+json; charset=utf-8'
    }

    It 'passes a string body through unchanged' {
        Add-Route -Like 'POST *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/x' -Method POST -Body '{"query":"a"}'
        $global:TfsTestCalls[0].Body | Should -Be '{"query":"a"}'
    }

    It 'sends no body or content type on a GET' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/x'
        $global:TfsTestCalls[0].Bound | Should -Not -Contain 'Body'
    }

    It 'returns $null for an empty response' {
        Add-Route -Like 'GET *' -Empty
        Invoke-Tfs -Path '_apis/x' | Should -BeNullOrEmpty
    }

    It 'returns a parsed object for JSON' {
        Add-Route -Like 'GET *' -Json @{ count = 2; value = @(@{ id = 1 }, @{ id = 2 }) }
        $r = Invoke-Tfs -Path '_apis/x'
        $r.count | Should -Be 2
        @($r.value).Count | Should -Be 2
        $r.value[1].id | Should -Be 2
    }

    It 'returns JSON-looking text unparsed with -Raw' {
        Add-Route -Like 'GET *' -Text '{"a":1}'
        $r = Invoke-Tfs -Path '_apis/x' -Raw
        $r | Should -BeOfType [string]
        $r | Should -Be '{"a":1}'
    }

    It 'decodes Hebrew response bytes as UTF-8' {
        Add-Route -Like 'GET *' -Json @{ name = $script:Hebrew }
        (Invoke-Tfs -Path '_apis/x').name | Should -Be $script:Hebrew
    }

    It 'turns an HTTP error into a new exception with code, method, path and server message' {
        Add-Route -Like 'GET *' -ErrorRecord (New-HttpError 404 'TF401232: Work item 5 does not exist')
        $err = { Invoke-Tfs -Path '_apis/wit/workitems/5' } | Should -Throw -PassThru
        $err.Exception.Message | Should -Be 'HTTP 404 GET _apis/wit/workitems/5 :: TF401232: Work item 5 does not exist'
        $err.Exception.Data['StatusCode'] | Should -Be 404
        $err.Exception.InnerException | Should -BeNullOrEmpty
    }

    It 'masks the host and base URL when the server message contains them' {
        Add-Route -Like 'GET *' -ErrorRecord (New-HttpError 400 'Bad request to https://tfs.test.invalid/tfs/Coll/Proj/_apis and tfs.test.invalid')
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Message | Should -Be 'HTTP 400 GET _apis/x :: Bad request to <base>/Proj/_apis and <host>'
    }

    It 'reports a network failure as code 0 without leaking the host from the original message' {
        Add-Route -Like 'GET *' -ErrorRecord (New-NetworkError)
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Message | Should -Be 'HTTP 0 GET _apis/x :: NETWORK NameResolutionFailure'
        $err.Exception.Data['StatusCode'] | Should -Be 0
        $err.Exception.Message | Should -Not -Match 'tfs\.test\.invalid'
    }
}

Describe 'Invoke-Tfs configuration wiring' {
    BeforeAll { Initialize-TfsTest -ConfigBody "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj'; TimeoutSec = 7 }" }

    It 'passes the configured TimeoutSec to the web request' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/projects'
        $global:TfsTestCalls[0].TimeoutSec | Should -Be 7
    }
}

Describe 'Private helpers' {
    BeforeAll { $null = Import-TfsUnderTest }

    It 'Hide-TfsSecret turns <In> into <Out>' -ForEach @(
        @{ In = 'password=hunter2 next'; Out = 'password=*** next' }
        @{ In = 'DB connectionString: "Server=a;Pwd=b" end'; Out = 'DB connectionString=*** end' }
        @{ In = 'Authorization: Bearer abc.def.ghi'; Out = 'Authorization=*** ***' }
        @{ In = 'sent Bearer abcdef now'; Out = 'sent Bearer *** now' }
        @{ In = 'https://user:pw@internal/x'; Out = 'https://***@internal/x' }
        @{ In = 'jwt eyJhbGciOi.eyJzdWIiOjF9.sig_-x end'; Out = 'jwt *** end' }
        @{ In = 'pat a1b2c3d4e5a1b2c3d4e5a1b2c3d4e5a1b2c3d4e5a1b2c3d4e5xy end'; Out = 'pat *** end' }
        @{ In = 'fetch https://tfs.test.invalid/tfs/Coll/Proj/_apis failed'; Out = 'fetch <base>/Proj/_apis failed' }
        @{ In = 'host tfs.test.invalid down'; Out = 'host <host> down' }
        @{ In = 'error CS1002: ; expected in Password policy docs'; Out = 'error CS1002: ; expected in Password policy docs' }
    ) {
        InModuleScope Tfs -Parameters @{ In = $In; Out = $Out } {
            Hide-TfsSecret -Text $In | Should -Be $Out
        }
    }

    It 'Hide-TfsSecret caps a very long line before any regex work and marks the cut' {
        InModuleScope Tfs {
            $line = 'a' * 100000
            $elapsed = Measure-Command { $script:out = Hide-TfsSecret -Text $line }
            $script:out.Length | Should -Be (4000 + '...[truncated]'.Length)
            $script:out | Should -BeLike '*...[[]truncated]'
            $elapsed.TotalSeconds | Should -BeLessThan 2
        }
    }

    It 'Get-TfsTop returns the default for 0, the value when in range, and caps with a warning' {
        InModuleScope Tfs {
            Get-TfsTop -Top 0 | Should -Be 20
            Get-TfsTop -Top 5 | Should -Be 5
            $capped = Get-TfsTop -Top 500 -WarningVariable w -WarningAction SilentlyContinue
            $capped | Should -Be 200
            "$w" | Should -Be 'Top capped at 200'
        }
    }

    It 'Format-TfsDate normalises strings, offsets and datetimes to UTC yyyy-MM-dd HH:mm' -ForEach @(
        @{ In = '2026-11-02T13:05:09.123Z'; Out = '2026-11-02 13:05' }
        @{ In = '2026-11-02T15:05:09+02:00'; Out = '2026-11-02 13:05' }
        @{ In = '2026-11-02T13:05:09'; Out = '2026-11-02 13:05' }
        @{ In = $null; Out = '' }
        @{ In = ''; Out = '' }
    ) {
        InModuleScope Tfs -Parameters @{ In = $In; Out = $Out } {
            Format-TfsDate -Value $In | Should -Be $Out
        }
    }

    It 'Format-TfsDate accepts a [datetime] as pwsh 7 produces' {
        InModuleScope Tfs {
            Format-TfsDate -Value ([datetime]::SpecifyKind([datetime]'2026-11-02 13:05:09', [System.DateTimeKind]::Utc)) | Should -Be '2026-11-02 13:05'
        }
    }

    It 'date helpers ignore the current culture (Hijri calendar must not change the year)' {
        $old = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            try { [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('ar-SA') } catch { Set-ItResult -Skipped -Because 'ar-SA culture not available' }
            InModuleScope Tfs {
                Format-TfsDate -Value '2026-11-02T13:05:09Z' | Should -Be '2026-11-02 13:05'
                ConvertTo-TfsUtcIso -Value ([datetime]::SpecifyKind([datetime]'2026-11-02 13:05:09', [System.DateTimeKind]::Utc)) | Should -Be '2026-11-02T13:05:09Z'
            }
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $old }
    }

    It 'Format-TfsRef strips refs/heads/ only' {
        InModuleScope Tfs {
            Format-TfsRef -Ref 'refs/heads/feature/x' | Should -Be 'feature/x'
            Format-TfsRef -Ref 'refs/tags/v1' | Should -Be 'refs/tags/v1'
            Format-TfsRef -Ref $null | Should -Be ''
        }
    }

    It 'ConvertTo-TfsPsObject converts nested dictionaries and lists and keeps one-item and empty lists as arrays' {
        InModuleScope Tfs {
            $inner = [System.Collections.Generic.Dictionary[string, object]]::new()
            $inner['id'] = 7
            $one = [System.Collections.Generic.List[object]]::new(); $one.Add($inner)
            $root = [System.Collections.Generic.Dictionary[string, object]]::new()
            $root['value'] = $one
            $root['empty'] = [System.Collections.Generic.List[object]]::new()
            $root['name'] = 'n'
            $o = ConvertTo-TfsPsObject $root
            $o.name | Should -Be 'n'
            $o.value.GetType().IsArray | Should -BeTrue
            @($o.value).Count | Should -Be 1
            $o.value[0].id | Should -Be 7
            $o.empty.GetType().IsArray | Should -BeTrue
            $o.empty.Count | Should -Be 0
        }
    }

    It 'ConvertTo-TfsPsObject keeps keys that differ only in case by suffixing _2' {
        InModuleScope Tfs {
            $d = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
            $d['a'] = 1; $d['A'] = 2
            $o = ConvertTo-TfsPsObject $d
            $o.a | Should -Be 1
            $o.A_2 | Should -Be 2
        }
    }
}

Describe 'Test-TfsSetup' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function Add-SetupRoutes {
            Add-Route -Like 'GET */_apis/projects[?]*' -Json @{ count = 1; value = @(@{ id = 'p1'; name = 'Proj'; url = "$($script:TBase)/_apis/projects/p1" }) }
            Add-Route -Like 'GET */_apis/connectionData[?]*' -Json @{ authenticatedUser = @{ id = 'user-guid-1234'; providerDisplayName = 'Dana Levi' } }
            Add-Route -Like 'GET */_apis/projects/Proj[?]*' -Json @{ id = 'p1'; name = 'Proj' }
            Add-Route -Like 'POST */Proj/_apis/wit/wiql[?]*' -Json @{ workItems = @() }
            Add-Route -Like 'GET */Proj/_apis/git/repositories[?]*' -Json @{ count = 0; value = @() }
            Add-Route -Like 'GET */Proj/_apis/build/builds[?]*' -Json @{ count = 0; value = @() }
            Add-Route -Like 'GET */Proj/_apis/release/deployments[?]*' -Json @{ count = 0; value = @() }
        }
    }

    It 'passes every area in order when every call succeeds, with an empty code' {
        Add-SetupRoutes
        $r = @(Test-TfsSetup)
        @($r.Area) | Should -Be @('Config', 'Connectivity', 'Auth', 'Project', 'WIQL', 'Repos', 'Builds', 'Deployments')
        @($r.Result | Select-Object -Unique) | Should -Be @('PASS')
        $r[0].PSObject.Properties.Name | Should -Be @('Area', 'Result', 'Code')
        @($r.Code | Where-Object { $_ -ne '' }).Count | Should -Be 0
    }

    It 'queries the documented endpoints, with at most one POST and no other write' {
        Add-SetupRoutes
        $null = Test-TfsSetup
        $uris = @($global:TfsTestCalls | ForEach-Object { $_.Uri -replace '^https://tfs\.test\.invalid/tfs/Coll/', '' })
        $uris | Should -Be @(
            '_apis/projects?$top=1&api-version=6.0'
            '_apis/connectionData?api-version=6.0-preview.1'
            '_apis/projects/Proj?api-version=6.0'
            'Proj/_apis/wit/wiql?$top=1&api-version=6.0'
            'Proj/_apis/git/repositories?api-version=6.0'
            'Proj/_apis/build/builds?$top=1&api-version=6.0'
            'Proj/_apis/release/deployments?$top=1&api-version=6.0'
        )
        @($global:TfsTestCalls | Where-Object { $_.Method -ne 'GET' }).Count | Should -Be 1
        $global:TfsTestCalls[3].Method | Should -Be 'POST'
    }

    It 'reports a 401 on the auth call as Auth FAIL 401 and keeps checking the other areas' {
        Add-Route -Like 'GET */_apis/connectionData[?]*' -ErrorRecord (New-HttpError 401 'unauthorized')
        Add-SetupRoutes
        $r = @(Test-TfsSetup)
        $auth = $r | Where-Object { $_.Area -eq 'Auth' }
        $auth.Result | Should -Be 'FAIL'
        $auth.Code | Should -Be 401
        @($r | Where-Object { $_.Result -eq 'PASS' }).Count | Should -Be 7
    }

    It 'fails Auth with PARSE when the answer has no authenticated user id (for example a login page)' {
        Add-Route -Like 'GET */_apis/connectionData[?]*' -Text '<html>sign in</html>'
        Add-SetupRoutes
        $auth = @(Test-TfsSetup) | Where-Object { $_.Area -eq 'Auth' }
        $auth.Result | Should -Be 'FAIL'
        $auth.Code | Should -Be 'PARSE'
    }

    It 'fails Connectivity with NETWORK on a network error and skips every other area after one call' {
        Add-Route -Like 'GET *' -ErrorRecord (New-NetworkError)
        $r = @(Test-TfsSetup)
        $r[0].Result | Should -Be 'PASS'
        $r[1].Area | Should -Be 'Connectivity'
        $r[1].Result | Should -Be 'FAIL'
        $r[1].Code | Should -Be 'NETWORK'
        @($r[2..7].Result | Select-Object -Unique) | Should -Be @('SKIP')
        $global:TfsTestCalls.Count | Should -Be 1
    }

    It 'fails one area with its HTTP code without stopping the others' {
        Add-Route -Like 'GET */Proj/_apis/build/builds[?]*' -ErrorRecord (New-HttpError 403 'denied')
        Add-SetupRoutes
        $r = @(Test-TfsSetup)
        $b = $r | Where-Object { $_.Area -eq 'Builds' }
        $b.Result | Should -Be 'FAIL'
        $b.Code | Should -Be 403
        @($r | Where-Object { $_.Result -eq 'PASS' }).Count | Should -Be 7
    }

    It 'never prints server, project, user or message text' {
        Add-Route -Like 'GET */Proj/_apis/build/builds[?]*' -ErrorRecord (New-HttpError 403 'denied for Dana at https://tfs.test.invalid/tfs/Coll')
        Add-SetupRoutes
        $text = (Test-TfsSetup | Out-String)
        $text | Should -Not -Match 'tfs\.test\.invalid|Proj|Dana|user-guid|denied'
    }

    It 'reports Config FAIL CONFIG, skips everything else and makes no web call on the placeholder config' {
        $null = Import-TfsUnderTest -UseShippedConfig
        Register-WebMock
        $r = @(Test-TfsSetup)
        $r[0].Area | Should -Be 'Config'
        $r[0].Result | Should -Be 'FAIL'
        $r[0].Code | Should -Be 'CONFIG'
        @($r[1..7].Result | Select-Object -Unique) | Should -Be @('SKIP')
        $r.Count | Should -Be 8
        $global:TfsTestCalls.Count | Should -Be 0
    }
}

Describe 'Invoke-Tfs hardening' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'throws PARSE (status 200) for an HTML body instead of returning it as data' {
        Add-Route -Like 'GET *' -Text '<html><body>Sign in to tfs.test.invalid</body></html>'
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Message | Should -Be 'HTTP 200 GET _apis/x :: PARSE'
        $err.Exception.Data['StatusCode'] | Should -Be 200
        $err.Exception.Data['Kind'] | Should -Be 'PARSE'
    }

    It 'throws PARSE for a body that starts like JSON but is not parseable' {
        Add-Route -Like 'GET *' -Text '{"value": [1, 2'
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Data['Kind'] | Should -Be 'PARSE'
    }

    It 'still returns non-JSON text with -Raw' {
        Add-Route -Like 'GET *' -Text 'plain log text'
        Invoke-Tfs -Path '_apis/x' -Raw | Should -Be 'plain log text'
    }

    It 'never follows redirects: MaximumRedirection is 0' {
        Add-Route -Like 'GET *' -Json @{ ok = 1 }
        $null = Invoke-Tfs -Path '_apis/x'
        $global:TfsTestCalls[0].Bound | Should -Contain 'MaximumRedirection'
        $global:TfsTestCalls[0].MaxRedirect | Should -Be 0
    }

    It 'reports a 302 raised as an HTTP error as REDIRECT without the target' {
        Add-Route -Like 'GET *' -ErrorRecord (New-HttpError 302 'Moved to https://tfs.test.invalid/login')
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Message | Should -Be 'HTTP 302 GET _apis/x :: REDIRECT not followed'
        $err.Exception.Data['Kind'] | Should -Be 'REDIRECT'
        $err.Exception.Data['StatusCode'] | Should -Be 302
    }

    It 'reports a 302 returned as a normal response as REDIRECT' {
        Add-Route -Like 'GET *' -Handler { param($Uri, $Method, $Body) [pscustomobject]@{ StatusCode = 302; Content = '' } }
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Data['Kind'] | Should -Be 'REDIRECT'
    }

    It 'reports the Windows PowerShell 5.1 style redirect exception (no response object) as REDIRECT, not NETWORK' {
        $ex = [System.InvalidOperationException]::new('The maximum redirection count has been exceeded. To increase the number of redirections allowed, supply a higher value to the -MaximumRedirection parameter.')
        Add-Route -Like 'GET *' -ErrorRecord (New-PlainError -Exception $ex)
        $err = { Invoke-Tfs -Path '_apis/x' } | Should -Throw -PassThru
        $err.Exception.Data['Kind'] | Should -Be 'REDIRECT'
    }

    It 'refuses a body above the size cap with TOOBIG' {
        Add-Route -Like 'GET *' -Text ('a' * 5000001)
        $err = { Invoke-Tfs -Path '_apis/x' -Raw } | Should -Throw -PassThru
        $err.Exception.Data['Kind'] | Should -Be 'TOOBIG'
        $err.Exception.Message | Should -BeLike 'HTTP 200 GET _apis/x :: TOOBIG*'
    }

    It 'maps every failure kind to one label' -ForEach @(
        @{ Kind = 'HTTP 403'; Make = { New-HttpError 403 'x' } }
        @{ Kind = 'NETWORK'; Make = { New-NetworkError } }
        @{ Kind = 'NETWORK'; Make = { New-PlainError } }
    ) {
        Add-Route -Like 'GET *' -ErrorRecord (& $Make)
        $label = $null
        try { $null = Invoke-Tfs -Path '_apis/x' } catch { $label = InModuleScope Tfs -Parameters @{ Rec = $_ } { (Get-TfsErrorInfo -ErrorRecord $Rec).Label } }
        $label | Should -Be $Kind
    }
}

Describe 'Error info' {
    BeforeAll { $null = Import-TfsUnderTest }

    It 'labels an exception that did not come from Invoke-Tfs as ERROR, never HTTP 0' {
        InModuleScope Tfs {
            try { throw 'logic bug' } catch { $info = Get-TfsErrorInfo -ErrorRecord $_ }
            $info.Kind | Should -Be 'ERROR'
            $info.Label | Should -Be 'ERROR'
        }
    }

    It 'Get-TfsAreaResult gives FAIL with code ERROR for a probe that throws a plain exception' {
        InModuleScope Tfs {
            $r = Get-TfsAreaResult -Area 'X' -Probe { throw 'boom' }
            $r.Result | Should -Be 'FAIL'
            $r.Code | Should -Be 'ERROR'
        }
    }

    It 'Get-TfsAreaResult gives FAIL with code PARSE for a probe that returns false' {
        InModuleScope Tfs {
            $r = Get-TfsAreaResult -Area 'X' -Probe { $false }
            $r.Code | Should -Be 'PARSE'
        }
    }
}

Describe 'Top caps' {
    It 'Get-TfsTop uses the configured DefaultTop and MaxTop' {
        $null = Import-TfsUnderTest -ConfigBody "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj'; DefaultTop = 5; MaxTop = 50 }"
        InModuleScope Tfs {
            Get-TfsTop -Top 0 | Should -Be 5
            Get-TfsTop -Top 30 | Should -Be 30
            $capped = Get-TfsTop -Top 999 -WarningVariable w -WarningAction SilentlyContinue
            $capped | Should -Be 50
            "$w" | Should -Be 'Top capped at 50'
        }
    }
}

Describe 'Path segment safety' {
    BeforeAll { $null = Import-TfsUnderTest }

    It 'Assert-TfsSafeSegment rejects <Value>' -ForEach @(
        @{ Value = '..' }, @{ Value = '.' }, @{ Value = 'a/../b' }, @{ Value = 'x\..\y' }
    ) {
        InModuleScope Tfs -Parameters @{ Value = $Value } {
            { Assert-TfsSafeSegment -Value $Value -Name 'Repo' } | Should -Throw '*path segment*'
        }
    }

    It 'still accepts dots inside a normal name' {
        InModuleScope Tfs {
            { Assert-TfsSafeSegment -Value 'my.repo' -Name 'Repo' } | Should -Not -Throw
            { Assert-TfsSafeSegment -Value 'release/1.2.3' -Name 'Branch' } | Should -Not -Throw
        }
    }
}

Describe 'Error labels in setup' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'Test-TfsSetup reports PARSE for an HTML answer on any area and REDIRECT for a redirect' {
        Add-Route -Like 'GET */_apis/projects[?]*' -Json @{ value = @() }
        Add-Route -Like 'GET */_apis/connectionData[?]*' -ErrorRecord (New-HttpError 302 '')
        Add-Route -Like 'GET */_apis/projects/Proj[?]*' -Json @{ id = 'p' }
        Add-Route -Like 'POST */wiql[?]*' -Json @{ workItems = @() }
        Add-Route -Like 'GET */Proj/_apis/git/repositories[?]*' -Text '<html>login</html>'
        Add-Route -Like 'GET */Proj/_apis/build/builds[?]*' -Json @{ value = @() }
        Add-Route -Like 'GET */Proj/_apis/release/deployments[?]*' -Json @{ value = @() }
        $r = @(Test-TfsSetup)
        ($r | Where-Object { $_.Area -eq 'Repos' }).Code | Should -Be 'PARSE'
        ($r | Where-Object { $_.Area -eq 'Auth' }).Code | Should -Be 'REDIRECT'
    }
}
